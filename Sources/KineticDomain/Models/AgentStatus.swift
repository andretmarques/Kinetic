import Foundation

public struct AgentStatus: Codable, Equatable, Sendable {
    public var requestID: UUID?
    public var writer: UUID?
    public var writerPID: Int32?
    public var profile: MouseProfileUse? = nil
    public var actionFailure: ActionFailure? = nil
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

    public func confirmedProfile(config: KineticConfig) -> MouseProfileUse {
        guard eventTapActive else { return .unavailable }
        let expected = config.paused ? .paused : config.mouseProfileUse(devices: devices)
        return profile == expected ? expected : .unavailable
    }
}

public struct ProfileOpen: Codable, Equatable, Sendable {
    public static let lifetime: TimeInterval = 5

    public let id: UUID
    public let bundle: String
    public let writer: UUID
    public let clickedAt: TimeInterval
    public var ready: Bool

    public init(id: UUID, bundle: String, writer: UUID, clickedAt: TimeInterval, ready: Bool) {
        self.id = id
        self.bundle = bundle
        self.writer = writer
        self.clickedAt = clickedAt
        self.ready = ready
    }

    public func isCurrent(at now: TimeInterval) -> Bool {
        clickedAt <= now && now < clickedAt + Self.lifetime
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
