import CoreGraphics
import Foundation
import KineticDomain
import Testing
@testable import KineticAgent

@Suite @MainActor struct BindingTestTests {
    private let downPoint = CGPoint(x: 12, y: 34)
    private let dragPoint = CGPoint(x: 56, y: 78)
    private let upPoint = CGPoint(x: 90, y: 21)

    private func test() -> BindingTest {
        BindingTest(id: UUID(), writer: UUID(), mouse: "*", button: 3, issued: 1, phase: .armed(armedAt: 10))
    }

    private func event(_ type: CGEventType, _ point: CGPoint, tick: UInt64 = 20) throws -> CGEvent {
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center))
        event.timestamp = tick
        event.flags = .maskShift
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        event.setIntegerValueField(.mouseEventClickState, value: 2)
        event.setIntegerValueField(.mouseEventNumber, value: 145)
        return event
    }

    @Test(arguments: [KineticAction.rightClick, .middleClick]) func clickPhases(action: KineticAction) throws {
        let tap = EventTap(uptime: { 20 }, testUsable: { true }) { _, _ in Issue.record("Ordinary action ran") }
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
        let tap = EventTap(uptime: { 20 }, testUsable: { true }) { _, _ in Issue.record("Ordinary action ran") }
        let down = try event(.otherMouseDown, downPoint)
        let drag = try event(.otherMouseDragged, dragPoint)
        let up = try event(.otherMouseUp, upPoint)
        await confirmation { settled in
            tap.onTestClaim = { id, _, command, point in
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
