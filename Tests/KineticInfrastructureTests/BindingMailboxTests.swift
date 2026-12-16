import Foundation
import KineticDomain
import Testing
@testable import KineticInfrastructure

@Suite struct BindingMailboxTests {
    @Test func displayedBinding() {
        var config = KineticConfig()
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "Mouse", isApple: false, isBuiltIn: false)
        ConfigEdit.setButtonAction(mouse: "*", button: 3, .back).apply(to: &config)
        let test = BindingTest(id: UUID(), writer: UUID(), mouse: mouse.key, button: 3, issued: 1)
        #expect(test.assignment(in: config) == .back)
        #expect(test.isSelectable(in: config, devices: [mouse]))
        #expect(!test.isSelectable(in: config, devices: []))
        ConfigEdit.setButtonAction(mouse: mouse.key, button: 3, .mute).apply(to: &config)
        #expect(test.assignment(in: config) == .mute)
        #expect(test.isSelectable(in: config, devices: []))
        ConfigEdit.setDeviceHidden(key: mouse.key, true).apply(to: &config)
        #expect(!test.isSelectable(in: config, devices: [mouse]))
        ConfigEdit.setButtonAction(mouse: mouse.key, button: 3, .openApp(bundleID: "", name: "App")).apply(to: &config)
        #expect(test.assignment(in: config) == nil)
        ConfigEdit.setButtonAction(mouse: mouse.key, button: 3, .passThrough).apply(to: &config)
        #expect(test.assignment(in: config) == nil)
    }

    private func clickFixture(in directory: URL) throws -> (ConfigRepository, KineticConfig, AgentStatus) {
        let repo = ConfigRepository(directory: directory, profileAgentPIDs: { [42] }, uptime: { 10 })
        var config = KineticConfig()
        ConfigEdit.setButtonAction(mouse: "*", button: 3, .rightClick).apply(to: &config)
        try ConfigRepository.exportData(config).write(to: directory.appendingPathComponent("config.json"))
        var status = AgentStatus(eventTapActive: true, accessibilityGranted: true)
        status.writer = UUID()
        status.writerPID = 42
        try repo.saveStatus(status)
        return (repo, config, status)
    }

    @Test func failedMailboxCancellationLeavesReadyReplyUnconfirmed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (repo, config, status) = try clickFixture(in: directory)
        var state = SettingsState(config: config, status: status)
        state.agentRunning = true
        state.section = .buttons
        _ = SettingsReducer.reduce(&state, .statusLoaded(status, live: true))
        _ = SettingsReducer.reduce(&state, .buttonsScreenAppeared)
        let id = UUID()
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 10))
        let test = try #require(state.buttonTest)
        try #require(try repo.beginTest(test, expected: config))

        let lock = directory.appendingPathComponent(".config.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(SettingsReducer.reduce(&state, .cancelButtonTest) == [.cancelButtonTest(id)])
        #expect(throws: CocoaError.self) { try repo.requestCancellation(id, writer: test.writer) }
        #expect(state.buttonTestCancellationMessage != nil && !state.canTestButton(3))
        try FileManager.default.removeItem(at: lock)

        try #require(try repo.advanceTest(test, to: .ready))
        let ready = try #require(try repo.readTest(id))
        #expect(!SettingsReducer.reduce(&state, .testChanged(ready)).contains(.confirmButtonTest(id)))
        #expect(state.buttonTestCancellationMessage != nil && !state.canTestButton(3))
        #expect(try repo.requestCancellation(id, writer: test.writer)?.phase == .cancelled)
    }

    private let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "Mouse", isApple: false, isBuiltIn: false)

    private func confirmedClick(in directory: URL) throws -> (ConfigRepository, SettingsState, BindingTest) {
        let (repo, config, savedStatus) = try clickFixture(in: directory)
        var status = savedStatus
        status.devices = [mouse]
        var state = SettingsState(config: config, status: status)
        state.agentRunning = true
        state.section = .buttons
        _ = SettingsReducer.reduce(&state, .statusLoaded(status, live: true))
        _ = SettingsReducer.reduce(&state, .buttonsScreenAppeared)
        let id = UUID()
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 10))
        let test = try #require(state.buttonTest)
        try #require(try repo.beginTest(test, expected: config))

        try #require(try repo.advanceTest(test, to: .ready))
        let ready = try #require(try repo.readTest(id))
        #expect(SettingsReducer.reduce(&state, .testChanged(ready)) == [.confirmButtonTest(id)])
        try #require(try repo.advanceTest(ready, to: .confirmed))
        let confirmed = try #require(try repo.readTest(id))
        #expect(SettingsReducer.reduce(&state, .testChanged(confirmed)) == [.stopLearning])
        try #require(try repo.takeTest(confirmed) { _, _ in true } == .rightClick)
        return (repo, state, confirmed)
    }

    @Test func unreadArmStillClaimable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (repo, state, confirmed) = try confirmedClick(in: directory)
        let armed = try #require(try repo.readTest(confirmed.id))
        let early = confirmed.deadline + BindingTest.handshake
        let later = ConfigRepository(directory: directory, profileAgentPIDs: { [42] }, uptime: { early })
        let lock = directory.appendingPathComponent(".config.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try later.readTest(confirmed.id) }
        #expect(throws: CocoaError.self) { try later.requestCancellation(confirmed.id, writer: confirmed.writer) }
        try FileManager.default.removeItem(at: lock)

        #expect(!state.shouldTimeOutButtonTest(confirmed, now: early))
        var grants = 0
        for _ in 0..<2 {
            later.recordClaim(armed) { grant in
                if grant() { grants += 1 }
            }
        }
        #expect(grants == 1)
        #expect(try later.readTest(confirmed.id)?.phase == .running(startedAt: early))
    }

    enum Cancellation: CaseIterable {
        case profileSwitch, manualBeforeArmReply, manualAfterArmReply
    }

    @Test(arguments: Cancellation.allCases) func failedProfileCancellationKeepsArmPending(mode: Cancellation) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var (repo, state, test) = try confirmedClick(in: directory)
        let id = test.id
        if mode == .profileSwitch {
            #expect(SettingsReducer.reduce(&state, .selectMouse(mouse.key, now: 1)) == [.cancelButtonTest(id), .discardProfile(1)])
        } else {
            if mode == .manualAfterArmReply {
                let armed = try #require(try repo.readTest(id))
                #expect(SettingsReducer.reduce(&state, .testChanged(armed)).isEmpty)
            }
            #expect(SettingsReducer.reduce(&state, .cancelButtonTest) == [.cancelButtonTest(id)])
        }

        let lock = directory.appendingPathComponent(".config.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try repo.requestCancellation(id, writer: test.writer) }
        try FileManager.default.removeItem(at: lock)

        let armed = try #require(try repo.readTest(id))
        try #require(armed.phase == .armed(armedAt: 10))
        #expect(SettingsReducer.reduce(&state, .testChanged(armed)).isEmpty)
        #expect(!state.isIdentifyingButtons && !state.canTestButton(3))
        #expect(state.buttonTestCancellationID == id && state.buttonTestCancellationMessage != nil)
        #expect(state.buttonTest == (mode == .profileSwitch ? nil : armed))
        let cancelling = try #require(try repo.requestCancellation(id, writer: test.writer))
        try #require(cancelling.phase == .cancelling(armedAt: 10))
        #expect(SettingsReducer.reduce(&state, .testChanged(cancelling)).isEmpty)
        #expect(!state.isIdentifyingButtons && !state.canTestButton(3))
        #expect(state.buttonTestCancellationID == id && state.buttonTestCancellationMessage != nil)
        #expect(state.buttonTest == (mode == .profileSwitch ? nil : cancelling))
        #expect(state.shouldWakeButtonTest(cancelling))
        try #require(try repo.advanceTest(cancelling, to: .cancelled))
        let cancelled = try #require(try repo.readTest(id))
        #expect(SettingsReducer.reduce(&state, .testChanged(cancelled)) == [.finishButtonTest(id), .startLearning])
        #expect(state.canTestButton(3) && state.isIdentifyingButtons)
    }

    @Test func interruptedConfigEditInvalidatesConfirmedTest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (repo, config, status) = try clickFixture(in: directory)
        let writer = try #require(status.writer)
        let configURL = directory.appendingPathComponent("config.json")
        let bytes = try Data(contentsOf: configURL)
        let test = BindingTest(id: UUID(), writer: writer, mouse: "*", button: 3, issued: 10)
        try #require(try repo.beginTest(test, expected: config))
        try #require(try repo.advanceTest(test, to: .ready))
        let ready = try #require(try repo.readTest(test.id))
        try #require(try repo.advanceTest(ready, to: .confirmed))
        let confirmed = try #require(try repo.readTest(test.id))

        // Replace the file as an atomic save would, leaving the old mailbox behind.
        let replacement = directory.appendingPathComponent("replacement.json")
        try bytes.write(to: replacement)
        try #require(rename(replacement.path, configURL.path) == 0)
        #expect(try repo.takeTest(confirmed) { _, _ in
            Issue.record("Installed an arm from a replaced config")
            return true
        } == nil)
    }

    @Test func bindingMailbox() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = ConfigRepository(directory: directory, profileAgentPIDs: { [42] }, uptime: { 10 })
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try repo.update(.setButtonAction(mouse: "*", button: 3, .mute))
        let writer = UUID()
        let first = BindingTest(id: UUID(), writer: writer, mouse: "*", button: 3, issued: 10)
        #expect(try !repo.beginTest(first, expected: config))
        var status = AgentStatus(eventTapActive: true, accessibilityGranted: true)
        status.writer = writer
        status.writerPID = 42
        status.requestID = UUID()
        try repo.saveStatus(status)
        let profile = try repo.beginProfile(for: directory, writer: writer, now: 1)
        let profileURL = directory.appendingPathComponent(".profile-open.json")
        let originalProfile = try Data(contentsOf: profileURL)
        let mailbox = directory.appendingPathComponent(".binding-test.json")
        try Data("invalid".utf8).write(to: mailbox)
        #expect(try repo.readTest(first.id) == nil)
        #expect(try !repo.beginTest(first, expected: KineticConfig()))
        try FileManager.default.removeItem(at: mailbox)
        try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try repo.beginTest(first, expected: config) }
        #expect(try repo.readTest(first.id) == nil)
        try FileManager.default.removeItem(at: mailbox)
        #expect(try repo.beginTest(first, expected: config))
        #expect(try repo.advanceTest(first, to: .ready))
        #expect(try !repo.advanceTest(first, to: .ready))
        let ready = try #require(try repo.readTest(first.id))
        #expect(try repo.advanceTest(ready, to: .confirmed))
        let stale = try #require(try repo.readTest(first.id))
        try repo.update(.setButtonAction(mouse: "*", button: 3, .back))
        try repo.update(.setButtonAction(mouse: "*", button: 3, .mute))
        #expect(try repo.takeTest(stale) { _, _ in true } == nil)
        let second = BindingTest(id: UUID(), writer: writer, mouse: "*", button: 3, issued: 10)
        #expect(try repo.beginTest(second, expected: config))
        try repo.removeTest(first.id, writer: writer)
        #expect(try repo.advanceTest(second, to: .ready))
        let secondReady = try #require(try repo.readTest(second.id))
        #expect(try repo.advanceTest(secondReady, to: .confirmed))
        let confirmed = try #require(try repo.readTest(second.id))
        async let left = repo.takeTest(confirmed) { _, _ in true }
        async let right = repo.takeTest(confirmed) { _, _ in true }
        let actions = try await [left, right].compactMap { $0 }
        #expect(actions == [.mute])
        let running = try #require(try repo.readTest(second.id))
        #expect(try repo.advanceTest(running, to: .sent))
        #expect(try !repo.advanceTest(running, to: .ignored))
        #expect(repo.loadStatus() == status)
        #expect(try Data(contentsOf: profileURL) == originalProfile)
        #expect(try repo.markReady(profile, now: 1))
        try repo.removeTest(second.id, writer: UUID())
        #expect(try repo.readTest(second.id)?.phase == .sent)
        let clickConfig = try repo.update(.setButtonAction(mouse: "*", button: 3, .rightClick))
        for installSucceeds in [false, true] {
            let click = BindingTest(id: UUID(), writer: writer, mouse: "*", button: 3, issued: 10)
            #expect(try repo.beginTest(click, expected: clickConfig))
            #expect(try repo.advanceTest(click, to: .ready))
            let ready = try #require(try repo.readTest(click.id))
            #expect(try repo.advanceTest(ready, to: .confirmed))
            let confirmed = try #require(try repo.readTest(click.id))
            let taken = try repo.takeTest(confirmed) { record, action in
                #expect(record.phase == .armed(armedAt: 10))
                #expect(action == .rightClick)
                return installSucceeds
            }
            #expect(taken == (installSucceeds ? .rightClick : nil))
            if installSucceeds {
                let armed = try #require(try repo.readTest(click.id))
                #expect(try repo.requestCancellation(click.id, writer: UUID()) == nil)
                #expect(try repo.requestCancellation(click.id, writer: writer)?.phase == .cancelling(armedAt: 10))
                #expect(try !repo.advanceTest(armed, to: .running(startedAt: 10)))
                let cancelling = try #require(try repo.readTest(click.id))
                #expect(try !repo.advanceTest(cancelling, to: .running(startedAt: 10)))
                #expect(try repo.advanceTest(cancelling, to: .cancelled))
                let cancelled = try #require(try repo.readTest(click.id))
                #expect(try !repo.advanceTest(cancelled, to: .sent))
            } else {
                #expect(try repo.readTest(click.id)?.phase == .unavailable)
            }
        }
    }
}
