import CoreGraphics
import KineticDomain

/// `NX_SYSDEFINED` events aren't covered by CGEvent's public fields. These match what
/// AppKit's NSEvent writes for the media keys, byte for byte.
enum SystemEvent {
    static let type = CGEventType(rawValue: 14)
    static let subtypeField = CGEventField(rawValue: 83)
    static let data1Field = CGEventField(rawValue: 149)
    static let data2Field = CGEventField(rawValue: 150)
    static let mediaKeySubtype: Int64 = 8
}

/// Everything Kinetic synthesizes carries `tag`, so the event tap lets it pass instead of remapping it again.
struct EventPoster {
    static let tag: Int64 = 0x4B4E_5443

    let makeEvent: (() -> CGEvent?) -> CGEvent?
    private let deliver: (CGEvent) -> Void

    init(
        makeEvent: @escaping (() -> CGEvent?) -> CGEvent? = { $0() },
        deliver: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    ) {
        self.makeEvent = makeEvent
        self.deliver = deliver
    }

    private static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
    }

    func post(_ events: [CGEvent]) {
        for event in events {
            Self.mark(event)
            deliver(event)
        }
    }

    func press(_ combo: KeyCombo) -> [CGEvent]? {
        guard let pair = keyPair(combo.keyCode) else { return nil }
        for event in pair {
            event.flags = CGEventFlags(rawValue: combo.modifiers)
        }
        return pair
    }

    static func key(_ keyCode: CGKeyCode, isDown: Bool, isRepeat: Bool, flags: UInt64) {
        guard let event = CGEvent(keyboardEventSource: makeSource(), virtualKey: keyCode, keyDown: isDown) else { return }
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        mark(event)
        event.post(tap: .cghidEventTap)
    }

    func doubleTap(keyCode: CGKeyCode, mask: UInt64) -> [CGEvent]? {
        guard let first = keyPair(keyCode), let second = keyPair(keyCode) else { return nil }
        for pair in [first, second] {
            pair[0].type = .flagsChanged
            pair[0].flags = CGEventFlags(rawValue: mask)
            pair[1].type = .flagsChanged
            pair[1].flags = []
        }
        return first + second
    }

    func doubleClick(at point: CGPoint) -> [CGEvent]? {
        let source = Self.makeSource()
        var events: [CGEvent] = []
        for click in 1...2 {
            for type: CGEventType in [.leftMouseDown, .leftMouseUp] {
                guard let event = makeEvent({
                    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                }) else { return nil }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                events.append(event)
            }
        }
        return events
    }

    private func keyPair(_ keyCode: CGKeyCode) -> [CGEvent]? {
        let source = Self.makeSource()
        guard
            let down = makeEvent({ CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) }),
            let up = makeEvent({ CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) })
        else { return nil }
        return [down, up]
    }

    private static func makeSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = tag
        return source
    }
}
