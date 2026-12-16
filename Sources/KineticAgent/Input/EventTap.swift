import ApplicationServices
import Foundation
import KineticDomain
import KineticInfrastructure
import os

/// Owns the CGEventTap on its own thread. InputRouter owns routing and the mailbox authorizes test claims.
final class EventTap: @unchecked Sendable {
    private struct Shared {
        var rules = InputRules()
        var learnUntil: TimeInterval = 0
        var isActive = false
        var isLocked = false
        var tap: CFMachPort?
        var router = InputRouter()
        var claimedTest: UUID?

        var context: InputContext {
            InputContext(rules: rules, isLearning: learnUntil > ProcessInfo.processInfo.systemUptime, isLocked: isLocked)
        }

        var tapIsEnabled: Bool {
            guard isActive, let tap else { return false }
            return CGEvent.tapIsEnabled(tap: tap)
        }
    }

    private static let learnLease: TimeInterval = 2.5
    private static let retryInterval: TimeInterval = 2
    private static let eventMask: CGEventMask = [
        CGEventType.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .keyDown, .keyUp, .flagsChanged,
    ].reduce(0) { $0 | (1 << $1.rawValue) } | (1 << 14) // NX_SYSDEFINED, where media keys arrive

    private let runAction: @MainActor @Sendable (KineticAction, CGPoint?) -> Void
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let uptime: @Sendable () -> UInt64
    private let testUsable: (@Sendable () -> Bool)?
    private let recordTestClaim: @Sendable (BindingTest, (() -> Bool) -> Void) -> Void

    typealias ButtonDecision = (route: ButtonRoute, command: InputCommand?, claimed: UUID?)

    var onStateChange: (@Sendable () -> Void)?

    @MainActor var onTestClaim: (@MainActor @Sendable (UUID, InputCommand?, CGPoint) -> Void)?

    init(
        uptime: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        testUsable: (@Sendable () -> Bool)? = nil,
        recordTestClaim: @escaping @Sendable (BindingTest, (() -> Bool) -> Void) -> Void,
        run: @escaping @MainActor @Sendable (KineticAction, CGPoint?) -> Void
    ) {
        self.uptime = uptime
        self.testUsable = testUsable
        self.recordTestClaim = recordTestClaim
        self.runAction = run
    }

    var isActive: Bool { shared.withLock { $0.tapIsEnabled } }

    func installTest(_ test: BindingTest, action: KineticAction) -> Bool {
        shared.withLock { state in
            guard testUsable?() ?? state.tapIsEnabled, state.rules.isEnabled,
                  state.claimedTest == nil, state.router.arm(test, action: action, now: uptime()) else { return false }
            state.learnUntil = 0
            return true
        }
    }

    func hasPendingTest(_ id: UUID) -> Bool {
        shared.withLock { $0.router.armedID == id }
    }

    func retireTest(_ id: UUID) -> Bool {
        shared.withLock { state in
            guard state.claimedTest != id else { return false }
            _ = state.router.cancel(id)
            return true
        }
    }

    func finishTest(_ id: UUID) {
        shared.withLock { if $0.claimedTest == id { $0.claimedTest = nil } }
    }

    var isLocked: Bool {
        shared.withLock { $0.isLocked }
    }

    func start() {
        let thread = Thread { [self] in
            run()
        }
        thread.name = "kinetic.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func update(rules: InputRules) {
        let lockCleared = shared.withLock { state in
            if rules != state.rules, let id = state.router.armedID { _ = state.router.cancel(id) }
            state.rules = rules
            let cleared = state.isLocked && rules.activeSubstitute == nil
            if cleared {
                state.isLocked = false
            }
            return cleared
        }
        if lockCleared {
            onStateChange?()
        }
    }

    func renewLearnMode() {
        let expiry = ProcessInfo.processInfo.systemUptime + Self.learnLease
        shared.withLock { state in
            if state.router.armedID == nil { state.learnUntil = expiry }
        }
    }

