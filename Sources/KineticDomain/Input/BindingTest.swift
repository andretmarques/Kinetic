import Foundation

public struct BindingTest: Codable, Equatable, Sendable {
    public static let handshake: UInt64 = 2_000_000_000
    public static let armLifetime: UInt64 = 10_000_000_000
    public static let resultLifetime: UInt64 = 65_000_000_000

    public enum Phase: Codable, Equatable, Sendable {
        case requested, ready, confirmed
        case armed(armedAt: UInt64), running(startedAt: UInt64), cancelling(armedAt: UInt64)
        case cancelled, expired, unavailable, sent, ignored, failed(ActionFailure)

        public var isSettled: Bool {
            switch self {
            case .requested, .ready, .confirmed, .armed, .running, .cancelling: false
            default: true
            }
        }

        public var canCancel: Bool {
            switch self {
            case .requested, .ready, .confirmed, .armed: true
            default: false
            }
        }

        public func canObserve(_ next: Phase) -> Bool {
            guard !isSettled else { return false }
            switch (self, next) {
            case (.requested, .ready), (.requested, .confirmed),
                 (.requested, .armed), (.requested, .running), (.requested, .cancelling),
                 (.ready, .confirmed), (.ready, .armed), (.ready, .running), (.ready, .cancelling),
                 (.confirmed, .armed), (.confirmed, .running), (.confirmed, .cancelling),
                 (.armed, .running), (.armed, .cancelling),
                 (.running, .sent), (.running, .ignored), (.running, .failed), (.running, .unavailable):
                return true
            case (.running, _):
                return false
            default:
                return next.isSettled
            }
        }

        public var message: String {
            switch self {
            case .requested, .ready, .confirmed: "Waiting for Kinetic Agent"
            case .armed: "Armed"
            case .running: "Waiting for result"
            case .cancelling: "Cancelling"
            case .cancelled: "Cancelled"
            case .expired: "Time expired"
            case .unavailable: "Test unavailable"
            case .sent: "Sent"
            case .ignored: "No action"
            case let .failed(failure): failure.guidance
            }
        }

        public init(outcome: ActionOutcome) {
            self = switch outcome {
            case .sent: .sent
            case .ignored: .ignored
            case let .failed(failure): .failed(failure)
            }
        }
    }

    public let id: UUID
    public let writer: UUID
    public let mouse: String
    public let button: Int
    public let issued: UInt64
    public var phase: Phase

    public init(id: UUID, writer: UUID, mouse: String, button: Int, issued: UInt64, phase: Phase = .requested) {
        self.id = id
        self.writer = writer
        self.mouse = mouse
        self.button = button
        self.issued = issued
        self.phase = phase
    }

    public var deadline: UInt64 {
        switch phase {
        case let .armed(tick), let .cancelling(tick): tick.addingClamped(Self.armLifetime)
        case let .running(tick): tick.addingClamped(Self.resultLifetime)
        default: issued.addingClamped(Self.handshake)
        }
    }

    public func assignment(in config: KineticConfig) -> KineticAction? {
        Self.assignment(in: config, mouse: mouse, button: button)
    }

    static func assignment(in config: KineticConfig, mouse: String, button: Int) -> KineticAction? {
        guard (2..<Int.max).contains(button),
              let action = config.mouseProfile(for: mouse).buttons[String(button)] else { return nil }
        switch action {
        case .passThrough: return nil
        case let .openApp(id, _) where id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: return nil
        case let .runShortcut(name) where name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: return nil
        default: return action
        }
    }

    public func isSelectable(in config: KineticConfig, devices: [DeviceInfo]) -> Bool {
        config.isSelectableMouse(mouse, devices: devices)
    }

    public var targetInstructions: String {
        "Move the pointer to the target, then press \(MouseButtons.name(button)) within 10 seconds. Other buttons work normally."
    }
}

private extension UInt64 {
    func addingClamped(_ duration: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(duration)
        return overflow ? .max : sum
    }
}
