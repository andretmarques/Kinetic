import CryptoKit
import Darwin
import Foundation
import KineticDomain

/// The notifications the settings app and the agent use to talk to each other.
public enum AgentMessage: String, Sendable {
    case configChanged
    case statusChanged
    case reapplyRequested = "reapply"
    case statusRequested
    case profileOpened, profileCancelled, profileRequested, profileConfirmed
    case permissionRequested
    case learnRenew
    case learnStop
    case buttonPressed
    case agentQuitByUser

    fileprivate var name: Notification.Name {
        Notification.Name("com.andremarques.kinetic.\(rawValue)")
    }
}

public enum AgentChannel {
    public static func digest(_ status: AgentStatus) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(status)).map { Data(SHA256.hash(data: $0)) }
    }

    public static func encode(_ payload: some Encodable) -> String? {
        (try? JSONEncoder().encode(payload)).map { String(decoding: $0, as: UTF8.self) }
    }

    public static func decode<Payload: Decodable>(_ type: Payload.Type, from payload: String?) -> Payload? {
        payload.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    public static func post(_ message: AgentMessage, payload: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            message.name,
            object: payload,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public static func observe(
        _ message: AgentMessage,
        handler: @escaping @Sendable @MainActor (String?) -> Void
    ) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: message.name,
            object: nil,
            queue: .main
        ) { notification in
            let payload = notification.object as? String
            MainActor.assumeIsolated {
                handler(payload)
            }
        }
    }
}

public struct ProfileOpen: Codable, Sendable {
    public static let lifetime: TimeInterval = 5
    public let id: UUID
    public let clickedAt: TimeInterval
    private let bundleDigest: Data

    public init(bundle: URL, clickedAt: TimeInterval) {
        id = UUID()
        self.clickedAt = clickedAt
        bundleDigest = Self.digest(bundle)
    }

    private static func digest(_ bundle: URL) -> Data {
        Data(SHA256.hash(data: Data(bundle.standardizedFileURL.resolvingSymlinksInPath().path.utf8)))
    }

    private func isCurrent(at now: TimeInterval) -> Bool {
        (0..<Self.lifetime).contains(now - clickedAt)
    }

    public func isValid(for bundle: URL, now: TimeInterval) -> Bool {
        isCurrent(at: now) && bundleDigest == Self.digest(bundle)
    }

    private static func marker(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(".profile-\(id.uuidString)")
    }

    public func markReady(in directory: URL, current: UUID?, now: TimeInterval) -> Bool {
        guard id == current, isCurrent(at: now) else { return false }
        return (try? Data().write(to: Self.marker(for: id, in: directory), options: .withoutOverwriting)) != nil
    }

    public func isReady(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: Self.marker(for: id, in: directory).path)
    }

    public func revoke(in directory: URL) {
        _ = Self.consume(id, in: directory)
    }

    // One unlink decides whether cancellation or navigation wins across processes.
    public static func consume(_ id: UUID, in directory: URL) -> Bool {
        unlink(marker(for: id, in: directory).path) == 0
    }
}

public struct ProfileRead: Codable, Sendable {
    public let id: UUID
    public let generation: UUID?
    public let startup: Bool

    public init(id: UUID, generation: UUID?, startup: Bool) {
        self.id = id
        self.generation = generation
        self.startup = startup
    }
}

public struct ProfileConfirmation: Codable, Sendable {
    public let id: UUID
    public let digest: Data

    public init(id: UUID, digest: Data) {
        self.id = id
        self.digest = digest
    }
}
