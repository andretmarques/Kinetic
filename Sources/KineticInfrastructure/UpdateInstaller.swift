import Foundation
import Security

/// Replaces the running app with a release, after checking everything about it.
public struct UpdateInstaller: Sendable {
    struct Requirements: Sendable {
        let image: String, app: String, agent: String

        static let release = Requirements(
            image: "\(team) and notarized",
            app: "identifier \"\(KineticIdentifiers.app)\" and \(team)",
            agent: "identifier \"\(KineticIdentifiers.agent)\" and \(team)"
        )

        /// Developer ID signatures from Kinetic's team.
        private static let team = """
            anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "K3UY67D777"
            """
    }

    enum Failure: Error, Equatable {
        case signature(String), mount, version, build, swap
    }

    private let checker: UpdateCheck
    private let requirements: Requirements
    private let workFolder: @Sendable (URL) throws -> URL

    public init() {
        self.init(checker: UpdateCheck(), requirements: .release) { app in
            // On the app's own volume, so the swap is one rename.
            try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: app, create: true)
        }
    }

    init(checker: UpdateCheck, requirements: Requirements, workFolder: @escaping @Sendable (URL) throws -> URL) {
        self.checker = checker
        self.requirements = requirements
        self.workFolder = workFolder
    }

    public static func canReplace(_ app: URL) -> Bool {
        let volume = try? app.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey])
        return volume?.volumeSupportsSwapRenaming == true
            && [app, app.deletingLastPathComponent()].allSatisfy { FileManager.default.isWritableFile(atPath: $0.path) }
    }

    static func check(_ url: URL, _ requirement: String) throws {
        var code: SecStaticCode?
        var parsed: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed,
              SecStaticCodeCheckValidity(code, flags, parsed) == errSecSuccess
        else { throw Failure.signature(url.lastPathComponent) }
    }

    /// Cancelling works until the swap. `app` is untouched unless every check passed.
    @concurrent public func install(_ release: UpdateCheck.Release, over app: URL) async throws {
        let work = try workFolder(app)
        // After the swap this folder holds the old bundle.
        defer { try? FileManager.default.removeItem(at: work) }

        let dmg = work.appending(path: "Kinetic.dmg")
        try await checker.download(release, to: dmg)
        try Task.checkCancellation()
        try Self.check(dmg, requirements.image)

        let staged = work.appending(path: app.lastPathComponent)
        try await copyApp(from: dmg, at: work.appending(path: "mount"), to: staged)

        try Task.checkCancellation()
        try Self.check(staged, requirements.app)
        try Self.check(staged.appending(path: "Contents/Library/LoginItems/KineticAgent.app"), requirements.agent)

        try Task.checkCancellation()
        let new = Self.info(staged), old = Self.info(app)
        guard new["CFBundleShortVersionString"] as? String == release.version else { throw Failure.version }
        guard let build = Self.build(new), let installed = Self.build(old), build > installed
        else { throw Failure.build }

        try Task.checkCancellation()
        guard renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.swap }
    }

    // shortcut: hdiutil is deprecated on macOS 27, move to diskutil image once macOS 26 support ends.
    private func copyApp(from dmg: URL, at mount: URL, to staged: URL) async throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        // Registered before attaching, because a cancel can land after the volume is already up.
        defer {
            if (try? URL(fileURLWithPath: mount.path).resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true,
               let detach = try? Self.hdiutil(["detach", mount.path, "-force"]) {
                detach.waitUntilExit()
            }
        }
        let attach = try Self.hdiutil(["attach", dmg.path, "-readonly", "-nobrowse", "-noautoopen",
                                       "-mountpoint", mount.path])
        await withTaskCancellationHandler {
            attach.waitUntilExit()
        } onCancel: {
            attach.terminate()
        }
        try Task.checkCancellation()
        guard attach.terminationStatus == 0 else { throw Failure.mount }
        try FileManager.default.copyItem(at: mount.appending(path: "Kinetic.app"), to: staged)
    }

    private static func hdiutil(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    /// Read from disk, because `Bundle` caches what it has read.
    private static func info(_ app: URL) -> NSDictionary {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) ?? [:]
    }

    private static func build(_ info: NSDictionary) -> Int? {
        (info["CFBundleVersion"] as? String).flatMap(Int.init)
    }
}
