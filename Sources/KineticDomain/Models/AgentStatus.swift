import Foundation

public struct ActionFailure: Codable, Equatable, Sendable {
    public let id: UUID
    public let action: String
    public let reason: String

    public init(action: String, reason: String) {
        id = UUID()
        self.action = action
        self.reason = reason
    }
}

public struct AgentStatus: Codable, Equatable, Sendable {
    public var eventTapActive: Bool
    public var accessibilityGranted: Bool
    public var inputMonitoringGranted: Bool
    public var devices: [DeviceInfo]
    public var fnLocked: Bool
    /// Whether an app holds macOS Secure Input, which hides every key press from the event tap.
    public var secureInputOn: Bool
    public var actionFailure: ActionFailure?

    public init(
        eventTapActive: Bool = false,
        accessibilityGranted: Bool = false,
        inputMonitoringGranted: Bool = false,
        devices: [DeviceInfo] = [],
        fnLocked: Bool = false,
        secureInputOn: Bool = false,
        actionFailure: ActionFailure? = nil
    ) {
        self.eventTapActive = eventTapActive
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.devices = devices
        self.fnLocked = fnLocked
        self.secureInputOn = secureInputOn
        self.actionFailure = actionFailure
    }
}

public enum Permission: String, Sendable {
    case accessibility, inputMonitoring
}
