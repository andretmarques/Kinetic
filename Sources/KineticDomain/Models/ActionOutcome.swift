/// The outcome of dispatching one action. Sent means Kinetic posted the input or the system
/// tool exited successfully. It does not confirm that macOS or the receiving app performed the action.
public enum ActionOutcome: Equatable, Sendable {
    case sent
    case ignored
    case failed(ActionFailure)
}

/// Guidance safe to share with Settings. Symbolic titles come from the fixed action catalog.
public enum ActionFailure: Codable, Equatable, Sendable {
    case desktopDisabled(Int)
    case desktopUnavailable(Int)
    case invalidDesktop
    case shortcutDisabled(String)
    case shortcutUnavailable(String)
    case inputUnavailable
    case unsupportedClick
    case openFailed
    case shortcutLaunchFailed
    case shortcutFailed
    case shortcutTimedOut

    public static let shortcutDeadlineSeconds = 60

    public static let missionControlPath = "System Settings → Keyboard → Keyboard Shortcuts → Mission Control"

    private static let dictationPath = "System Settings → Keyboard → Dictation → Shortcut"

    public var guidance: String {
        switch self {
        case let .desktopDisabled(number):
            "Turn on ‘Switch to Desktop \(number)’ in \(Self.missionControlPath). Then try again."
        case let .desktopUnavailable(number):
            "Kinetic couldn’t read ‘Switch to Desktop \(number)’. Check \(Self.missionControlPath)."
        case .invalidDesktop:
            "Choose a desktop numbered 1 through 16 for this binding."
        case let .shortcutDisabled(title) where title == KineticAction.dictation.title:
            "The Dictation shortcut is off. Choose a shortcut in \(Self.dictationPath), then try again."
        case let .shortcutUnavailable(title) where title == KineticAction.dictation.title:
            "Kinetic couldn’t read the Dictation shortcut. Check \(Self.dictationPath)."
        case let .shortcutDisabled(title):
            "The shortcut for ‘\(title)’ is off. Check Keyboard Shortcuts in System Settings, then try again."
        case let .shortcutUnavailable(title):
            "Kinetic couldn’t read the shortcut for ‘\(title)’. Check Keyboard Shortcuts in System Settings."
        case .inputUnavailable:
            "Kinetic couldn’t send the input. Try the binding again."
        case .unsupportedClick:
            "Use a mouse button binding for this click."
        case .openFailed:
            "The macOS open tool failed. Try opening the app from Finder."
        case .shortcutLaunchFailed:
            "Kinetic couldn’t start the shortcuts tool. Try running the shortcut in Shortcuts."
        case .shortcutFailed:
            "The shortcut run failed. Try running it in Shortcuts."
        case .shortcutTimedOut:
            "The shortcut reached the \(Self.shortcutDeadlineSeconds)-second deadline. Try running it in Shortcuts."
        }
    }
}
