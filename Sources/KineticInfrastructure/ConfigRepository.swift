import CoreFoundation
import Darwin
import Foundation
import KineticDomain

public enum ConfigImportError: LocalizedError {
    case notKineticSettings
    case newerVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .notKineticSettings:
            "This file isn't a Kinetic settings file."
        case let .newerVersion(version):
            "These settings came from a newer version of Kinetic (format \(version))."
        }
    }
}

/// Stores settings, status and the pending profile shortcut. The cross-process lock protects
/// config edits and lets Settings read status and consume a shortcut in the same transaction.
public struct ConfigRepository: Sendable {
    public let directory: URL
    private let profileAgentPIDs: @Sendable () -> [Int32]

    private var configURL: URL { directory.appendingPathComponent("config.json") }
    private var statusURL: URL { directory.appendingPathComponent("status.json") }
    private var lockURL: URL { directory.appendingPathComponent(".config.lock") }
    private var backupURL: URL { directory.appendingPathComponent("config.corrupt.json") }
    private var profileURL: URL { directory.appendingPathComponent(".profile-open.json") }

    public init(directory: URL = ConfigRepository.defaultDirectory) {
        self.init(directory: directory, profileAgentPIDs: {
            RunningProcesses.identifiersForCurrentUser(named: KineticIdentifiers.agentExecutable)
        })
    }

    init(directory: URL, profileAgentPIDs: @escaping @Sendable () -> [Int32]) {
        self.directory = directory
        self.profileAgentPIDs = profileAgentPIDs
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static var defaultDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kinetic", isDirectory: true)
    }

    public func loadConfig() -> KineticConfig {
        if let config = try? readConfig() { return config }
        return (try? withExclusiveLock(loadConfigLocked)) ?? KineticConfig()
    }

    private func readConfig() throws -> KineticConfig {
        guard let data = try? Data(contentsOf: configURL) else { return KineticConfig() }
        return try Self.decodeSavedConfig(from: data)
    }

    private func committedConfig(_ decode: (Data) throws -> KineticConfig) throws -> KineticConfig? {
        do {
            return try decode(Data(contentsOf: configURL))
        } catch CocoaError.fileReadNoSuchFile {
            var backup = stat()
            guard lstat(backupURL.path, &backup) == -1, errno == ENOENT else { return nil }
            return KineticConfig()
        }
    }

    private func loadConfigLocked() -> KineticConfig {
        if let config = try? readConfig() { return config }
        rename(configURL.path, backupURL.path)
        return KineticConfig()
    }

    @discardableResult
    public func update(_ edit: ConfigEdit) throws -> KineticConfig {
        try withExclusiveLock {
            var config = loadConfigLocked()
            edit.apply(to: &config)
            try Self.encoder.encode(config).write(to: configURL, options: .atomic)
            return config
        }
    }

    public func loadStatus() -> AgentStatus {
        (try? readStatus()) ?? AgentStatus()
    }

    private func readStatus() throws -> AgentStatus {
        try JSONDecoder().decode(AgentStatus.self, from: Data(contentsOf: statusURL))
    }

    public func saveStatus(_ status: AgentStatus) throws {
        try withExclusiveLock {
            try Self.writeAtomically(status, to: statusURL)
        }
    }

    /// An icon reversal can reach disk before the agent receives its notification.
    public func retireStatus(_ status: AgentStatus, forMenuBarIcon target: Bool) throws -> Bool {
        try withExclusiveLock {
            guard status.requestID == nil, status.writer == nil, status.writerPID == nil,
                  try committedConfig(Self.decodeSavedConfig)?.showMenuBarIcon == target else { return false }
            try Self.writeAtomically(status, to: statusURL)
            return true
        }
    }

    public func hasLiveProfileWriter(_ status: AgentStatus) -> Bool {
        guard status.writer != nil, let pid = status.writerPID else { return false }
        return profileAgentPIDs() == [pid]
    }

    public func beginProfile(for bundle: URL, writer: UUID, now: TimeInterval) throws -> ProfileOpen {
        try withExclusiveLock {
            try removeProfile()
            let request = ProfileOpen(id: UUID(), bundle: bundle.resolvingSymlinksInPath().standardizedFileURL.path,
                                      writer: writer, clickedAt: now, ready: false)
            try Self.writeAtomically(request, to: profileURL)
            return request
        }
    }

