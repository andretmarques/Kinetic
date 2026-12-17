import ApplicationServices
import KineticDomain
import Testing
@testable import KineticAgent

@MainActor
struct ActionRunnerTests {
    @Test func desktopRetry() {
        let fixture = RunnerFixture()
        let runner = fixture.runner()
        var results: [ActionOutcome] = []
        fixture.entries["119"] = ["enabled": false]
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(fixture.beeps == 1 && fixture.events.isEmpty)

        fixture.bind("119", key: 19, flags: 262144)
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(fixture.codes == [19, 19] && fixture.flags == [262144, 262144] && fixture.beeps == 1)
        #expect(fixture.events.map(\.type) == [.keyDown, .keyUp])
        #expect(results == [.failed(.desktopDisabled(2)), .sent])

        fixture.events.removeAll()
        fixture.bind("119", key: 40, flags: Int(KeyCombo.option))
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(fixture.codes == [40, 40] && fixture.flags == [KeyCombo.option, KeyCombo.option])
        fixture.entries["119"] = ["enabled": 0]
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(results.suffix(2) == [.sent, .failed(.desktopDisabled(2))])
        #expect(fixture.events.count == 2 && fixture.beeps == 2)

        fixture.entries = [:]
        runner.run(.desktop(2), at: nil) { results.append($0) }
        fixture.entries["119"] = ["enabled": 2]
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(results.suffix(2) == [.failed(.desktopUnavailable(2)), .failed(.desktopUnavailable(2))])

        fixture.events.removeAll()
        fixture.entries["119"] = ["enabled": true, "value": ["type": false, "parameters": [65535, 19, 262144]]]
        runner.run(.desktop(2), at: nil) { results.append($0) }
        #expect(results.last == .failed(.desktopUnavailable(2)))
        #expect(fixture.events.isEmpty)

        fixture.events.removeAll()
        fixture.bind("118", key: 18)
        fixture.bind("133", key: 23)
        runner.run(.desktop(1), at: nil) { results.append($0) }
        runner.run(.desktop(16), at: nil) { results.append($0) }
        #expect(fixture.codes == [18, 18, 23, 23])
        let reads = fixture.reads
        runner.run(.desktop(0), at: nil) { results.append($0) }
        runner.run(.desktop(17), at: nil) { results.append($0) }
        #expect(results.suffix(2) == [.failed(.invalidDesktop), .failed(.invalidDesktop)])
        #expect(fixture.reads == reads)
    }
    @Test func dispatchOutcomes() async throws {
        let fixture = RunnerFixture()
        let runner = fixture.runner()
        let point = CGPoint(x: 125, y: 240)
        let cases: [(KineticAction, [CGEventType])] = [
            (.back, [.keyDown, .keyUp]),
            (.keyCombo(KeyCombo(keyCode: 40, modifiers: 65536)), [.keyDown, .keyUp]),
            (.playPause, [try #require(SystemEvent.type), try #require(SystemEvent.type)]),
            (.doubleClick, [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp]),
        ]
        for (action, types) in cases {
            fixture.events.removeAll()
            var results: [ActionOutcome] = []
            runner.run(action, at: point) { results.append($0) }
            #expect(results == [.sent])
            #expect(fixture.events.map(\.type) == types)
            #expect(fixture.events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == EventPoster.tag })
            switch action {
            case .back:
                #expect(fixture.codes == [33, 33] && fixture.flags == [1048576, 1048576])
            case .keyCombo:
                #expect(fixture.codes == [40, 40] && fixture.flags == [65536, 65536])
            case .playPause:
                let data1 = try #require(SystemEvent.data1Field)
                #expect(fixture.events.map { $0.getIntegerValueField(data1) } == [0x100A00, 0x100B00])
            case .doubleClick:
                #expect(fixture.events.map(\.location) == [point, point, point, point])
                #expect(fixture.events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
            default:
                Issue.record("Unexpected fixture action")
            }
        }

        fixture.entries["164"] = ["enabled": true, "value": ["type": "modifier", "parameters": [262144]]]
        fixture.events.removeAll()
        let result = await withCheckedContinuation { continuation in
            runner.run(.dictation, at: nil) { continuation.resume(returning: $0) }
            #expect(fixture.events.count == 2)
        }
        #expect(result == .sent)
        #expect(fixture.events.map(\.type) == [.flagsChanged, .flagsChanged, .flagsChanged, .flagsChanged])
        #expect(fixture.codes == [59, 59, 59, 59] && fixture.flags == [262144, 0, 262144, 0])
        #expect(fixture.events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == EventPoster.tag })

        for (action, count) in cases.map({ ($0.0, $0.1.count) }) + [(.dictation, 4)] {
            fixture.events.removeAll()
            fixture.constructions = 0
            fixture.rejectEvent = count
            var results: [ActionOutcome] = []
            runner.run(action, at: point) { results.append($0) }
            #expect(fixture.events.isEmpty && results == [.failed(.inputUnavailable)])
            fixture.rejectEvent = nil
            let retry = await withCheckedContinuation { continuation in
                runner.run(action, at: point) { continuation.resume(returning: $0) }
            }
            #expect(retry == .sent && fixture.events.count == count)
        }

        fixture.events.removeAll()
        var results: [ActionOutcome] = []
        let beeps = fixture.beeps
        for action: KineticAction in [.none, .passThrough] {
            runner.run(action, at: point) { results.append($0) }
        }
        #expect(results == [.ignored, .ignored] && fixture.beeps == beeps)
        for action: KineticAction in [.middleClick, .rightClick] {
            runner.run(action, at: point) { results.append($0) }
        }
        #expect(fixture.beeps == beeps + 2 && fixture.events.isEmpty)
        #expect(results.suffix(2) == [.failed(.unsupportedClick), .failed(.unsupportedClick)])

        fixture.cursor = point
        runner.run(.doubleClick, at: nil) { results.append($0) }
        #expect(fixture.events.map(\.location) == [point, point, point, point])
        fixture.events.removeAll()
        fixture.cursor = nil
        runner.run(.doubleClick, at: nil) { results.append($0) }
        #expect(fixture.events.isEmpty && results.last == .failed(.inputUnavailable))
    }

    @Test func dictationFailureRouting() {
        let fixture = RunnerFixture()
        let runner = fixture.runner()
        let cases: [([String: Any], ActionFailure)] = [
            (["164": ["enabled": false]], .shortcutDisabled("Dictation")),
            ([:], .shortcutUnavailable("Dictation")),
            (["164": ["enabled": 2]], .shortcutUnavailable("Dictation")),
        ]
        for (entries, failure) in cases {
            fixture.entries = entries
            fixture.beeps = 0
            var results: [ActionOutcome] = []
            runner.run(.dictation, at: nil) { results.append($0) }
            #expect(results == [.failed(failure)])
            #expect(fixture.events.isEmpty && fixture.constructions == 0 && fixture.beeps == 1)
        }
    }

    @Test func hotkeyFallbacks() {
        let fixture = RunnerFixture()
        let runner = fixture.runner()
        let defaults: [(KineticAction, String, Int64, UInt64)] = [
            (.desktopPrevious, "79", 123, 8650752), (.desktopNext, "81", 124, 8650752),
            (.missionControl, "32", 126, 8650752), (.appExpose, "33", 125, 8650752),
            (.showDesktop, "36", 103, 0), (.spotlight, "64", 49, 1048576),
        ]
        var results: [ActionOutcome] = []
        for (action, id, key, flags) in defaults {
            for entries: [String: Any] in [[:], [id: ["enabled": 2]]] {
                fixture.entries = entries
                fixture.events.removeAll()
                runner.run(action, at: nil) { results.append($0) }
                #expect(results.last == .sent && fixture.codes == [key, key] && fixture.flags == [flags, flags])
            }
            fixture.entries[id] = ["enabled": false]
            fixture.events.removeAll()
            runner.run(action, at: nil) { results.append($0) }
            #expect(results.last == .failed(.shortcutDisabled(action.title)) && fixture.events.isEmpty)
        }
        fixture.entries = [:]
        runner.run(.dictation, at: nil) { results.append($0) }
        #expect(results.last == .failed(.shortcutUnavailable(KineticAction.dictation.title)))

        let apps = "/System/Applications/Apps.app"
        let launchpad = "/System/Applications/Launchpad.app"
        fixture.paths = [apps, launchpad]
        for (action, id) in [(KineticAction.notificationCenter, "163"), (.launchpad, "160")] {
            for entries: [String: Any] in [[:], [id: ["enabled": false]]] {
                fixture.entries = entries
                fixture.fallbackCalls = 0
                fixture.beeps = 0
                fixture.fallbackSucceeds = true
                runner.run(action, at: nil) { results.append($0) }
                #expect(results.last == .sent && fixture.fallbackCalls == 1 && fixture.beeps == 0)
                fixture.fallbackCalls = 0
                fixture.fallbackSucceeds = false
                runner.run(action, at: nil) { results.append($0) }
                let failure: ActionFailure = action == .launchpad ? .openFailed :
                    (entries.isEmpty ? .shortcutUnavailable(action.title) : .shortcutDisabled(action.title))
                #expect(results.last == .failed(failure) && fixture.fallbackCalls == 1 && fixture.beeps == 1)
            }
        }
        #expect(fixture.openedPaths == [apps, apps, apps, apps])
        fixture.paths = [launchpad]
        fixture.fallbackSucceeds = true
        runner.run(.launchpad, at: nil) { results.append($0) }
        #expect(results.last == .sent && fixture.openedPaths.last == launchpad)
        fixture.paths = []
        runner.run(.launchpad, at: nil) { results.append($0) }
        #expect(results.last == .failed(.shortcutDisabled(KineticAction.launchpad.title)))

        for (action, id) in [(KineticAction.desktopPrevious, "79"), (.notificationCenter, "163"), (.launchpad, "160")] {
            fixture.fallbackCalls = 0
            fixture.events.removeAll()
            fixture.bind(id, key: 19, flags: 2359296)
            runner.run(action, at: nil) { results.append($0) }
            #expect(results.last == .sent && fixture.codes == [19, 19] && fixture.flags == [262144, 262144])
            fixture.events.removeAll()
            fixture.constructions = 0
            fixture.rejectEvent = 2
            runner.run(action, at: nil) { results.append($0) }
            #expect(results.last == .failed(.inputUnavailable) && fixture.events.isEmpty && fixture.fallbackCalls == 0)
            fixture.rejectEvent = nil
        }
    }

    @Test(arguments: [false, true]) func orderedResults(startBetweenFailureAndRetry: Bool) {
        let fixture = RunnerFixture()
        let runner = fixture.runner()
        let app = KineticAction.openApp(bundleID: "test.fixture", name: "Fixture")
        var reports: [ActionFailure?] = []
        var aResults: [ActionOutcome] = []
        let report: @MainActor (ActionFailure?) -> Void = { reports.append($0) }
        func startA() { runner.runBinding(app, at: nil, report: report) { aResults.append($0) } }

        if !startBetweenFailureAndRetry { startA() }
        fixture.entries["119"] = ["enabled": false]
        runner.runBinding(.desktop(2), at: nil, report: report)
        runner.runBinding(.back, at: nil, report: report)
        if startBetweenFailureAndRetry { startA() }
        fixture.bind("119", key: 19)
        runner.runBinding(.desktop(2), at: nil, report: report)
        fixture.pendingOpens.removeFirst()(false)
        #expect(reports == [.desktopDisabled(2), nil])
        #expect(aResults == [.failed(.openFailed)])

        var oldResults: [ActionOutcome] = []
        var newResults: [ActionOutcome] = []
        runner.runBinding(app, at: nil, report: report) { oldResults.append($0) }
        runner.runBinding(app, at: nil, report: report) { newResults.append($0) }
        fixture.pendingOpens.removeLast()(true)
        fixture.pendingOpens.removeLast()(false)
        #expect(reports == [.desktopDisabled(2), nil])
        #expect(oldResults == [.failed(.openFailed)] && newResults == [.sent])
    }

}

@MainActor
private final class RunnerFixture {
    var entries: [String: Any] = [:]
    var events: [CGEvent] = []
    var reads = 0
    var beeps = 0
    var constructions = 0
    var rejectEvent: Int?
    var cursor: CGPoint?
    var fallbackCalls = 0
    var fallbackSucceeds = false
    var paths: Set<String> = []
    var openedPaths: [String] = []
    var pendingOpens: [SystemOpener.Completion] = []
    var codes: [Int64] { events.map { $0.getIntegerValueField(.keyboardEventKeycode) } }
    var flags: [UInt64] { events.map { $0.flags.rawValue } }

    func bind(_ id: String, key: Int, flags: Int = 0) {
        entries[id] = ["enabled": true, "value": ["type": "standard", "parameters": [65535, key, flags]]]
    }

    func runner() -> ActionRunner {
        ActionRunner(
            hotkeys: SymbolicHotkeys(readEntries: {
                self.reads += 1
                return self.entries
            }),
            poster: EventPoster(makeEvent: { make in
                self.constructions += 1
                return self.constructions == self.rejectEvent ? nil : make()
            }, deliver: { self.events.append($0) }),
            beep: { self.beeps += 1 },
            cursor: { self.cursor },
            pressClock: {
                self.fallbackCalls += 1
                return self.fallbackSucceeds
            },
            fileExists: { self.paths.contains($0) },
            openBundle: { _, completion in self.pendingOpens.append(completion) },
            openPath: { path, completion in
                self.fallbackCalls += 1
                self.openedPaths.append(path)
                completion(self.fallbackSucceeds)
            }
        )
    }
}
