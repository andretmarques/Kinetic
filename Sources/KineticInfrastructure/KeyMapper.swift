import Darwin
import Foundation
import KineticDomain

public final class KeyMapper: Sendable {
    private typealias Row = [String: UInt64]
    private static let source = "HIDKeyboardModifierMappingSrc"
    private static let destination = "HIDKeyboardModifierMappingDst"

    private let queue = DispatchQueue(label: "kinetic.keyboard", qos: .userInitiated)
    private let journal: URL
    private let boot: UUID?
    private let services: @Sendable () throws -> [KeyboardService]

    public convenience init(directory: URL) {
        self.init(directory: directory, boot: Self.bootSession(), services: KeyboardService.connected)
    }

    init(directory: URL, boot: UUID?, services: @escaping @Sendable () throws -> [KeyboardService]) {
        journal = directory.appendingPathComponent("keyboard-claims.json")
        self.boot = boot
        self.services = services
    }

    public func apply(config: KineticConfig, keyboards: [KeyboardMapping], force _: Bool) {
        let eligible = keyboards.filter { $0.device.kind == .keyboard && !$0.device.isApple && config.isEnabled($0.device) }
        let desired = Dictionary(eligible.map { ($0.device.key, $0.pairs) }, uniquingKeysWith: { first, _ in first })
        queue.async { try? self.reconcile(desired) }
    }

    public func restore() { queue.sync { try? reconcile([:]) } }

    public func refresh(_ state: AgentState) {
        var current = state
        for effect in AgentReducer.reduce(&current, .reapplyRequested) {
            if case let .applySettings(config, keyboards, _, force) = effect {
                apply(config: config, keyboards: keyboards, force: force)
            }
        }
    }

    func drain() { queue.sync {} }

    private struct Claim: Codable, Equatable {
        let owned: [Row]
        var pending: [Row] = []
    }

    private struct Journal: Codable {
        let boot: UUID
        var claims: [String: Claim] = [:]
    }

    private func load(_ boot: UUID) throws -> Journal {
        do {
            let saved = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journal))
            let validClaims = saved.claims.allSatisfy { key, claim in
                let parts = key.split(separator: "/", maxSplits: 1)
                guard parts.count == 2, let id = UInt64(parts[0]), id > 0, String(id) == parts[0],
                      parts[1].wholeMatch(of: /keyboard:[0-9a-f]{4,8}:[0-9a-f]{4,8}/) != nil else { return false }
                return Self.valid(claim.owned) && Self.valid(claim.pending)
            }
            guard validClaims else { throw CocoaError(.fileReadCorruptFile) }
            return saved.boot == boot ? saved : Journal(boot: boot)
        } catch CocoaError.fileReadNoSuchFile {
            var info = stat()
            guard lstat(journal.path, &info) == -1, errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
            return Journal(boot: boot)
        }
    }

    private func reconcile(_ desired: [String: [HIDKeyPair]]) throws {
        guard let boot else { return }
        var state = try load(boot)
        let identified = try services().compactMap { service in service.identity().map { ($0, service) } }
        let byID = Dictionary(grouping: identified, by: { $0.0.id })
        for (identity, service) in identified where byID[identity.id]?.count == 1 {
            let key = "\(identity.id)/\(identity.model)"
            let wanted = desired[identity.model] ?? []
            let previous = state.claims[key]
            // Assumption, not yet proven natively: macOS gives no value until a keyboard's first mapping. With entries of ours owned or pending, no value is a failed read.
            // Accepted risk: with neither, two no-value reads overwrite a mapping another tool set on that keyboard.
            let mayBeUnmapped = (previous?.owned.isEmpty ?? true) && (previous?.pending.isEmpty ?? true)
            guard previous != nil || !wanted.isEmpty,
                  let rows = Self.snapshot(service, mayBeUnmapped: mayBeUnmapped), service.identity() == identity else { continue }
            let owned = rows.filter { previous?.owned.contains($0) == true }
            let pending = rows.filter { previous?.pending.contains($0) == true }
            let foreign = rows.filter { !owned.contains($0) }
            let occupied = Set(foreign.compactMap { $0[Self.source] })
            let additions = wanted.filter { !occupied.contains($0.source) }
                .map { [Self.source: $0.source, Self.destination: $0.destination] }
            let target = foreign + additions
            var confirmed = owned
            if Set(target) != Set(rows) {
                // A failed final save must not authorize cleanup of a recreated pair.
                state.claims[key] = Claim(owned: [], pending: pending + additions)
                try ConfigRepository.writeAtomically(state, to: journal)
                if let latest = Self.snapshot(service, mayBeUnmapped: mayBeUnmapped), service.identity() == identity {
                    if latest != rows {
                        confirmed = owned.filter { latest.contains($0) }
                    } else if service.write(target) {
                        // Keep the staged journal when readback cannot verify the service's state.
                        guard let result = Self.snapshot(service), service.identity() == identity,
                              Set(result) == Set(target) else { continue }
                        confirmed = additions
                    }
                }
            }
            // Matching pending rows may have come from another writer.
            let claim = confirmed.isEmpty && pending.isEmpty ? nil : Claim(owned: confirmed, pending: pending)
            if state.claims[key] != claim {
                state.claims[key] = claim
                try ConfigRepository.writeAtomically(state, to: journal)
            }
        }
    }

    private static func valid(_ rows: [Row]) -> Bool {
        let sources = rows.compactMap { $0[source] }
        return Set(sources).count == rows.count && rows.allSatisfy { $0.count == 2 && $0[destination] != nil }
    }

    private static func snapshot(_ service: KeyboardService, mayBeUnmapped: Bool = false) -> [Row]? {
        guard case let .success(value) = Result(catching: service.read) else { return nil }
        if value == nil, mayBeUnmapped { return [] }
        guard let raw = value as? [[String: Any]] else { return nil }
        var rows: [Row] = []
        for row in raw {
            guard row.count == 2, let from = KeyboardService.unsigned(row[source]),
                  let to = KeyboardService.unsigned(row[destination]) else { return nil }
            rows.append([source: from, destination: to])
        }
        return valid(rows) ? rows : nil
    }

    private static func bootSession() -> UUID? {
        var bytes = [UInt8](repeating: 0, count: 37)
        var size = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0,
              size == bytes.count, bytes.last == 0 else { return nil }
        return UUID(uuidString: String(decoding: bytes.dropLast(), as: UTF8.self))
    }
}
