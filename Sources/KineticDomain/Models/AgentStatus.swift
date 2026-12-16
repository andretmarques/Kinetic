public struct AgentStatus: Codable, Equatable, Sendable {
    public var profile: MouseProfileUse? = nil
    public var eventTapActive: Bool
    public var accessibilityGranted: Bool
    public var inputMonitoringGranted: Bool
    public var devices: [DeviceInfo]
    public var fnLocked: Bool
    /// Whether an app holds macOS Secure Input, which hides every key press from the event tap.
    public var secureInputOn: Bool

    public init(
        eventTapActive: Bool = false,
        accessibilityGranted: Bool = false,
        inputMonitoringGranted: Bool = false,
        devices: [DeviceInfo] = [],
        fnLocked: Bool = false,
        secureInputOn: Bool = false
    ) {
        self.eventTapActive = eventTapActive
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.devices = devices
        self.fnLocked = fnLocked
        self.secureInputOn = secureInputOn
    }
}

public enum Permission: String, Sendable {
    case accessibility, inputMonitoring
}

public enum MouseProfileUse: Codable, Equatable, Sendable {
    case device(key: String, name: String)
    case shared, multiple, noMouse, paused, unavailable

    public var key: String? {
        switch self {
        case let .device(key, _): key
        case .shared, .multiple: KineticConfig.allMiceKey
        case .noMouse, .paused, .unavailable: nil
        }
    }

    public var title: String {
        switch self {
        case let .device(_, name): name
        case .shared, .multiple: "All Mice"
        case .noMouse: "No enabled mouse"
        case .paused: "Paused"
        case .unavailable: "Profile unavailable"
        }
    }

    public var reason: String? {
        self == .multiple ? "macOS can't tell which mouse sent the event. Pointer speed stays separate." : nil
    }
}
