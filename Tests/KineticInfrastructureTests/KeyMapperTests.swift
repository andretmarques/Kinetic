import Foundation
import KineticDomain
import Synchronization
import Testing
@testable import KineticInfrastructure

@Suite struct KeyMapperTests {
    private typealias Row = [String: UInt64]
    private static let source = "HIDKeyboardModifierMappingSrc"
    private static let destination = "HIDKeyboardModifierMappingDst"
    private let keyboard = DeviceInfo(kind: .keyboard, vendorID: 0x46d, productID: 1, name: "K", isApple: false, isBuiltIn: false)
    private let aToB = row(0x7_0000_0004, 0x7_0000_0005)
    private let cToD = row(0x7_0000_0006, 0x7_0000_0007)
    private let f11 = row(0x7_0000_0044, 0xC_0000_00EA)
    private let altToWin = row(0x7_0000_00E2, 0x7_0000_00E3)

    private static func row(_ source: UInt64, _ destination: UInt64) -> Row {
        [Self.source: source, Self.destination: destination]
    }

    private enum Read: Sendable {
        case rows([Row]), nilValue, invalid(String), boolean, fraction, negative, failed
    }

    private enum Write: Sendable {
        case accept, reject, ignore
    }

    private enum FixtureError: Error { case unavailable }

    private final class Service: Sendable {
        struct State {
            var rows: [Row]
            var reads: [Read] = []
            var readCount = 0
            var loseIdentityOnRead = false
            var nextWrite: Write = .accept
            var beforeWrite: (@Sendable () -> Void)?
            var attempts: [[Row]] = []
            var identityAvailable = true
        }

        let storage: Mutex<State>
        let id: UInt64
        let vendor: UInt64
        let primaryUsage: UInt64
        let conforms: Bool

        init(_ id: UInt64, _ rows: [Row], vendor: UInt64 = 0x46d, primaryUsage: UInt64 = 6, conforms: Bool = true) {
            self.id = id
            self.vendor = vendor
            self.primaryUsage = primaryUsage
            self.conforms = conforms
            storage = Mutex(State(rows: rows))
        }

        var rows: [Row] { storage.withLock { $0.rows } }
        var attempts: [[Row]] { storage.withLock { $0.attempts } }

        var service: KeyboardService {
            KeyboardService(
                identity: {
                    guard self.storage.withLock({ $0.identityAvailable }) else { return nil }
                    return .init(id: self.id, vendor: self.vendor, product: 1, page: 1,
                                 usage: self.primaryUsage, conforms: self.conforms)
                },
                read: {
                    try self.storage.withLock { state -> Any? in
                        state.readCount += 1
                        if state.loseIdentityOnRead { state.identityAvailable = false }
                        guard !state.reads.isEmpty else { return state.rows }
                        switch state.reads.removeFirst() {
                        case let .rows(rows): return rows
                        case .nilValue: return nil
                        case let .invalid(value): return value
                        case .boolean: return [[KeyMapperTests.source: true, KeyMapperTests.destination: 9] as [String: Any]]
                        case .fraction: return [[KeyMapperTests.source: 1.5, KeyMapperTests.destination: 9] as [String: Any]]
                        case .negative: return [[KeyMapperTests.source: -1, KeyMapperTests.destination: 9]]
                        case .failed: throw FixtureError.unavailable
                        }
                    }
                },
                write: { rows in
                    let beforeWrite = self.storage.withLock { state in
                        defer { state.beforeWrite = nil }
                        return state.beforeWrite
                    }
                    beforeWrite?()
                    return self.storage.withLock { state in
                        state.attempts.append(rows)
                        defer { state.nextWrite = .accept }
                        switch state.nextWrite {
                        case .accept: state.rows = rows
                        case .reject: return false
                        case .ignore: break
                        }
                        return true
                    }
                }
            )
        }
    }

    private final class Fixture: Sendable {
        let directory: URL
        let services: Mutex<[Service]>
        let boot = UUID()

