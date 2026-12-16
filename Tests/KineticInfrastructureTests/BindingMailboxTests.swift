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
                #expect(try repo.advanceTest(armed, to: .cancelling(armedAt: 10)))
                #expect(try !repo.advanceTest(armed, to: .running(startedAt: 10)))
                let cancelling = try #require(try repo.readTest(click.id))
                #expect(try repo.advanceTest(cancelling, to: .running(startedAt: 10)))
                #expect(try !repo.advanceTest(cancelling, to: .cancelled))
                let running = try #require(try repo.readTest(click.id))
                #expect(try repo.advanceTest(running, to: .sent))
            } else {
                #expect(try repo.readTest(click.id)?.phase == .unavailable)
            }
        }
    }
}
