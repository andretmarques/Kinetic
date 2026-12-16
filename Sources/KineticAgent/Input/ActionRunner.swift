import ApplicationServices
import Foundation
import KineticDomain
import KineticInfrastructure

/// Dispatches routed actions and reports each invocation's result on the main actor.
@MainActor
final class ActionRunner {
    typealias Completion = @MainActor @Sendable (ActionOutcome) -> Void
    typealias Open = @MainActor (String, @escaping SystemOpener.Completion) -> Void

    private enum MediaKey: Int32 {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
        case play = 16, next = 17, previous = 18
    }

    private static let arrowModifiers = KeyCombo.control | KeyCombo.fn
    private static let launcherPaths = ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"]

    private let hotkeys: SymbolicHotkeys
    private let poster: EventPoster
    private let shortcuts: ShortcutRunner
    private let beep: () -> Void
    private let cursor: () -> CGPoint?
    private let pressClock: @MainActor () -> Bool
    private let fileExists: (String) -> Bool
    private let openBundle: Open
    private let openPath: Open

    private var nextTicket: UInt64 = 0
    private var latest: [KineticAction: UInt64] = [:]
    private var lastPublication: UInt64 = 0
    private var failedAction: KineticAction?

    init(
        hotkeys: SymbolicHotkeys = SymbolicHotkeys(),
        poster: EventPoster = EventPoster(),
        shortcuts: ShortcutRunner = ShortcutRunner(),
        beep: @escaping () -> Void = { SystemBeep.play() },
        cursor: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
        pressClock: @escaping @MainActor () -> Bool = { ActionRunner.pressMenuBarClock() },
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        openBundle: @escaping Open = { SystemOpener.open(bundleIdentifier: $0, completion: $1) },
        openPath: @escaping Open = { SystemOpener.open(path: $0, completion: $1) }
    ) {
        self.hotkeys = hotkeys
        self.poster = poster
        self.shortcuts = shortcuts
        self.beep = beep
        self.cursor = cursor
        self.pressClock = pressClock
        self.fileExists = fileExists
        self.openBundle = openBundle
        self.openPath = openPath
    }

    func runBinding(
        _ action: KineticAction,
        at location: CGPoint?,
        report: @escaping @MainActor (ActionFailure?) -> Void,
        completion: @escaping Completion = { _ in }
    ) {
        nextTicket += 1
        let ticket = nextTicket
        latest[action] = ticket
        run(action, at: location) { [self] outcome in
            defer { completion(outcome) }
            guard latest[action] == ticket else { return }
            latest.removeValue(forKey: action)
            guard ticket > lastPublication else { return }
            switch outcome {
            case let .failed(failure):
                failedAction = action
                lastPublication = ticket
                report(failure)
            case .sent where failedAction == action:
                failedAction = nil
                lastPublication = ticket
                report(nil)
            case .sent, .ignored:
                break
            }
        }
    }