        init(_ services: [Service]) throws {
            self.services = Mutex(services)
            let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
            directory = temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func mapper() -> KeyMapper { mapper(boot: boot) }

        func mapper(boot: UUID?) -> KeyMapper {
            KeyMapper(directory: directory, boot: boot) { [self] in
                services.withLock { $0.map(\.service) }
            }
        }
    }

    private func config() -> KineticConfig {
        var config = KineticConfig()
        config.keyboard.fKeyMode = .mac
        config.keyboards[keyboard.key] = KeyboardDeviceSettings(swapAltWin: true, macFunctionKeys: true)
        return config
    }

    private func apply(_ mapper: KeyMapper, _ config: KineticConfig, locked: Bool = false, force: Bool = false) {
        let keyboards = config.isEnabled(keyboard) ? [KeyboardMapping(device: keyboard, config: config, fnLocked: locked)] : []
        mapper.apply(config: config, keyboards: keyboards, force: force)
    }

    @Test func preservesPeers() throws {
        let otherAlt = Self.row(0x7_0000_00E2, 0x7_0000_00E4)
        let first = Service(11, [aToB, altToWin])
        let second = Service(12, [cToD, otherAlt])
        let apple = Service(21, [aToB], vendor: 0x05AC)
        let mouse = Service(22, [cToD], primaryUsage: 2)
        let notConforming = Service(23, [], conforms: false)
        let duplicate = Service(24, [])
        let duplicatePeer = Service(24, [cToD])
        let fixture = try Fixture([first, second, apple, mouse, notConforming, duplicate, duplicatePeer])
        let mapper = fixture.mapper()

        apply(mapper, config())
        mapper.drain()
        #expect(first.rows.count == 13)
        #expect(second.rows.count == 13)
        #expect(Array(first.rows.prefix(2)) == [aToB, altToWin])
        #expect(Array(second.rows.prefix(2)) == [cToD, otherAlt])
        #expect(first.rows.contains(f11))
        #expect(second.rows.contains(f11))

        apply(mapper, config(), locked: true)
        mapper.drain()
        #expect(first.rows.count == 5)
        #expect(second.rows.count == 5)

        mapper.restore()
        #expect(first.rows == [aToB, altToWin])
        #expect(second.rows == [cToD, otherAlt])
        for decoy in [apple, mouse, notConforming, duplicate, duplicatePeer] {
            #expect(decoy.attempts.isEmpty)
        }
    }

    enum Cleanup: CaseIterable, Sendable {
        case force, pause, hide, quit
    }

    @Test(arguments: Cleanup.allCases) func externalWins(cleanup: Cleanup) throws {
        let added = Self.row(0x7_0000_001E, UInt64.max)
        let changedF11 = Self.row(0x7_0000_0044, 0xC_0000_00E9)
        let updatedF11 = Self.row(0x7_0000_0044, 0xC_0000_00E2)
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        var config = config()
        apply(mapper, config)
        mapper.drain()
        #expect(service.rows.contains(f11))
        service.storage.withLock { state in
            state.rows = state.rows.map { $0 == f11 ? changedF11 : $0 } + [added]
        }

        config.keyboard.fKeyOverrides["11"] = .mute
        apply(mapper, config)
        mapper.drain()
        #expect(service.rows.contains(changedF11))
        #expect(!service.rows.contains(updatedF11))
        switch cleanup {
        case .force:
            apply(mapper, config, force: true)
            mapper.drain()
            #expect(service.attempts.count == 1)
            mapper.restore()
        case .pause:
            config.paused = true
            apply(mapper, config)
        case .hide:
            config.hiddenDevices.insert(keyboard.key)
            apply(mapper, config)
        case .quit:
            mapper.restore()
        }
        mapper.drain()
        #expect(service.rows == [aToB, changedF11, added])

        config.paused = false
        config.hiddenDevices.remove(keyboard.key)
        service.storage.withLock { $0.rows.removeAll { $0 == changedF11 } }
        apply(mapper, config)
        mapper.drain()
        #expect(service.rows.contains(updatedF11))
        mapper.restore()
        #expect(service.rows == [aToB, added])
    }

