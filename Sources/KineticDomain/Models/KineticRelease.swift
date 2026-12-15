import Foundation

public struct KineticRelease: Decodable, Equatable, Sendable {
    private struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let state: String
    }

    public let tag: String
    private let draft: Bool
    private let assets: [Asset]

    private enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
        case draft, assets
    }

    public var page: URL {
        URL(string: "https://github.com/andretmarques/Kinetic/releases")!.appending(path: "tag/\(tag)")
    }

    public static func newestUpdate(in releases: [Self], installedVersion: String) -> Self? {
        guard let installed = Version(installedVersion) else { return nil }
        return releases.compactMap { release -> (release: Self, version: Version)? in
            guard !release.draft, release.assets.contains(where: { $0.name == "Kinetic.dmg" && $0.state == "uploaded" }),
                  let version = Version(release.tag), version > installed else { return nil }
            return (release, version)
        }
        .max(by: { $0.version < $1.version })?.release
    }

    private struct Version: Comparable {
        let channel: Int
        let numbers: [Int]

        init?(_ value: String) {
            let body: Substring
            if value.hasPrefix("alpha-") {
                channel = 0
                body = value.dropFirst(6)
            } else if value.hasPrefix("beta-") {
                channel = 1
                body = value.dropFirst(5)
            } else {
                channel = 2
                body = value.first == "v" ? value.dropFirst() : value[...]
            }
            let parts = body.split(separator: ".", omittingEmptySubsequences: false)
            let parsed = parts.compactMap { part in
                part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
            }
            guard !parsed.isEmpty, parsed.count == parts.count, channel != 2 || parts.count == 3 else { return nil }
            // Treat a missing trailing component as zero.
            numbers = Array(parsed.prefix(through: parsed.lastIndex(where: { $0 != 0 }) ?? 0))
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.channel != rhs.channel { return lhs.channel < rhs.channel }
            return lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
        }
    }
}
