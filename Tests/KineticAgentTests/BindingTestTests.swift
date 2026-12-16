import CoreGraphics
import Foundation
import KineticDomain
import Testing
@testable import KineticInfrastructure
@testable import KineticAgent

@Suite @MainActor struct BindingTestTests {
    private let downPoint = CGPoint(x: 12, y: 34)
    private let dragPoint = CGPoint(x: 56, y: 78)
    private let upPoint = CGPoint(x: 90, y: 21)

    private func test() -> BindingTest {
        BindingTest(id: UUID(), writer: UUID(), mouse: "*", button: 3, issued: 1, phase: .armed(armedAt: 10))
    }

    private func event(_ type: CGEventType, _ point: CGPoint, tick: UInt64 = 20, number: Int64 = 145) throws -> CGEvent {
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center))
        event.timestamp = tick
        event.flags = .maskShift
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        event.setIntegerValueField(.mouseEventClickState, value: 2)
        event.setIntegerValueField(.mouseEventNumber, value: number)
        return event
    }

    @Test(arguments: [KineticAction.rightClick, .middleClick]) func clickPhases(action: KineticAction) throws {
        let tap = EventTap(uptime: { 20 }, testUsable: { true }, recordTestClaim: { _, route in route { true } }) { _, _ in Issue.record("Ordinary action ran") }
        let request = test()
        #expect(tap.installTest(request, action: action))
        let input: [CGEventType] = [.otherMouseDown, .otherMouseDragged, .otherMouseUp]
        let right: [CGEventType] = [.rightMouseDown, .rightMouseDragged, .rightMouseUp]
        var points: [CGPoint] = []
        let early = try event(.otherMouseDown, downPoint, tick: 15)
        #expect(tap.handle(type: .otherMouseDown, event: early)?.takeUnretainedValue().type == .otherMouseDown)
        let earlyUp = try event(.otherMouseUp, upPoint, tick: 19)
        #expect(tap.handle(type: .otherMouseUp, event: earlyUp)?.takeUnretainedValue().type == .otherMouseUp)
        let tagged = try event(.otherMouseDown, downPoint)
        tagged.setIntegerValueField(.eventSourceUserData, value: EventPoster.tag)
        #expect(tap.handle(type: .otherMouseDown, event: tagged)?.takeUnretainedValue() === tagged)
        for (index, point) in [downPoint, dragPoint, upPoint].enumerated() {
            let source = try event(input[index], point)
            let output = try #require(tap.handle(type: input[index], event: source)?.takeUnretainedValue())
            points.append(output.location)
            #expect(output === source)
            #expect(output.type == (action == .rightClick ? right[index] : input[index]))
            #expect(output.getIntegerValueField(.mouseEventButtonNumber) == (action == .rightClick ? 1 : 2))
            #expect(output.timestamp == 20)
            #expect(output.flags == .maskShift)
            #expect(output.getIntegerValueField(.mouseEventClickState) == 2)
            #expect(output.getIntegerValueField(.mouseEventNumber) == 145)
            #expect(!tap.retireTest(request.id))
            if index == 0 {
                let overlap = try event(.otherMouseDown, downPoint, number: 146)
                let overlapUp = try event(.otherMouseUp, upPoint, number: 146)
                #expect(tap.handle(type: .otherMouseDown, event: overlap) == nil)
                #expect(tap.handle(type: .otherMouseUp, event: overlapUp) == nil)
            }
        }
        #expect(points == [downPoint, dragPoint, upPoint])
    }

    @Test func clickPhasesDoubleClick() async throws {
        var outcomes: [BindingTest.Phase] = []
        var clickStates: [Int64] = []
        var points: [CGPoint] = []
        let runner = ActionRunner(poster: EventPoster(deliver: {
            clickStates.append($0.getIntegerValueField(.mouseEventClickState))
            points.append($0.location)
        }), beep: {}, cursor: {
            Issue.record("Test sampled the cursor")
            return nil
        })
        let request = test()
        let tap = EventTap(uptime: { 20 }, testUsable: { true }, recordTestClaim: { _, route in route { true } }) { _, _ in Issue.record("Ordinary action ran") }
        let down = try event(.otherMouseDown, downPoint)
        let drag = try event(.otherMouseDragged, dragPoint)
        let up = try event(.otherMouseUp, upPoint)
        await confirmation { settled in
            tap.onTestClaim = { id, command, point in
                #expect(id == request.id)
                AgentController.dispatchTest(command, at: point, runner: runner) {
                    outcomes.append($0)
                    settled()
                }
            }
            #expect(tap.installTest(request, action: .doubleClick))
            #expect(tap.handle(type: .otherMouseDown, event: down) == nil)
            #expect(!tap.retireTest(request.id))
            #expect(tap.handle(type: .otherMouseDragged, event: drag) == nil)
            #expect(tap.handle(type: .otherMouseUp, event: up) == nil)
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        #expect(outcomes == [.sent])
        #expect(clickStates == [1, 1, 2, 2])
        #expect(points == Array(repeating: downPoint, count: 4))
    }

    enum ClaimRace: CaseIterable {
        case cancelFirst, claimFirst, recovery, locked, unreadable, replacedConfig, invalidMailbox
    }

    @Test(arguments: ClaimRace.allCases) func mailboxClaimOrdering(race: ClaimRace) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repository = ConfigRepository(directory: directory, profileAgentPIDs: { [42] }, uptime: { 20 })
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = KineticConfig()
        ConfigEdit.setButtonAction(mouse: "*", button: 3, .rightClick).apply(to: &config)
        let configURL = directory.appendingPathComponent("config.json")
        let bytes = try ConfigRepository.exportData(config)
        try bytes.write(to: configURL)
        let request = test()
        var status = AgentStatus(eventTapActive: true, accessibilityGranted: true)
        status.writer = request.writer
        status.writerPID = 42
        try repository.saveStatus(status)
        var pending = request
        pending.phase = .requested
        try #require(try repository.beginTest(pending, expected: config))
        try #require(try repository.advanceTest(pending, to: .ready))
        let ready = try #require(try repository.readTest(pending.id))
        try #require(try repository.advanceTest(ready, to: .confirmed))
        let confirmed = try #require(try repository.readTest(pending.id))
        let tap = EventTap(uptime: { 20 }, testUsable: { true }, recordTestClaim: { test, route in
            repository.recordClaim(test, route: route)
        }) { _, _ in Issue.record("Ordinary action ran") }
        if race == .locked {
            var live = config
            ConfigEdit.setButtonAction(mouse: "*", button: 3, .middleClick).apply(to: &live)
            tap.update(rules: InputRules(config: live, devices: []))
        }
        try #require(try repository.takeTest(confirmed, install: tap.installTest) == .rightClick)

        let lockURL = directory.appendingPathComponent(".config.lock")
        if race == .recovery {
            var active: UUID? = pending.id
            try FileManager.default.removeItem(at: lockURL)
            try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
            #expect(throws: CocoaError.self) { try repository.readTest(pending.id) }
            #expect(throws: CocoaError.self) { try repository.requestCancellation(pending.id, writer: pending.writer) }
            try #require(tap.retireTest(pending.id))
            active = nil
            tap.finishTest(pending.id)
            try FileManager.default.removeItem(at: lockURL)

            let retry = try #require(try repository.requestCancellation(pending.id, writer: pending.writer))
            #expect(retry.phase == .cancelling(armedAt: 20))
            let cancelling = try #require(try repository.readTest(pending.id))
            var settlements: [BindingTest.Phase] = []
            for _ in 0..<2 {
                AgentController.reconcileArm(cancelling, activeTest: active, now: 20, tap: tap, usable: false) { old, phase in
                    if (try? repository.advanceTest(old, to: phase)) == true { settlements.append(phase) }
                }
            }
            #expect(!tap.hasPendingTest(pending.id))
            #expect(settlements == [.cancelled])
            #expect(try repository.readTest(pending.id)?.phase == .cancelled)
        }
        let lock = open(lockURL.path, O_RDWR)
        try #require(lock >= 0)
        defer { close(lock) }
        switch race {
        case .cancelFirst:
            try #require(try repository.requestCancellation(pending.id, writer: pending.writer) != nil)
        case .locked:
            try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        case .unreadable:
            try FileManager.default.removeItem(at: configURL)
        case .replacedConfig:
            let replacement = directory.appendingPathComponent("replacement.json")
            try bytes.write(to: replacement)
            try #require(rename(replacement.path, configURL.path) == 0)
        case .invalidMailbox:
            let mailbox = directory.appendingPathComponent(".binding-test.json")
            try Data("invalid".utf8).write(to: mailbox)
        case .claimFirst, .recovery:
            break
        }

        let down = tap.routeButton(3, phase: .down, timestamp: 20, eventNumber: 145)
        if race == .locked { try #require(flock(lock, LOCK_UN) == 0) }
        let stored = try repository.readTest(pending.id)
        if race == .claimFirst {
            #expect(stored?.phase == .running(startedAt: 20))
            #expect(try repository.requestCancellation(pending.id, writer: pending.writer) == nil)
            #expect(down.claimed == pending.id)
            #expect(down.route == .asRight)
            var stale = pending
            stale.phase = .cancelling(armedAt: 20)
            AgentController.reconcileArm(stale, activeTest: pending.id, now: 20, tap: tap, usable: true) { _, _ in
                Issue.record("Cancelled a claimed press")
            }
        } else {
            if race == .cancelFirst {
                #expect(stored?.phase == .cancelling(armedAt: 20))
            } else if race == .recovery {
                #expect(stored?.phase == .cancelled)
            } else if race == .invalidMailbox {
                #expect(stored == nil)
            } else {
                #expect(stored?.phase == .armed(armedAt: 20))
            }
            #expect(down.claimed == nil)
            #expect(down.route == (race == .locked ? .asMiddle : .pass))
        }
        let drag = tap.routeButton(3, phase: .dragged, timestamp: 20, eventNumber: 145)
        let up = tap.routeButton(3, phase: .up, timestamp: 20, eventNumber: 145)
        #expect(drag.route == down.route)
        #expect(up.route == down.route)
    }

    @Test func cancellationGuards() throws {
        let tap = EventTap(uptime: { 20 }, testUsable: { true }, recordTestClaim: { _, route in route { true } }) { _, _ in }
        var request = test()
        try #require(tap.installTest(request, action: .rightClick))
        var phases: [BindingTest.Phase] = []
        func reconcile(_ active: UUID?, at now: UInt64) {
            AgentController.reconcileArm(request, activeTest: active, now: now, tap: tap, usable: false) { _, phase in
                phases.append(phase)
            }
        }
        reconcile(nil, at: 20)
        request.phase = .cancelling(armedAt: 10)
        reconcile(UUID(), at: 20)
        #expect(phases.isEmpty)
        #expect(tap.hasPendingTest(request.id))
        reconcile(nil, at: request.deadline)
        #expect(phases == [.expired])
        #expect(!tap.hasPendingTest(request.id))
    }

    @Test func testCompletion() {
        var outcomes: [BindingTest.Phase] = []
        var opened: SystemOpener.Completion?
        let runner = ActionRunner(poster: EventPoster(deliver: { _ in Issue.record("Unexpected event") }),
                                  beep: {}, openBundle: { _, completion in opened = completion })
        let open = InputCommand.run(.openApp(bundleID: "test", name: "Test"))
        AgentController.dispatchTest(open, at: nil, runner: runner) { outcomes.append($0) }
        #expect(outcomes.isEmpty)
        opened?(true)
        #expect(outcomes == [.sent])
        AgentController.dispatchTest(.run(KineticAction.none), at: nil, runner: runner) { outcomes.append($0) }
        AgentController.dispatchTest(open, at: nil, runner: runner) { outcomes.append($0) }
        #expect(outcomes == [.sent, .ignored])
        opened?(false)
        #expect(outcomes == [.sent, .ignored, .failed(.openFailed)])
    }
}
