import Foundation
import KineticDomain

/// Reads the user's real shortcuts from System Settings, so "Next Desktop" does whatever they set.
final class SymbolicHotkeys {
    enum Hotkey {
        case missionControl, applicationWindows, showDesktop, moveLeftASpace, moveRightASpace
        case switchToDesktop(Int), spotlight, notificationCenter, launchpad, dictation

        var id: Int {
            switch self {
            case .missionControl: 32
            case .applicationWindows: 33
            case .showDesktop: 36
            case .moveLeftASpace: 79
            case .moveRightASpace: 81
            case let .switchToDesktop(number): 117 + number
            case .spotlight: 64
            case .notificationCenter: 163
            case .launchpad: 160
            case .dictation: 164
            }
        }
    }

    private let readEntries: () -> [String: Any]

    init(readEntries: @escaping () -> [String: Any] = {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
    }) {
        self.readEntries = readEntries
    }

    func binding(for hotkey: Hotkey) -> SymbolicHotkeyBinding? {
        guard let entry = readEntries()[String(hotkey.id)] else { return nil }
        return SymbolicHotkeyBinding(plistEntry: entry)
    }
}
