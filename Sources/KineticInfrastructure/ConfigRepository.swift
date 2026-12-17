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
    private let uptime: @Sendable () -> UInt64

    private struct TestRecord: Codable {
        var test: BindingTest
        let expected: KineticAction
        let configRevision: ConfigRevision
    }

    private struct ConfigRevision: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int
        let changeSeconds: Int
        let changeNanoseconds: Int

        init(_ file: stat) {
            device = file.st_dev
            inode = file.st_ino
            birthSeconds = file.st_birthtimespec.tv_sec
            birthNanoseconds = file.st_birthtimespec.tv_nsec
            changeSeconds = file.st_ctimespec.tv_sec
            changeNanoseconds = file.st_ctimespec.tv_nsec
        }
    }

    private func configRevision() -> ConfigRevision? {
        let descriptor = open(configURL.path, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var file = stat()
        guard fstat(descriptor, &file) == 0, (file.st_mode & S_IFMT) == S_IFREG else { return nil }
        return ConfigRevision(file)
    }

    private func configForTest(at revision: ConfigRevision) throws -> KineticConfig? {
        guard configRevision() == revision else { return nil }
        let config = try Self.decodeProfileConfig(from: Data(contentsOf: configURL))
        return configRevision() == revision ? config : nil
    }

    private var testURL: URL { directory.appendingPathComponent(".binding-test.json") }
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

    init(
        directory: URL, profileAgentPIDs: @escaping @Sendable () -> [Int32],
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.uptime = uptime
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
        (try? loadSnapshot(quarantineCorruption: true).config) ?? KineticConfig()
    }

    public func loadSnapshot(quarantineCorruption: Bool = false) throws -> ConfigSnapshot {
        do {
            return try readDocument().snapshot
        } catch is DecodingError where quarantineCorruption {
            return try withExclusiveLock { try readDocumentLocked().snapshot }
        }
    }

    private static var recoveredDocument: Document {
        var config = KineticConfig()
        config.agentEnabled = false
        return Document(config: config)
    }

    private func readDocument() throws -> Document {
        try committedConfig({ try Self.decodeDocument($0) }, missing: Document(config: KineticConfig()))
            ?? Self.recoveredDocument
    }

    private func committedConfig<T>(_ decode: (Data) throws -> T, missing: T) throws -> T? {
        let data: Data
        do {
            data = try Data(contentsOf: configURL)
        } catch CocoaError.fileReadNoSuchFile {
            var backup = stat()
            guard lstat(backupURL.path, &backup) == -1, errno == ENOENT else { return nil }
            return missing
        }
        return try decode(data)
    }

    private func readDocumentLocked() throws -> Document {
        do {
            return try readDocument()
        } catch is DecodingError {
            guard rename(configURL.path, backupURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return Self.recoveredDocument
        }
    }

    @discardableResult
    public func update(_ edit: ConfigEdit) throws -> KineticConfig {
        try commit(.edit(edit)).snapshot.config
    }

    public func commit(_ change: ConfigChange) throws -> (snapshot: ConfigSnapshot, changed: Bool) {
        try withExclusiveLock {
            var document: Document
            switch change {
            case .replace, .restore:
                do {
                    document = try readDocument()
                } catch is DecodingError {
                    throw RecoveryError.stale
                }
            case .edit, .menu:
                document = try readDocumentLocked()
            }
            let prior = document.config
            var config = prior
            var kind = RecoveryKind.edit
            var recordsUndo = true
            var rotatesRevision = true
            var consumesRecovery = false

            switch change {
            case let .edit(edit):
                switch edit {
                case .setAgentEnabled:
                    recordsUndo = false
                    rotatesRevision = false
                case .completeOnboarding:
                    recordsUndo = false
                    if prior.onboardingDone { return (document.snapshot, false) }
                    document.recovery = History()
                default: break
                }
                edit.apply(to: &config)
            case let .menu(edits):
                for edit in edits {
                    switch edit {
                    case .setPaused, .setReverseVertical, .setAcceleration, .setFKeyMode, .setPointerSpeed:
                        edit.apply(to: &config)
                    default:
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
            case let .replace(replacement, replacementKind, expected):
                guard replacementKind != .edit else { throw CocoaError(.fileWriteUnknown) }
                var presented = expected.config
                presented.agentEnabled = prior.agentEnabled
                guard expected.history.revision == document.revision, presented == prior else {
                    throw RecoveryError.stale
                }
                config = replacement
                config.agentEnabled = prior.agentEnabled
                config.onboardingDone = true
                kind = replacementKind
            case let .restore(action):
                let controls = document.snapshot.history
                let slot: Slot
                if action == controls.checkpoint, let checkpoint = document.recovery.checkpoint {
                    slot = checkpoint
                    document.recovery = History()
                } else if action == controls.undo, let undo = document.recovery.edit {
                    slot = undo
                    document.recovery.edit = nil
                    document.recovery.undo = nil
                } else {
                    throw RecoveryError.stale
                }
                config = slot.config
                config.agentEnabled = prior.agentEnabled
                config.onboardingDone = prior.onboardingDone || config.onboardingDone
                recordsUndo = false
                consumesRecovery = true
            }

            guard config != prior || consumesRecovery else { return (document.snapshot, false) }
            if recordsUndo {
                let slot = Slot(id: UUID(), kind: kind, config: prior)
                document.recovery.undo = slot.id
                if kind == .edit {
                    document.recovery.edit = slot
                } else {
                    document.recovery.edit = nil
                    document.recovery.checkpoint = slot
                }
            }
            document.config = config
            if rotatesRevision || document.revision == nil { document.revision = UUID() }
            try Self.writeAtomically(document, to: configURL)
            if config != prior { invalidateTestLocked() }
            return (document.snapshot, true)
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
                  try committedConfig(Self.decodeSavedConfig, missing: KineticConfig())?.showMenuBarIcon == target else { return false }
            try Self.writeAtomically(status, to: statusURL)
            return true
        }
    }

    public func hasLiveProfileWriter(_ status: AgentStatus) -> Bool {
        guard status.writer != nil, let pid = status.writerPID else { return false }
        return profileAgentPIDs() == [pid]
    }

    public func beginTest(_ test: BindingTest, expected: KineticConfig) throws -> Bool {
        try withExclusiveLock {
            let time = uptime()
            guard test.phase == .requested, test.issued <= time, time < test.deadline,
                  let revision = configRevision(), let config = try configForTest(at: revision), config == expected,
                  let action = validatedTestAction(test, config: config) else { return false }
            if let current = loadTestRecord()?.test, current.writer == test.writer, !current.phase.isSettled {
                let deadline = current.deadline
                if current.issued <= time, time < deadline || time - deadline < BindingTest.handshake {
                    return false
                }
            }
            try Self.writeAtomically(TestRecord(test: test, expected: action, configRevision: revision), to: testURL)
            return true
        }
    }

    public func readTest(_ id: UUID) throws -> BindingTest? {
        try withExclusiveLock {
            guard let test = loadTestRecord()?.test, test.id == id, test.issued <= uptime(),
                  let status = try? readStatus(), status.writer == test.writer,
                  hasLiveProfileWriter(status) else { return nil }
            return test
        }
    }

    public func advanceTest(_ old: BindingTest, to phase: BindingTest.Phase) throws -> Bool {
        try withExclusiveLock {
            guard var record = loadTestRecord(), record.test == old, old.issued <= uptime(),
                  let status = try? readStatus(), status.writer == old.writer, hasLiveProfileWriter(status) else { return false }
            switch (old.phase, phase) {
            case (.requested, .ready), (.ready, .confirmed):
                guard try validate(record), uptime() < old.deadline else { return false }
            case (.armed, .expired), (.cancelling, .expired), (.cancelling, .cancelled):
                break
            case (.running, .sent), (.running, .ignored), (.running, .failed):
                guard uptime() < old.deadline else { return false }
            case (_, .unavailable) where !old.phase.isSettled:
                break
            default:
                return false
            }
            record.test.phase = phase
            try Self.writeAtomically(record, to: testURL)
            return true
        }
    }

    public func requestCancellation(_ id: UUID, writer: UUID) throws -> BindingTest? {
        try withExclusiveLock {
            guard var record = loadTestRecord(), record.test.id == id, record.test.writer == writer,
                  record.test.phase.canCancel else { return nil }
            if case let .armed(tick) = record.test.phase {
                record.test.phase = .cancelling(armedAt: tick)
            } else {
                record.test.phase = .cancelled
            }
            try Self.writeAtomically(record, to: testURL)
            return record.test
        }
    }

    /// The tap enters without its state lock. It takes that lock only after this nonblocking file lock.
    public func recordClaim(_ armed: BindingTest, route: (() -> Bool) -> Void) {
        try? withExclusiveLock(nonblocking: true) {
            guard case let .armed(tick) = armed.phase, var record = loadTestRecord(), record.test == armed,
                  record.expected.category == .mouse,
                  let status = try? readStatus(), status.writer == armed.writer,
                  status.eventTapActive, status.accessibilityGranted else { return }
            route {
                let now = uptime()
                guard record.test == armed, tick <= now, now < armed.deadline,
                      configRevision() == record.configRevision else { return false }
                record.test.phase = .running(startedAt: now)
                return (try? Self.writeAtomically(record, to: testURL)) != nil
            }
        }
    }

    public func takeTest(
        _ confirmed: BindingTest, tapUsable: () -> Bool = { true },
        install: (BindingTest, KineticAction) -> Bool
    ) throws -> KineticAction? {
        try withExclusiveLock {
            guard var record = loadTestRecord(), record.test == confirmed, confirmed.phase == .confirmed,
                  confirmed.issued <= uptime(),
                  let config = try configForTest(at: record.configRevision),
                  let action = validatedTestAction(confirmed, config: config), action == record.expected,
                  tapUsable() else { return nil }
            let tick = uptime()
            guard tick < confirmed.deadline else { return nil }
            record.test.phase = action.category == .mouse ? .armed(armedAt: tick) : .running(startedAt: tick)
            try Self.writeAtomically(record, to: testURL)
            if action.category == .mouse, !install(record.test, action) {
                record.test.phase = .unavailable
                do {
                    try Self.writeAtomically(record, to: testURL)
                } catch {
                    unlink(testURL.path)
                    throw error
                }
                return nil
            }
            return action
        }
    }

    public func removeTest(_ id: UUID, writer: UUID) throws {
        try withExclusiveLock {
            guard let test = loadTestRecord()?.test, test.id == id, test.writer == writer,
                  test.phase.isSettled else { return }
            if unlink(testURL.path) != 0, errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// The committed file revision already invalidated this request; record that for both processes.
    private func invalidateTestLocked() {
        guard var record = loadTestRecord() else { return }
        switch record.test.phase {
        case .requested, .ready, .confirmed:
            record.test.phase = .unavailable
        case let .armed(tick):
            record.test.phase = .cancelling(armedAt: tick)
        default:
            return
        }
        try? Self.writeAtomically(record, to: testURL)
    }

    private func loadTestRecord() -> TestRecord? {
        guard let data = try? Data(contentsOf: testURL) else { return nil }
        guard let record = try? JSONDecoder().decode(TestRecord.self, from: data),
              (2..<Int.max).contains(record.test.button) else { return nil }
        let tick: UInt64
        switch record.test.phase {
        case let .armed(armedAt), let .cancelling(armedAt): tick = armedAt
        case let .running(startedAt): tick = startedAt
        default: tick = record.test.issued
        }
        guard record.test.issued <= tick, tick <= uptime() else { return nil }
        return record
    }

    private func validate(_ record: TestRecord) throws -> Bool {
        guard let config = try configForTest(at: record.configRevision) else { return false }
        return validatedTestAction(record.test, config: config) == record.expected
    }

    private func validatedTestAction(_ test: BindingTest, config: KineticConfig) -> KineticAction? {
        guard let status = try? readStatus(), status.writer == test.writer, hasLiveProfileWriter(status),
              status.eventTapActive, status.accessibilityGranted, config.agentEnabled, !config.paused,
              test.isSelectable(in: config, devices: status.devices) else { return nil }
        return test.assignment(in: config)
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
    ) throws -> (ConfigSnapshot, AgentStatus)? {
        try withExclusiveLock {
            let time = now()
            guard time < deadline else { return nil }
            let status = try readStatus()
            guard status.requestID == nonce else { return nil }
            if let request {
                guard request.ready, request.isCurrent(at: time), request == (try loadProfile(for: bundle)),
                      request.writer == status.writer else { return nil }
            }
            guard let snapshot = try committedConfig(Self.decodeProfileSnapshot, missing: ConfigSnapshot()) else { return nil }
            guard status.confirmedProfile(config: snapshot.config).key != nil, hasLiveProfileWriter(status) else { return nil }
            let finished = now()
            guard finished < deadline else { return nil }
            if let request {
                guard request.isCurrent(at: finished), try removeProfile() else { return nil }
            }
            return (snapshot, status)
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

    private struct SavedConfig: Decodable {
        let config: KineticConfig

        private enum CodingKeys: String, CodingKey { case version }

        init(from decoder: Decoder) throws {
            let root = try decoder.container(keyedBy: CodingKeys.self)
            let currentVersion = KineticConfig().version
            if root.contains(.version) {
                guard let version = try? root.decode(Int.self, forKey: .version) else {
                    throw ConfigImportError.notKineticSettings
                }
                guard version <= currentVersion else { throw ConfigImportError.newerVersion(version) }
            }
            var config = try KineticConfig(from: decoder)
            config.version = currentVersion
            self.config = config
        }
    }

    private static func decodeSavedConfig(from data: Data) throws -> KineticConfig {
        try JSONDecoder().decode(SavedConfig.self, from: data).config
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

    private static func decodeProfileSnapshot(from data: Data) throws -> ConfigSnapshot {
        try decodeDocument(data, config: decodeProfileConfig(from: data)).snapshot
    }

    private struct Slot: Codable {
        let id: UUID
        let kind: RecoveryKind
        let config: KineticConfig
    }

    private struct History: Codable {
        var version = 1
        var undo: UUID?
        var edit: Slot?
        var checkpoint: Slot?
    }

    private struct Document: Encodable {
        enum CodingKeys: String, CodingKey {
            case revision = "_revision"
            case recovery = "_recovery"
        }

        var config: KineticConfig
        var revision: UUID?
        var recovery = History()

        var snapshot: ConfigSnapshot {
            func action(for slot: Slot?) -> RecoveryAction? {
                guard let revision, let slot else { return nil }
                return RecoveryAction(slot: slot.id, revision: revision, kind: slot.kind)
            }
            let undo = recovery.undo == nil ? nil : action(for: recovery.edit ?? recovery.checkpoint)
            return ConfigSnapshot(config: config, history: HistoryControls(
                revision: revision, undo: undo, checkpoint: action(for: recovery.checkpoint)
            ))
        }

        func encode(to encoder: Encoder) throws {
            try config.encode(to: encoder)
            var metadata = encoder.container(keyedBy: CodingKeys.self)
            try metadata.encodeIfPresent(revision, forKey: .revision)
            if recovery.undo != nil || recovery.checkpoint != nil {
                try metadata.encode(recovery, forKey: .recovery)
            }
        }
    }

    private static func decodeDocument(_ data: Data, config: KineticConfig? = nil) throws -> Document {
        var document = Document(config: try config ?? decodeSavedConfig(from: data))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let revision = root[Document.CodingKeys.revision.rawValue] as? String,
              let id = UUID(uuidString: revision) else { return document }
        document.revision = id
        if let raw = root[Document.CodingKeys.recovery.rawValue] as? [String: Any],
           let history = try? decodeHistory(raw) {
            document.recovery = history
        }
        return document
    }

    private static func decodeHistory(_ raw: [String: Any]) throws -> History? {
        let data = try JSONSerialization.data(withJSONObject: raw)
        let history = try JSONDecoder().decode(History.self, from: data)
        guard history.version == 1 else { return nil }
        if let edit = history.edit {
            guard edit.kind == .edit, edit.id == history.undo, edit.id != history.checkpoint?.id,
                  try canonicalConfig(edit.config, matches: raw["edit"]) else { return nil }
        } else if let undo = history.undo, undo != history.checkpoint?.id {
            return nil
        }
        if let checkpoint = history.checkpoint {
            guard checkpoint.kind != .edit, try canonicalConfig(checkpoint.config, matches: raw["checkpoint"])
            else { return nil }
        }
        return history
    }

    private static func canonicalConfig(_ config: KineticConfig, matches rawSlot: Any?) throws -> Bool {
        guard config.version == KineticConfig().version, let slot = rawSlot as? [String: Any],
              var saved = slot["config"] as? [String: Any],
              let hiddenDevices = saved["hiddenDevices"] as? [String],
              var canonical = try JSONSerialization.jsonObject(with: encoder.encode(config)) as? [String: Any]
        else { return false }

        saved["hiddenDevices"] = hiddenDevices.sorted()
        canonical["hiddenDevices"] = config.hiddenDevices.sorted()
        // JSON bytes distinguish booleans from integers, unlike NSNumber equality.
        return try JSONSerialization.data(withJSONObject: saved, options: .sortedKeys)
            == JSONSerialization.data(withJSONObject: canonical, options: .sortedKeys)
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
        let currentVersion = KineticConfig().version
        guard version <= currentVersion else {
            throw ConfigImportError.newerVersion(version)
        }
        var config = try JSONDecoder().decode(KineticConfig.self, from: data)
        config.version = currentVersion
        return config
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func withExclusiveLock<Result>(
        nonblocking: Bool = false, _ body: () throws -> Result
    ) throws -> Result {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { close(descriptor) }
        guard flock(descriptor, nonblocking ? LOCK_EX | LOCK_NB : LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