    func stopLearnMode() {
        shared.withLock { $0.learnUntil = 0 }
    }

    func reviveIfDisabled() {
        recoverTap(interrupted: false)
    }

    private func recoverTap(interrupted: Bool) {
        let changed = shared.withLock { state in
            let disabled = state.tap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? false
            guard interrupted || disabled else { return false }
            state.router.tapWasReenabled()
            if let tap = state.tap, disabled { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        if changed { onStateChange?() }
    }

    private func run() {
        let tap = createTapWhenPermitted()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        shared.withLock { state in
            state.tap = tap
            state.isActive = true
        }
        onStateChange?()
        CFRunLoopRun()
    }

    private func createTapWhenPermitted() -> CFMachPort {
        var failuresWithPermission = 0
        while true {
            if let tap = makeTap() {
                return tap
            }
            if AXIsProcessTrusted() && CGPreflightListenEventAccess() {
                failuresWithPermission += 1
                // macOS can refuse a process granted access after launch; launchd starts a fresh one.
                if failuresWithPermission >= 2 {
                    exit(EXIT_FAILURE)
                }
            }
            Thread.sleep(forTimeInterval: Self.retryInterval)
        }
    }

    private func makeTap() -> CFMachPort? {
        CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventMask,
            callback: { _, type, event, context in
                Unmanaged<EventTap>.fromOpaque(context!).takeUnretainedValue().handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverTap(interrupted: true)
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == EventPoster.tag {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .otherMouseDown:
            return handleButton(event, phase: .down)
        case .otherMouseDragged:
            return handleButton(event, phase: .dragged)
        case .otherMouseUp:
            return handleButton(event, phase: .up)
        case .keyDown:
            return handleKey(event, isDown: true)
        case .keyUp:
            return handleKey(event, isDown: false)
        case .flagsChanged:
            handleFlags(event)
        case .scrollWheel:
            let rules = shared.withLock { $0.rules }
            if rules.isEnabled { rewriteScroll(event, rules: rules) }
        case SystemEvent.type:
            return handleSystemEvent(event)
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    func routeButton(_ button: Int, phase: ButtonPhase, timestamp: UInt64, eventNumber: Int64) -> ButtonDecision {
        @Sendable func route(_ state: inout Shared, authorize: (BindingTest) -> Bool = { _ in false }) -> ButtonDecision {
            let result = state.router.routeButton(button, phase: phase, context: state.context, eventTime: timestamp,
                                                  now: uptime(), eventNumber: eventNumber, authorizeClaim: authorize)
            if let id = result.claimed { state.claimedTest = id }
            return result
        }

        let (decision, candidate) = shared.withLock { state -> (ButtonDecision?, BindingTest?) in
            if phase == .down, let candidate = state.router.claimCandidate(
                button, context: state.context, eventTime: timestamp, now: uptime()
            ) {
                return (nil, candidate)
            }
            return (route(&state), nil)
        }
        if let decision { return decision }

        var claimedDecision: ButtonDecision?
        if let candidate {
            recordTestClaim(candidate) { persist in
                claimedDecision = shared.withLock { state in
                    let usable = testUsable?() ?? state.tapIsEnabled
                    return route(&state) { $0 == candidate && usable && persist() }
                }
            }
        }
        return claimedDecision ?? shared.withLock { route(&$0) }
    }

    private func handleButton(_ event: CGEvent, phase: ButtonPhase) -> Unmanaged<CGEvent>? {
        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        let eventNumber = event.getIntegerValueField(.mouseEventNumber)
        let (route, command, claimed) = routeButton(button, phase: phase, timestamp: event.timestamp, eventNumber: eventNumber)

        switch route {
        case .pass, .swallow:
            break
        case .asMiddle:
            event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        case .asRight:
            event.type = switch phase {
            case .down: .rightMouseDown
            case .dragged: .rightMouseDragged
            case .up: .rightMouseUp
            }
            event.setIntegerValueField(.mouseEventButtonNumber, value: 1)
        }
        let point = event.location
        if let claimed {
            DispatchQueue.main.async { [self] in onTestClaim?(claimed, command, point) }
        } else {
            perform(command, location: point)
        }
        return route == .swallow ? nil : Unmanaged.passUnretained(event)
    }

    private func handleKey(_ event: CGEvent, isDown: Bool) -> Unmanaged<CGEvent>? {
        let (route, command) = shared.withLock { state in
            state.router.routeKey(
                code: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
                isDown: isDown,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                flags: event.flags.rawValue,
                context: state.context
            )
        }
        perform(command, location: nil)

        switch route {
        case .pass:
            break
        case .swallow:
            return nil
        case let .passWithFlags(flags):
            event.flags = CGEventFlags(rawValue: flags)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleSystemEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard
            let subtypeField = SystemEvent.subtypeField,
            let data1Field = SystemEvent.data1Field,
            event.getIntegerValueField(subtypeField) == SystemEvent.mediaKeySubtype
        else {
            return Unmanaged.passUnretained(event)
        }
        let data1 = event.getIntegerValueField(data1Field)
        let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
        let route = shared.withLock { state in
            state.router.routeMediaKey(
                type: Int((data1 >> 16) & 0xFFFF),
                isDown: (data1 >> 8) & 0xFF == 0x0A,
                flags: flags,
                context: state.context
            )
        }
        guard case let .asFunctionKey(code, isDown, flags) = route else { return Unmanaged.passUnretained(event) }
        // Bit 0 marks a held key's repeats; real F-key events carry the fn flag.
        EventPoster.key(code, isDown: isDown, isRepeat: data1 & 1 != 0, flags: flags | KeyCombo.fn)
        return nil
    }

    private func handleFlags(_ event: CGEvent) {
        let didFlip = shared.withLock { state in
            let flipped = state.router.routeFlags(
                keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
                flags: event.flags.rawValue,
                now: ProcessInfo.processInfo.systemUptime,
                context: state.context
            )
            if flipped { state.isLocked.toggle() }
            return flipped
        }
        if didFlip { onStateChange?() }
    }

    private func rewriteScroll(_ event: CGEvent, rules: InputRules) {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let hasPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        guard !isContinuous, !hasPhase else { return }

        rewriteAxis(
            event,
            delta: .scrollWheelEventDeltaAxis1,
            points: .scrollWheelEventPointDeltaAxis1,
            fixed: .scrollWheelEventFixedPtDeltaAxis1,
            multiplier: rules.scrollMultiplier,
            invert: rules.reverseVertical
        )
        rewriteAxis(
            event,
            delta: .scrollWheelEventDeltaAxis2,
            points: .scrollWheelEventPointDeltaAxis2,
            fixed: .scrollWheelEventFixedPtDeltaAxis2,
            multiplier: rules.scrollMultiplier,
            invert: rules.reverseHorizontal
        )
    }

    private func rewriteAxis(
        _ event: CGEvent,
        delta: CGEventField,
        points: CGEventField,
        fixed: CGEventField,
        multiplier: Double?,
        invert: Bool
    ) {
        let scale = (multiplier ?? 1) * (invert ? -1 : 1)

        // Writing the line delta makes macOS recalculate the other two, so all three are read first.
        let originalLines = Double(event.getIntegerValueField(delta))
        let originalPoints = event.getDoubleValueField(points)
        let originalFixed = event.getDoubleValueField(fixed)

        event.setIntegerValueField(delta, value: Int64((originalLines * scale).rounded(.awayFromZero)))
        event.setDoubleValueField(points, value: originalPoints * scale)
        event.setDoubleValueField(fixed, value: originalFixed * scale)
    }

    private func perform(_ command: InputCommand?, location: CGPoint?) {
        guard let command else { return }
        let run = runAction
        DispatchQueue.main.async {
            switch command {
            case let .run(action):
                run(action, location)
            case let .reportButton(button):
                AgentChannel.post(.buttonPressed, payload: String(button))
            }
        }
    }
}
