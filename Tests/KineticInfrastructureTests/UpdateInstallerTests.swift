import CryptoKit
import Foundation
import Testing
@testable import KineticInfrastructure

@Suite(.serialized) struct UpdateInstallerTests {
    enum Rejection: CaseIterable {
        case unsignedImage, otherImage, otherApp, otherAgent, changedFile, otherVersion, equalBuild, olderBuild

        var failure: UpdateInstaller.Failure {
            switch self {
            case .unsignedImage, .otherImage: .signature("Kinetic.dmg")
            case .otherApp, .changedFile: .signature("Kinetic.app")
            case .otherAgent: .signature("KineticAgent.app")
            case .otherVersion: .version
            case .equalBuild, .olderBuild: .build
            }
        }
    }

    private static let requirements = UpdateInstaller.Requirements(
        image: #"identifier "Kinetic""#, app: #"identifier "fixture.app""#, agent: #"identifier "fixture.agent""#
    )

    @Test func installsVerifiedUpdate() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let dmg = try fixture.makeDMG(fixture.makeApp("source", short: "beta-2", build: "7"))

        try await fixture.install(dmg)

        let info = NSDictionary(contentsOf: fixture.installed.appending(path: "Contents/Info.plist"))
        #expect(info?["CFBundleShortVersionString"] as? String == "beta-2")
        #expect(info?["CFBundleVersion"] as? String == "7")
        try Fixture.run("/usr/bin/codesign", "--verify", "--deep", "--strict", fixture.installed.path)
        try fixture.expectCleanedUp()
    }

    @Test(arguments: Rejection.allCases) func rejectsUntrustedUpdates(_ rejection: Rejection) async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let source = try fixture.makeApp(
            "source",
            id: rejection == .otherApp ? "other.app" : "fixture.app",
            agentID: rejection == .otherAgent ? "other.agent" : "fixture.agent",
            short: rejection == .otherVersion ? "beta-3" : "beta-2",
            build: rejection == .equalBuild ? "5" : rejection == .olderBuild ? "4" : "7"
        )
        if rejection == .changedFile {
            let plist = source.appending(path: "Contents/Info.plist")
            try (Data(contentsOf: plist) + Data("\n".utf8)).write(to: plist)
        }
        let identifier: String? = switch rejection {
        case .unsignedImage: nil
        case .otherImage: "Other"
        default: "Kinetic"
        }
        let dmg = try fixture.makeDMG(source, identifier: identifier)
        let before = try fixture.snapshot()

        await #expect(throws: rejection.failure) { try await fixture.install(dmg) }

        #expect(try fixture.snapshot() == before)
        try fixture.expectCleanedUp()
    }

    @Test(arguments: [false, true]) func cancelsBeforeSwap(afterDownload: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let dmg = try fixture.makeDMG(fixture.makeApp("source", short: "beta-2", build: "7"))
        let before = try fixture.snapshot()
        let (started, signal) = AsyncStream<Void>.makeStream()

        let task = Task {
            // Ends the wait below even when the install never reaches the download.
            defer { signal.finish() }
            try await fixture.install(dmg) {
                if afterDownload {
                    withUnsafeCurrentTask { $0?.cancel() }
                } else {
                    signal.yield()
                    try await Task.sleep(for: .seconds(60))
                }
            }
        }
        if !afterDownload {
            for await _ in started { break }
            task.cancel()
        }
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(try fixture.snapshot() == before)
        try fixture.expectCleanedUp()
    }

    @Test func refusesReadOnlyLocation() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        #expect(UpdateInstaller.canReplace(fixture.installed))

        for locked in [fixture.installed, fixture.installed.deletingLastPathComponent()] {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
            #expect(!UpdateInstaller.canReplace(fixture.installed), "Replaceable with \(locked.path) locked")
        }

        let dmg = try fixture.makeDMG(fixture.makeApp("source", short: "beta-2", build: "7"))
        try Fixture.mounted(dmg, at: fixture.root.appending(path: "volume")) { volume in
            #expect(!UpdateInstaller.canReplace(volume.appending(path: "Kinetic.app")))
        }
    }

    /// HFS+ is writable but has no swap rename, so an install there could only fail after the download.
    @Test func refusesVolumeWithoutSwapRenaming() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let image = fixture.root.appending(path: "hfs.dmg")
        try Fixture.run("/usr/bin/hdiutil", "create", "-quiet", "-size", "10m", "-fs", "HFS+", "-volname", "Old",
                        image.path)
        try Fixture.mounted(image, at: fixture.root.appending(path: "volume"), readOnly: false) { volume in
            let app = volume.appending(path: "Kinetic.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
            #expect(FileManager.default.isWritableFile(atPath: app.path))
            #expect(!UpdateInstaller.canReplace(app))
        }
    }

    /// Bytes that can't be mounted: reaching `hdiutil` with them would fail as `.mount`, not as a signature.
    @Test func rejectsUnsignedImageBeforeMounting() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let dmg = fixture.root.appending(path: "Kinetic.dmg")
        try Data("not a disk image".utf8).write(to: dmg)

        await #expect(throws: UpdateInstaller.Failure.signature("Kinetic.dmg")) { try await fixture.install(dmg) }

        try fixture.expectCleanedUp()
    }

    @Test func releaseRequirements() throws {
        let team = #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "K3UY67D777""#
        let release = UpdateInstaller.Requirements.release
        #expect(release.image == team + " and notarized")
        #expect(release.app == #"identifier "com.andremarques.kinetic" and "# + team)
        #expect(release.agent == #"identifier "com.andremarques.kinetic.agent" and "# + team)

        let fixture = try Fixture()
        defer { fixture.clean() }
        let app = try fixture.makeApp("source", id: KineticIdentifiers.app, agentID: KineticIdentifiers.agent,
                                      short: "beta-2", build: "7")
        let dmg = try fixture.makeDMG(app)
        let agent = app.appending(path: "Contents/Library/LoginItems/KineticAgent.app")
        for (url, requirement) in [(dmg, release.image), (app, release.app), (agent, release.agent)] {
            #expect(throws: UpdateInstaller.Failure.signature(url.lastPathComponent)) {
                try UpdateInstaller.check(url, requirement)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KINETIC_RELEASE_DMG"] != nil))
    func publishedRelease() throws {
        let dmg = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["KINETIC_RELEASE_DMG"]))
        let fixture = try Fixture()
        defer { fixture.clean() }
        let release = UpdateInstaller.Requirements.release
        try UpdateInstaller.check(dmg, release.image)
        try Fixture.mounted(dmg, at: fixture.root.appending(path: "volume")) { volume in
            let app = volume.appending(path: "Kinetic.app")
            try UpdateInstaller.check(app, release.app)
            try UpdateInstaller.check(app.appending(path: "Contents/Library/LoginItems/KineticAgent.app"),
                                      release.agent)
            #expect(throws: UpdateInstaller.Failure.signature("Kinetic.app")) {
                try UpdateInstaller.check(app, release.app.replacingOccurrences(of: "K3UY67D777", with: "AAAAAAAAAA"))
            }
        }
    }

    /// A temp folder with an installed `beta-1` build 5 and ad-hoc signed updates.
    private struct Fixture: Sendable {
        let root: URL
        let installed: URL
        private var work: URL { root.appending(path: "work-\(root.lastPathComponent)") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "UpdateInstallerTests-\(UUID())")
            installed = root.appending(path: "installed/Kinetic.app")
            try Self.makeApp(at: installed, id: "fixture.app", agentID: "fixture.agent", short: "beta-1", build: "5")
        }

        func clean() { try? FileManager.default.removeItem(at: root) }

        func install(_ dmg: URL, during download: @escaping @Sendable () async throws -> Void = {}) async throws {
            let bytes = try Data(contentsOf: dmg)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let checker = UpdateCheck(load: { _ in throw URLError(.badURL) }, fetch: { request in
                try await download()
                return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                               headerFields: nil)!)
            })
            let work = work
            let installer = UpdateInstaller(checker: checker, requirements: UpdateInstallerTests.requirements) { _ in
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
                return work
            }
            let release = UpdateCheck.Release(tag: "beta-2", url: root, digest: digest)
            try await installer.install(release, over: installed)
        }

        func expectCleanedUp() throws {
            #expect(!FileManager.default.fileExists(atPath: work.path))
            let mounts = try Self.run("/usr/bin/hdiutil", "info")
            #expect(!mounts.contains(work.lastPathComponent))
        }

        /// Every file in the installed app, by relative path.
        func snapshot() throws -> [String: Data] {
            var files: [String: Data] = [:]
            for path in try FileManager.default.subpathsOfDirectory(atPath: installed.path) {
                files[path] = try? Data(contentsOf: installed.appending(path: path))
            }
            return files
        }

        func makeApp(_ folder: String, id: String = "fixture.app", agentID: String = "fixture.agent",
                     short: String, build: String) throws -> URL {
            let app = root.appending(path: "\(folder)/Kinetic.app")
            try Self.makeApp(at: app, id: id, agentID: agentID, short: short, build: build)
            return app
        }

        private static func makeApp(at app: URL, id: String, agentID: String, short: String, build: String) throws {
            let agent = app.appending(path: "Contents/Library/LoginItems/KineticAgent.app")
            for (bundle, identifier) in [(agent, agentID), (app, id)] {
                let binaries = bundle.appending(path: "Contents/MacOS")
                try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                                 to: binaries.appending(path: "x"))
                let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "x",
                            "CFBundleShortVersionString": short, "CFBundleVersion": build]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bundle.appending(path: "Contents/Info.plist"))
                try run("/usr/bin/codesign", "-s", "-", "-f", "--identifier", identifier, bundle.path)
            }
        }

        func makeDMG(_ app: URL, identifier: String? = "Kinetic") throws -> URL {
            let dmg = root.appending(path: "Kinetic.dmg")
            try Self.run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", app.deletingLastPathComponent().path,
                         "-format", "UDZO", "-volname", "Kinetic", dmg.path)
            if let identifier {
                try Self.run("/usr/bin/codesign", "-s", "-", "--identifier", identifier, dmg.path)
            }
            return dmg
        }

        static func mounted(_ dmg: URL, at volume: URL, readOnly: Bool = true, _ body: (URL) throws -> Void) throws {
            try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
            try run("/usr/bin/hdiutil", "attach", dmg.path, readOnly ? "-readonly" : "-readwrite", "-nobrowse",
                    "-noautoopen", "-mountpoint", volume.path)
            defer { _ = try? run("/usr/bin/hdiutil", "detach", volume.path, "-force") }
            try body(volume)
        }

        @discardableResult
        static func run(_ tool: String, _ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