    @Test func retryAndNoOp() throws {
        for reads: [Read] in [
            [.nilValue, .rows([aToB])], [.nilValue, .failed], [.invalid("not an array")], [.rows([[:]])],
            [.rows([aToB.merging(["extra": 1]) { first, _ in first }])],
            [.rows([aToB, aToB])], [.boolean], [.fraction], [.negative], [.failed],
            [.rows([aToB]), .nilValue], [.rows([aToB]), .rows([[:]])], [.rows([aToB]), .rows([cToD])]
        ] {
            let service = Service(11, [aToB])
            let fixture = try Fixture([service])
            let mapper = fixture.mapper()
            service.storage.withLock { $0.reads = reads }
            apply(mapper, config(), force: true)
            mapper.drain()
            #expect(service.attempts.isEmpty, "\(reads)")
            #expect(service.rows == [aToB])
            service.storage.withLock { $0.reads = [] }
            apply(mapper, config())
            mapper.drain()
            #expect(service.rows.contains(f11))
        }

        for result: Write in [.reject, .ignore, .accept] {
            let service = Service(11, [])
            let fixture = try Fixture([service])
            let mapper = fixture.mapper()
            service.storage.withLock { state in
                state.nextWrite = result
                if result == .accept { state.reads = [.rows([]), .rows([]), .failed] }
            }
            apply(mapper, config())
            mapper.drain()
            #expect(service.attempts.count == 1)
            #expect(service.storage.withLock { $0.readCount } == (result == .reject ? 2 : 3))
            service.storage.withLock { $0.rows = [] }

            apply(mapper, config())
            mapper.drain()
            #expect(service.attempts.count == 2)
            #expect(service.rows.contains(f11))

            service.storage.withLock { $0.rows.reverse() }
            for force in [false, true] { apply(mapper, config(), force: force) }
            mapper.drain()
            #expect(service.attempts.count == 2)

            service.storage.withLock { $0.rows.removeAll { $0 == f11 } }
            apply(mapper, config(), force: true)
            mapper.drain()
            #expect(service.attempts.count == 3)
            #expect(service.rows.contains(f11))
        }

        let replaced = Service(11, [aToB])
        let unaffected = Service(12, [cToD])
        let fixture = try Fixture([replaced, unaffected])
        let mapper = fixture.mapper()
        replaced.storage.withLock { $0.loseIdentityOnRead = true }
        apply(mapper, config())
        mapper.drain()
        #expect(replaced.attempts.isEmpty)
        #expect(unaffected.rows.contains(f11))
    }

    /// Assumes macOS returns no value, rather than an empty list, until something first maps a connected keyboard (not proven natively).
    @Test func mapsKeyboardWithoutAMapping() throws {
        let service = Service(11, [])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        service.storage.withLock { $0.reads = [.nilValue, .nilValue] }
        apply(mapper, config())
        mapper.drain()
        #expect(service.rows.contains(f11))
        #expect(service.rows.contains(altToWin))

        service.storage.withLock {
            $0.rows.append(aToB)
            $0.reads = [.nilValue, .nilValue]
        }
        let mapped = service.rows
        apply(mapper, config(), locked: true)
        mapper.drain()
        #expect(service.attempts.count == 1, "a missing value never overrides entries known to be there")
        #expect(service.rows == mapped)

        service.storage.withLock { $0.reads = [] }
        mapper.restore()
        #expect(service.rows == [aToB])
    }

    @Test func rejectedWritePreservesIdenticalForeignMapping() throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        apply(mapper, config(), locked: true)
        mapper.drain()
        try #require(service.rows.contains(altToWin))
        try #require(!service.rows.contains(f11))
        let journal = fixture.directory.appendingPathComponent("keyboard-claims.json")
        let previousJournal = try Data(contentsOf: journal)

