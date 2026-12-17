import CryptoKit
import Foundation

public struct UpdateCheck: Sendable {
    public struct Release: Sendable {
        public let tag: String
        public let url: URL
        public let digest: String
        public var version: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
        public var download: URL { URL(string: "\(UpdateCheck.downloads)\(tag)/Kinetic.dmg")! }
    }

    private static let releasesAPI = "https://api.github.com/repos/andretmarques/Kinetic/releases"
    private static let releasePage = "https://github.com/andretmarques/Kinetic/releases/tag/"
    private static let downloads = "https://github.com/andretmarques/Kinetic/releases/download/"
    private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        // Release assets redirect to a CDN, so downloads follow redirects. ATS keeps them on HTTPS.
        self.init(load: { try await session.data(for: $0, delegate: NoRedirects()) },
                  fetch: { try await session.data(for: $0) })
    }

    init(load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
         fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { _ in
             throw CheckError.invalidResponse
         }) {
        self.load = load
        self.fetch = fetch
    }

    /// Writes the release's DMG only when it matches the digest GitHub recorded at upload.
    public func download(_ release: Release, to file: URL) async throws {
        var request = URLRequest(url: release.download)
        request.setValue("Kinetic", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await fetch(request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CheckError.invalidResponse }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.digest else { throw CheckError.digestMismatch }
        try data.write(to: file, options: .atomic)
    }

    public func check(installed: String) async throws -> Release? {
        guard let installed = Version(installed, isTag: false) else { throw CheckError.invalidVersion }
        var pageNumber = 1
        var best: (version: Version, release: Release)?
        while true {
            let url = URL(string: "\(Self.releasesAPI)?per_page=100&page=\(pageNumber)")!
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.httpShouldHandleCookies = false
            request.setValue("Kinetic", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

            try Task.checkCancellation()
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await load(request)
            } catch {
                try Task.checkCancellation()
                throw error
            }
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse, response.statusCode == 200
            else { throw CheckError.invalidResponse }
            let records = try JSONDecoder().decode([Element<Record>].self, from: data).compactMap(\.value)
            for record in records {
                let page = Self.releasePage + record.tag
                guard let version = Version(record.tag, isTag: true),
                      version.channel >= installed.channel, version > installed,
                      version.channel != .stable || record.prerelease == false,
                      !record.draft, !record.publishedAt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let digest = record.assets.lazy.compactMap({ $0.value?.sha256 }).first,
                      record.htmlURL.utf8.elementsEqual(page.utf8), let url = URL(string: page)
                else { continue }
                if let best, version < best.version || (version == best.version && record.tag >= best.release.tag) {
                    continue
                }
                best = (version, Release(tag: record.tag, url: url, digest: digest))
            }

            let link = response.value(forHTTPHeaderField: "Link")
            guard link?.range(of: #"<[^>]*>\s*;\s*rel="next""#, options: .regularExpression) != nil
            else { return best?.release }
            pageNumber += 1
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }

    private enum CheckError: Error {
        case invalidVersion, invalidResponse, digestMismatch
    }

    private struct Element<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) {
            value = try? Value(from: decoder)
        }
    }

    private struct Record: Decodable {
        let tag: String
        let htmlURL: String
        let prerelease: Bool?
        let assets: [Element<Asset>]
        let draft: Bool
        let publishedAt: String

        enum CodingKeys: String, CodingKey {
            case prerelease, assets, draft
            case tag = "tag_name"
            case htmlURL = "html_url"
            case publishedAt = "published_at"
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            tag = try fields.decode(String.self, forKey: .tag)
            htmlURL = try fields.decode(String.self, forKey: .htmlURL)
            assets = try fields.decode([Element<Asset>].self, forKey: .assets)
            draft = try fields.decode(Bool.self, forKey: .draft)
            publishedAt = try fields.decode(String.self, forKey: .publishedAt)
            prerelease = fields.contains(.prerelease) ? try fields.decode(Bool.self, forKey: .prerelease) : nil
        }
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
        let digest: String?

        /// The hex digest, when this is the downloadable DMG.
        var sha256: String? {
            guard name.utf8.elementsEqual("Kinetic.dmg".utf8), state == "uploaded", size > 0,
                  let digest, digest.hasPrefix("sha256:") else { return nil }
            let hex = digest.utf8.dropFirst(7)
            guard hex.count == 64, hex.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return nil }
            return String(digest.dropFirst(7))
        }
    }

    private struct Version: Comparable {
        enum Channel: Int, Comparable {
            case alpha, beta, stable

            static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        }

        let channel: Channel
        let numbers: [Substring]

        init?(_ value: String, isTag: Bool) {
            var digits = value[...]
            if digits.hasPrefix("alpha-") {
                channel = .alpha
                digits = digits.dropFirst(6)
            } else if digits.hasPrefix("beta-") {
                channel = .beta
                digits = digits.dropFirst(5)
            } else {
                channel = .stable
                if isTag {
                    guard digits.first == "v" else { return nil }
                    digits = digits.dropFirst()
                }
            }

            let fields = digits.split(separator: ".", omittingEmptySubsequences: false)
            guard !fields.isEmpty, channel != .stable || fields.count == 3,
                  fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
            else { return nil }

            var numbers = fields.map { $0.drop(while: { $0 == "0" }) }
            while numbers.last?.isEmpty == true {
                numbers.removeLast()
            }
            self.numbers = numbers
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            for (left, right) in zip(lhs.numbers, rhs.numbers) where left != right {
                if left.count != right.count { return left.count < right.count }
                return left < right
            }
            if lhs.numbers.count != rhs.numbers.count { return lhs.numbers.count < rhs.numbers.count }
            return lhs.channel < rhs.channel
        }
    }
}