    public func markReady(_ request: ProfileOpen, now: @autoclosure () -> TimeInterval) throws -> Bool {
        try withExclusiveLock {
            guard !request.ready, try loadProfile() == request, request.isCurrent(at: now()) else { return false }
            var ready = request
            ready.ready = true
            try Self.writeAtomically(ready, to: profileURL)
            return true
        }
    }

    public func readyProfile(for bundle: URL, now: TimeInterval) -> ProfileOpen? {
        guard let request = try? loadProfile(for: bundle), request.ready, request.isCurrent(at: now) else { return nil }
        return request
    }

    public func revokeProfile(writer: UUID, id: UUID? = nil) throws {
        try withExclusiveLock {
            guard let request = try loadProfile(), request.writer == writer,
                  id == nil || request.id == id else { return }
            try removeProfile()
        }
    }

    public func discardProfile(for bundle: URL, through cutoff: TimeInterval) throws {
        try withExclusiveLock {
            guard let request = try loadProfile(for: bundle), request.clickedAt <= cutoff else { return }
            try removeProfile()
        }
    }

    public func takeProfile(
        _ request: ProfileOpen?, for bundle: URL, nonce: UUID, deadline: TimeInterval,
        now: @autoclosure () -> TimeInterval
    ) throws -> (KineticConfig, AgentStatus)? {
        try withExclusiveLock {
            let time = now()
            guard time < deadline else { return nil }
            let status = try readStatus()
            guard status.requestID == nonce else { return nil }
            if let request {
                guard request.ready, request.isCurrent(at: time), request == (try loadProfile(for: bundle)),
                      request.writer == status.writer else { return nil }
            }
            guard let config = try committedConfig(Self.decodeProfileConfig) else { return nil }
            guard status.confirmedProfile(config: config).key != nil, hasLiveProfileWriter(status) else { return nil }
            let finished = now()
            guard finished < deadline else { return nil }
            if let request {
                guard request.isCurrent(at: finished), try removeProfile() else { return nil }
            }
            return (config, status)
        }
    }

    private func loadProfile(for bundle: URL? = nil) throws -> ProfileOpen? {
        do {
            let data = try Data(contentsOf: profileURL)
            guard let request = try? JSONDecoder().decode(ProfileOpen.self, from: data) else { return nil }
            if let bundle, request.bundle != bundle.resolvingSymlinksInPath().standardizedFileURL.path { return nil }
            return request
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    @discardableResult
    private func removeProfile() throws -> Bool {
        if unlink(profileURL.path) == 0 { return true }
        if errno == ENOENT { return false }
        throw CocoaError(.fileWriteUnknown)
    }

    static func writeAtomically(_ value: some Encodable, to destination: URL) throws {
        var temporary = Array(destination.deletingLastPathComponent().appendingPathComponent(".kinetic.XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&temporary)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let path = String(decoding: temporary.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        defer {
            close(descriptor)
            unlink(path)
        }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: Self.encoder.encode(value))
        guard rename(path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func decodeSavedConfig(from data: Data) throws -> KineticConfig {
        try JSONDecoder().decode(KineticConfig.self, from: data)
    }

    private static func decodeProfileConfig(from data: Data) throws -> KineticConfig {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["mice"] is [String: Any] else { throw ConfigImportError.notKineticSettings }

        // Saved configs can omit the version. An explicit invalid version must not default.
        if let rawVersion = root["version"] {
            guard let number = rawVersion as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let version = number as? Int, version >= 1 else { throw ConfigImportError.notKineticSettings }
            guard version <= KineticConfig().version else { throw ConfigImportError.newerVersion(version) }
        }
        return try decodeSavedConfig(from: data)
    }

    public static func exportData(_ config: KineticConfig) throws -> Data {
        try encoder.encode(config)
    }

    public static func importConfig(from data: Data) throws -> KineticConfig {
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let version = root["version"] as? Int,
            root["mice"] is [String: Any]
        else {
            throw ConfigImportError.notKineticSettings
        }
        guard version <= KineticConfig().version else {
            throw ConfigImportError.newerVersion(version)
        }
        return try JSONDecoder().decode(KineticConfig.self, from: data)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func withExclusiveLock<Result>(_ body: () throws -> Result) throws -> Result {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