        service.storage.withLock { $0.nextWrite = .reject }
        apply(mapper, config())
        mapper.drain()
        try #require(service.attempts.count == 2)
        try #require(!service.rows.contains(f11))
        #expect(try Data(contentsOf: journal) == previousJournal)

        service.storage.withLock { $0.rows.append(f11) }
        fixture.mapper().restore()
        #expect(service.rows == [aToB, f11])
    }

    @Test(arguments: [false, true]) func driftDoesNotReviveDisprovedClaim(disprovedOnSecondRead: Bool) throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        apply(mapper, config())
        mapper.drain()
        try #require(service.rows.contains(f11))

        let replacement = Self.row(0x7_0000_0044, 0xC_0000_00E9)
        service.storage.withLock { state in
            let first = state.rows
            let replaced = state.rows.map { $0 == f11 ? replacement : $0 }
            state.rows = replaced + [cToD]
            state.reads = [.rows(disprovedOnSecondRead ? first : replaced), .rows(state.rows)]
        }
        apply(mapper, config(), locked: true)
        mapper.drain()
        try #require(service.attempts.count == 1)

        service.storage.withLock { state in
            state.rows = state.rows.map { $0 == replacement ? f11 : $0 }
        }
        fixture.mapper().restore()
        #expect(service.rows == [aToB, f11, cToD])
    }

    @Test func unverifiedWritePreservesPendingMapping() throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        var config = config()
        apply(mapper, config)
        mapper.drain()
        let oldRows = service.rows
        let updatedF11 = Self.row(0x7_0000_0044, 0xC_0000_00E2)
        let journal = fixture.directory.appendingPathComponent("keyboard-claims.json")
        let previousJournal = try Data(contentsOf: journal)
        let staged = Mutex<Data?>(nil)
        service.storage.withLock { state in
            state.beforeWrite = { staged.withLock { $0 = try? Data(contentsOf: journal) } }
            state.reads = [.rows(oldRows), .rows(oldRows), .nilValue]
        }
        config.keyboard.fKeyOverrides["11"] = .mute
        apply(mapper, config)
        mapper.drain()
        let stagedJournal = try #require(staged.withLock { $0 })
        #expect(stagedJournal != previousJournal)
        #expect(try Data(contentsOf: journal) == stagedJournal)
        #expect(service.rows.contains(updatedF11))

        let unverified = oldRows.map { $0 == f11 ? updatedF11 : $0 }
        fixture.mapper().restore()
        #expect(service.rows == unverified)

        let restored = fixture.mapper()
        apply(restored, config)
        restored.drain()
        fixture.mapper().restore()
        #expect(service.rows == unverified)
        #expect(service.attempts.count == 2)
    }

    @Test func confirmedCleanupRetriesAfterOutageAndRejection() throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        apply(mapper, config())
        mapper.drain()
        let confirmed = service.rows
        try #require(confirmed.contains(f11))

        service.storage.withLock { $0.reads = [.rows(confirmed), .failed] }
        fixture.mapper().restore()
        #expect(service.attempts.count == 1)
        service.storage.withLock { $0.nextWrite = .reject }
        fixture.mapper().restore()
        #expect(service.attempts.count == 2)
        #expect(service.rows == confirmed)
        fixture.mapper().restore()
        #expect(service.rows == [aToB])
    }

    @Test func mismatchedReadbackDoesNotReviveDisprovedClaim() throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        var config = config()
        apply(mapper, config)
        mapper.drain()
        let oldRows = service.rows
        try #require(oldRows.contains(altToWin))
        try #require(oldRows.contains(f11))

        let updatedF11 = Self.row(0x7_0000_0044, 0xC_0000_00E2)
        let readback = oldRows.filter { $0 != altToWin }.map { $0 == f11 ? updatedF11 : $0 }
        service.storage.withLock { state in
            state.nextWrite = .ignore
            state.beforeWrite = { service.storage.withLock { $0.rows = readback } }
        }
        config.keyboard.fKeyOverrides["11"] = .mute
        apply(mapper, config)
        mapper.drain()
        try #require(service.attempts.count == 2)
        try #require(service.rows == readback)

        service.storage.withLock { $0.rows.append(altToWin) }
        fixture.mapper().restore()
        #expect(service.rows == readback + [altToWin])
    }

    enum InterruptedWrite: CaseIterable, Sendable {
        case rejectedAddition, acceptedCleanup, mismatchedUpdate
    }

    @Test(arguments: InterruptedWrite.allCases)
    func failedJournalRollbackPreservesIdenticalForeignMapping(operation: InterruptedWrite) throws {
        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        apply(mapper, config(), locked: operation == .rejectedAddition)
        mapper.drain()
        try #require(service.rows.contains(altToWin))
        try #require(service.rows.contains(f11) == (operation != .rejectedAddition))
        let updatedF11 = Self.row(0x7_0000_0044, 0xC_0000_00E2)
        let readback = service.rows.filter { $0 != altToWin }.map { $0 == f11 ? updatedF11 : $0 }

        let journal = fixture.directory.appendingPathComponent("keyboard-claims.json")
        let staged = fixture.directory.appendingPathComponent("staged.json")
        let previousJournal = try Data(contentsOf: journal)
        service.storage.withLock { state in
            if operation == .rejectedAddition { state.nextWrite = .reject }
            if operation == .mismatchedUpdate { state.nextWrite = .ignore }
            state.beforeWrite = {
                if operation == .mismatchedUpdate { service.storage.withLock { $0.rows = readback } }
                try? FileManager.default.moveItem(at: journal, to: staged)
                try? FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
            }
        }
        switch operation {
        case .acceptedCleanup:
            mapper.restore()
            try #require(service.rows == [aToB])
        case .mismatchedUpdate:
            var config = config()
            config.keyboard.fKeyOverrides["11"] = .mute
            apply(mapper, config)
            mapper.drain()
            try #require(service.rows == readback)
        case .rejectedAddition:
            apply(mapper, config())
            mapper.drain()
        }
        try #require(service.attempts.count == 2)
        try #require(!service.rows.contains(f11))
        var isDirectory: ObjCBool = false
        try #require(FileManager.default.fileExists(atPath: journal.path, isDirectory: &isDirectory))
        try #require(isDirectory.boolValue)
        #expect(try Data(contentsOf: staged) != previousJournal)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.moveItem(at: staged, to: journal)

        let beforeRestart = service.rows
        let recreated = operation == .mismatchedUpdate ? altToWin : f11
        service.storage.withLock { $0.rows.append(recreated) }
        fixture.mapper().restore()
        #expect(service.rows == beforeRestart + [recreated])
        #expect(service.attempts.count == 2)
    }

    @Test func recoversAfterRestart() throws {
        let drifted = Service(11, [aToB])
        let driftFixture = try Fixture([drifted])
        let driftMapper = driftFixture.mapper()
        drifted.storage.withLock { $0.reads = [.rows([aToB]), .rows([cToD])] }
        apply(driftMapper, config())
        driftMapper.drain()
        #expect(drifted.attempts.isEmpty)
        drifted.storage.withLock { $0.rows = [aToB, f11] }
        driftFixture.mapper().restore()
        #expect(drifted.rows == [aToB, f11])
        #expect(drifted.attempts.isEmpty)

        let service = Service(11, [aToB])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        let journal = fixture.directory.appendingPathComponent("keyboard-claims.json")
        let legacy = fixture.directory.appendingPathComponent("key-swaps.json")
        let original = Data(#"{"keyboard:046d:0001":{"vendor":1133,"product":1}}"#.utf8)
        try original.write(to: legacy)
        service.storage.withLock { $0.rows.append(altToWin) }
        mapper.restore()
        #expect(service.rows == [aToB, altToWin])
        #expect(service.attempts.isEmpty)

        let badClaims = #"{"boot":"\#(fixture.boot.uuidString)","claims":{"11/keyboard:046d:0001":[{}]}}"#
        let badIdentity = #"{"boot":"\#(fixture.boot.uuidString)","claims":{"unknown":{"owned":[],"pending":[]}}}"#
        for malformed in ["bad JSON", badClaims, badIdentity] {
            try Data(malformed.utf8).write(to: journal)
            apply(mapper, config(), force: true)
            mapper.restore()
            #expect(service.attempts.isEmpty)
            try FileManager.default.removeItem(at: journal)
        }
        let unknownBoot = fixture.mapper(boot: nil)
        apply(unknownBoot, config(), force: true)
        unknownBoot.drain()
        #expect(service.attempts.isEmpty)
        let missingDirectory = fixture.directory.appendingPathComponent("missing")
        let blocked = KeyMapper(directory: missingDirectory, boot: fixture.boot) { [service.service] }
        apply(blocked, config())
        blocked.drain()
        #expect(service.attempts.isEmpty)

        apply(mapper, config())
        mapper.drain()
        #expect(service.rows.contains(f11))
        fixture.mapper(boot: UUID()).restore()
        #expect(service.attempts.count == 1)
        let differentModel = Service(11, service.rows, vendor: 0x1234)
        fixture.services.withLock { $0 = [differentModel] }
        fixture.mapper().restore()
        #expect(differentModel.attempts.isEmpty)
        #expect(differentModel.rows.contains(f11))
        fixture.services.withLock { $0 = [service] }
        fixture.mapper().restore()
        #expect(service.rows == [aToB, altToWin])
        let legacyBytes = try Data(contentsOf: legacy)
        #expect(legacyBytes == original)
    }

    @Test func reconnectAndDrain() throws {
        let original = Service(11, [aToB])
        let replacement = Service(13, [cToD])
        let fixture = try Fixture([original])
        let mapper = fixture.mapper()
        var state = AgentState(config: config())

        func send(_ intent: AgentIntent) {
            for effect in AgentReducer.reduce(&state, intent) {
                if case let .applySettings(config, keyboards, _, force) = effect {
                    mapper.apply(config: config, keyboards: keyboards, force: force)
                }
            }
        }

        send(.devicesChanged([keyboard]))
        mapper.drain()
        #expect(original.rows.contains(f11))
        fixture.services.withLock { $0 = [replacement] }
        let effects = AgentReducer.reduce(&state, .devicesChanged([keyboard]))
        #expect(effects.isEmpty)
        mapper.refresh(state)
        mapper.drain()
        #expect(replacement.rows.first == cToD)
        #expect(replacement.rows.contains(f11))

        let writing = DispatchSemaphore(value: 0)
        let queued = DispatchSemaphore(value: 0)
        replacement.storage.withLock { state in
            state.beforeWrite = {
                writing.signal()
                _ = queued.wait(timeout: .now() + 5)
            }
        }
        var standard = config()
        standard.keyboard.fKeyMode = .standard
        send(.configLoaded(standard))
        #expect(writing.wait(timeout: .now() + 5) == .success)
        send(.configLoaded(config()))
        queued.signal()
        mapper.restore()
        #expect(replacement.rows == [cToD])
        #expect(replacement.attempts.map(\.count) == [13, 5, 13, 1])
        mapper.drain()
        #expect(replacement.attempts.last == [cToD])
        #expect(original.rows.contains(f11))
        fixture.services.withLock { $0 = [original, replacement] }
        fixture.mapper().restore()
        #expect(original.rows == [aToB])
        #expect(replacement.attempts.count == 4)
    }

    @Test func pendingNilIsNotEmpty() throws {
        let service = Service(11, [])
        let fixture = try Fixture([service])
        let mapper = fixture.mapper()
        service.storage.withLock { $0.nextWrite = .ignore }
        apply(mapper, config())
        mapper.drain()
        #expect(service.attempts.count == 1)
        service.storage.withLock { $0.reads = [.nilValue, .nilValue] }
        apply(mapper, config())
        mapper.drain()
        #expect(service.attempts.count == 1, "a nil read after an unverified write is not proof that the keyboard is empty")
    }
}