    func run(_ action: KineticAction, at location: CGPoint?, completion: @escaping Completion) {
        let finish: Completion = { [self] outcome in
            if case .failed = outcome { beep() }
            completion(outcome)
        }
        let opened: SystemOpener.Completion = { finish($0 ? .sent : .failed(.openFailed)) }

        func send(_ events: [CGEvent]?) {
            guard let events else {
                finish(.failed(.inputUnavailable))
                return
            }
            poster.post(events)
            finish(.sent)
        }

        func press(_ combo: KeyCombo) {
            send(poster.press(combo))
        }

        func symbolic(_ hotkey: SymbolicHotkeys.Hotkey, fallback: KeyCombo? = nil) {
            let binding = hotkeys.binding(for: hotkey)
            switch binding {
            case let .combo(combo):
                press(combo)
                return
            case let .doubleTap(keyCode, mask):
                guard let events = poster.doubleTap(keyCode: keyCode, mask: mask) else {
                    finish(.failed(.inputUnavailable))
                    return
                }
                poster.post(Array(events.prefix(2)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
                    poster.post(Array(events.suffix(2)))
                    finish(.sent)
                }
                return
            case nil:
                if let fallback {
                    press(fallback)
                    return
                }
            case .disabled:
                break
            }

            // Clock and launcher fallbacks are independent of the shortcut's enabled flag.
            if action == .notificationCenter, pressClock() {
                finish(.sent)
            } else if action == .launchpad, let path = Self.launcherPaths.first(where: fileExists) {
                openPath(path, opened)
            } else if case let .desktop(number) = action {
                finish(.failed(binding == .disabled ? .desktopDisabled(number) : .desktopUnavailable(number)))
            } else {
                finish(.failed(binding == .disabled ? .shortcutDisabled(action.title) : .shortcutUnavailable(action.title)))
            }
        }

        switch action {
        case .desktopPrevious:
            symbolic(.moveLeftASpace, fallback: arrow(KeyCodes.leftArrow))
        case .desktopNext:
            symbolic(.moveRightASpace, fallback: arrow(KeyCodes.rightArrow))
        case let .desktop(number):
            // System Settings only has "Switch to Desktop" 1 to 16; other numbers would hit other shortcuts' ids.
            guard (1...16).contains(number) else {
                finish(.failed(.invalidDesktop))
                return
            }
            symbolic(.switchToDesktop(number))
        case .missionControl:
            symbolic(.missionControl, fallback: arrow(KeyCodes.upArrow))
        case .appExpose:
            symbolic(.applicationWindows, fallback: arrow(KeyCodes.downArrow))
        case .showDesktop:
            symbolic(.showDesktop, fallback: KeyCombo(keyCode: KeyCodes.f11, modifiers: 0))
        case .notificationCenter:
            symbolic(.notificationCenter)
        case .spotlight:
            symbolic(.spotlight, fallback: KeyCombo(keyCode: KeyCodes.space, modifiers: KeyCombo.command))
        case .launchpad:
            symbolic(.launchpad)
        case .dictation:
            symbolic(.dictation)
        case .lockScreen:
            press(KeyCombo(keyCode: KeyCodes.q, modifiers: KeyCombo.control | KeyCombo.command))
        case .screenshotArea:
            press(KeyCombo(keyCode: KeyCodes.digit4, modifiers: KeyCombo.shift | KeyCombo.command))
        case .screenshotOptions:
            press(KeyCombo(keyCode: KeyCodes.digit5, modifiers: KeyCombo.shift | KeyCombo.command))
        case .back:
            press(KeyCombo(keyCode: KeyCodes.leftBracket, modifiers: KeyCombo.command))
        case .forward:
            press(KeyCombo(keyCode: KeyCodes.rightBracket, modifiers: KeyCombo.command))
        case .nextTab:
            press(KeyCombo(keyCode: KeyCodes.tab, modifiers: KeyCombo.control))
        case .previousTab:
            press(KeyCombo(keyCode: KeyCodes.tab, modifiers: KeyCombo.control | KeyCombo.shift))
        case .closeWindow:
            press(KeyCombo(keyCode: KeyCodes.w, modifiers: KeyCombo.command))
        case .quitApp:
            press(KeyCombo(keyCode: KeyCodes.q, modifiers: KeyCombo.command))
        case .doubleClick:
            send((location ?? cursor()).flatMap { poster.doubleClick(at: $0) })
        case .playPause:
            send(mediaPair(.play))
        case .nextTrack:
            send(mediaPair(.next))
        case .previousTrack:
            send(mediaPair(.previous))
        case .volumeUp:
            send(mediaPair(.soundUp))
        case .volumeDown:
            send(mediaPair(.soundDown))
        case .mute:
            send(mediaPair(.mute))
        case .brightnessUp:
            send(mediaPair(.brightnessUp))
        case .brightnessDown:
            send(mediaPair(.brightnessDown))
        case let .keyCombo(combo):
            press(combo)
        case let .openApp(bundleID, _):
            openBundle(bundleID, opened)
        case let .runShortcut(name):
            shortcuts.run(name, completion: finish)
        case .middleClick, .rightClick:
            // Mouse buttons are remapped by the event tap; only a key can get here, and it can't hold a click.
            finish(.failed(.unsupportedClick))
        case .none, .passThrough:
            finish(.ignored)
        }
    }

    private func arrow(_ keyCode: UInt16) -> KeyCombo {
        KeyCombo(keyCode: keyCode, modifiers: Self.arrowModifiers)
    }

    private func mediaPair(_ key: MediaKey) -> [CGEvent]? {
        guard let down = mediaEvent(key, isDown: true), let up = mediaEvent(key, isDown: false) else { return nil }
        return [down, up]
    }

    private func mediaEvent(_ key: MediaKey, isDown: Bool) -> CGEvent? {
        let state: Int32 = isDown ? 0x0A00 : 0x0B00
        guard
            let event = poster.makeEvent({ CGEvent(source: nil) }),
            let type = SystemEvent.type,
            let subtypeField = SystemEvent.subtypeField,
            let data1Field = SystemEvent.data1Field,
            let data2Field = SystemEvent.data2Field
        else {
            return nil
        }
        event.type = type
        event.flags = CGEventFlags(rawValue: UInt64(state))
        event.setIntegerValueField(subtypeField, value: SystemEvent.mediaKeySubtype)
        event.setIntegerValueField(data1Field, value: Int64((key.rawValue << 16) | state))
        event.setIntegerValueField(data2Field, value: -1)
        return event
    }

    /// macOS has no default Notification Center shortcut. Clicking the menu bar clock is what opens it.
    private static func pressMenuBarClock() -> Bool {
        guard let controlCenter = RunningProcesses.identifiers(named: "ControlCenter").first else { return false }

        let application = AXUIElementCreateApplication(controlCenter)
        guard
            let menuBar = attribute(of: application, "AXExtrasMenuBar"),
            CFGetTypeID(menuBar) == AXUIElementGetTypeID(),
            let items = attribute(of: menuBar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
            let clock = items.first(where: { (attribute(of: $0, "AXIdentifier") as? String)?.contains("clock") == true })
        else {
            return false
        }
        return AXUIElementPerformAction(clock, kAXPressAction as CFString) == .success
    }

    private static func attribute(of element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return result == .success ? value : nil
    }
}
