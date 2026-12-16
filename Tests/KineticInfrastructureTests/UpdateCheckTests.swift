import Foundation
import Testing
@testable import KineticInfrastructure

@Suite struct UpdateCheckTests {
    @Test func numericOrder() async throws {
        let result = try await check("alpha-1.9", [release("alpha-1.10")])
        #expect(result?.tag == "alpha-1.10")

        let rejected = ["alpha-1.8", "alpha-1.9", "alpha-01.9.0", "alpha-1..11", "alpha-+2",
                        "alpha-2 ", "alpha-2-RC", "alpha-٢", "2.0.0"]
        let noUpdate = try await check("alpha-1.9", rejected.map { release($0) })
        #expect(noUpdate == nil)

        let longTag = "alpha-100000000000000000000000000000000000000"
        let longUpdate = try await check("alpha-99999999999999999999999999999999999999", [release(longTag)])
        #expect(longUpdate?.tag == longTag)

        let stable = try await check("1.2.9", [release("v1.2.10")])
        #expect(stable?.tag == "v1.2.10")

        let tied = try await check("alpha-1", [release("alpha-2"), release("alpha-02.0")])
        #expect(tied?.tag == "alpha-02.0")
    }

    @Test func channelOrder() async throws {
        let alpha = release("alpha-99")
        let olderStable = try await check("beta-2.0", [release("v1.0.0")])
        #expect(olderStable == nil)
        let transition = try await check("beta-2.0", [release("v1.0.0"), release("v2.0.0")])
        #expect(transition?.tag == "v2.0.0")

        let records = [release("v2.0.0"), release("beta-2.1"), alpha]
        for candidates in [records, Array(records.reversed())] {
            let result = try await check("beta-2.0", candidates)
            #expect(result?.tag == "beta-2.1")
        }

        let beta = try await check("alpha-2", [release("alpha-2.0"), release("beta-2.0")])
        #expect(beta?.tag == "beta-2.0")
        let stable = try await check("alpha-2", [release("beta-2.0"), release("v2.0.0"), release("alpha-2.0")])
        #expect(stable?.tag == "v2.0.0")
        let prereleases = try await check("2.0.0", [release("beta-99"), alpha])
        #expect(prereleases == nil)
    }

    @Test func releaseFlags() async throws {
        for tag in ["alpha-3", "beta-3"] {
            for flag in [true, false, nil] as [Bool?] {
                var record = release(tag)
                record["prerelease"] = flag
                let result = try await check("alpha-2", [record])
                #expect(result?.tag == tag)
            }
            for malformed in [NSNull(), "false"] as [Any] {
                var record = release(tag)
                record["prerelease"] = malformed
                let result = try await check("alpha-2", [record])
                #expect(result == nil)
            }
        }
        for flag in [true, false, nil] as [Bool?] {
            var record = release("v3.0.0")
            record["prerelease"] = flag
            let result = try await check("beta-2", [record])
            #expect(result?.tag == (flag == false ? "v3.0.0" : nil))
        }
    }

    @Test func mixedPage() async throws {
        var candidate = release("beta-4")
        let badAssets: [Any] = [NSNull(), asset(size: "100")]
        candidate["assets"] = badAssets + [asset()]
        let invalid: [Any] = [NSNull(), 17, ["tag_name": 5],
                              release("beta-5").merging(["assets": [asset(size: "100")]]) { _, new in new }]
        let result = try await check("beta-2", Array(invalid.prefix(2)) + [candidate] + Array(invalid.suffix(2)))
        #expect(result?.tag == "beta-4")
        candidate["assets"] = badAssets
        let noUpdate = try await check("beta-2", invalid + [candidate])
        #expect(noUpdate == nil)
    }

    @Test func eligibleOnly() async throws {
        let overrides: [[String: Any]] = [
            ["draft": true], ["draft": NSNull()], ["published_at": NSNull()], ["published_at": " \n"],
            ["assets": []], ["assets": NSNull()], ["assets": [asset(name: "source.zip")]],
            ["assets": [asset(name: "kinetic.dmg")]], ["assets": [asset(name: "\u{212A}inetic.dmg")]],
            ["assets": [asset(state: "starter")]],
            ["assets": [asset(size: 0)]], ["assets": [asset(size: -1)]], ["assets": [asset(size: 1.5)]],
            ["assets": [asset(name: "other.dmg"), asset(state: "starter"), asset(size: 0)]],
        ]
        let invalid = overrides.map { release("beta-9").merging($0) { _, new in new } }
        for record in invalid {
            let result = try await check("beta-2", [record])
            #expect(result == nil, "Accepted \(record)")
        }
        let empty = try await check("beta-2", [])
        #expect(empty == nil)
        let result = try await check("beta-2", invalid + [release("beta-3")])
        #expect(result?.tag == "beta-3")
    }

    @Test func exactPage() async throws {
        let exact = "https://github.com/andretmarques/Kinetic/releases/tag/beta-2"
        var record = release("beta-2")
        let result = try await check("beta-1", [record])
        #expect(result?.url.absoluteString == exact)
        let substitutes: [(String, String)] = [
            ("https:", "http:"), ("github.com", "user:pass@github.com"),
            ("github.com", "github.com.example.com"), ("github.com", "github.com:443"),
            ("andretmarques/Kinetic", "andretmarques/Other"), ("Kinetic", "\u{212A}inetic"),
            ("/tag/beta-2", "/latest"),
            ("/tag/", "/download/"), ("beta-2", "beta-3"), ("/tag/", "/tag%2F"),
            ("beta-2", "beta-2/"), ("beta-2", "beta-2?q=1"), ("beta-2", "beta-2#notes"),
        ]
        for (original, replacement) in substitutes {
            let badURL = exact.replacingOccurrences(of: original, with: replacement)
            record["html_url"] = badURL
            let rejected = try await check("beta-1", [record])
            #expect(rejected == nil, "Accepted \(badURL)")
        }
        record.removeValue(forKey: "html_url")
        let missing = try await check("beta-1", [record])
        #expect(missing == nil)
    }

    @Test func allPages() async throws {
        let next = #"<https://api.github.com/previous>; rel="prev", <https://example.com/next>; rel="next""#
        let last = #"<https://api.github.com/first>; rel="first", <https://api.github.com/previous>; rel="prev""#
        for tags in [["beta-2", "beta-10", "beta-3"], ["beta-10", "beta-3", "beta-2"]] {
            let bodies = try tags.map { try JSONSerialization.data(withJSONObject: [release($0)]) }
            let recorder = RequestRecorder()
            let client = UpdateCheck { request in
                let index = await recorder.record(request)
                guard bodies.indices.contains(index) else { throw URLError(.badServerResponse) }
                return (bodies[index], Self.response(for: request, link: index == 2 ? last : next))
            }
            let result = try await client.check(installed: "beta-1")
            #expect(result?.tag == "beta-10")
            let requests = await recorder.requests
            let pages = Self.pages(in: requests)
            #expect(pages == [1, 2, 3])
            #expect(requests.compactMap { $0.url?.absoluteString } == (1...3).map {
                "https://api.github.com/repos/andretmarques/Kinetic/releases?per_page=100&page=\($0)"
            })
            for request in requests {
                #expect(request.httpMethod == "GET")
                #expect(request.httpBody == nil)
                #expect(request.httpBodyStream == nil)
                #expect(request.allHTTPHeaderFields == [
                    "Accept": "application/vnd.github+json",
                    "User-Agent": "Kinetic",
                ])
                #expect(!request.httpShouldHandleCookies)
                #expect(request.timeoutInterval == 30)
            }
        }
    }

    @Test func failedCheck() async throws {
        let recorder = RequestRecorder()
        let invalidVersion = UpdateCheck { request in
            _ = await recorder.record(request)
            return (Data("[]".utf8), Self.response(for: request))
        }
        for version in ["", " ", "latest", "v2.0.0", "2.0", "beta-2."] {
            await #expect(throws: (any Error).self) { try await invalidVersion.check(installed: version) }
        }
        #expect(await recorder.requests.isEmpty)

        for code in [URLError.Code.notConnectedToInternet, .timedOut] {
            let offline = UpdateCheck { _ in throw URLError(code) }
            await #expect(throws: (any Error).self) { try await offline.check(installed: "beta-1") }
        }
        let nonHTTP = UpdateCheck { request in
            (Data("[]".utf8), URLResponse(url: request.url!, mimeType: nil,
                                         expectedContentLength: 0, textEncodingName: nil))
        }
        await #expect(throws: (any Error).self) { try await nonHTTP.check(installed: "beta-1") }

        for (status, body) in [(302, "[]"), (403, "[]"), (429, "[]"), (500, "[]"), (200, "["), (200, "{}"),
                               (200, "null"), (200, "123")] {
            let invalidPage = UpdateCheck { request in
                (Data(body.utf8), Self.response(for: request, status: status))
            }
            await #expect(throws: (any Error).self) { try await invalidPage.check(installed: "beta-1") }
        }

        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        for (status, body) in [(500, "[]"), (200, "{}")] {
            let recorder = RequestRecorder()
            let partial = UpdateCheck { request in
                if await recorder.record(request) == 0 {
                    return (winner, Self.response(for: request, link: #"<https://example.com/next>; rel="next""#))
                }
                return (Data(body.utf8), Self.response(for: request, status: status))
            }
            await #expect(throws: (any Error).self) { try await partial.check(installed: "beta-1") }
            #expect(await recorder.requests.count == 2)
        }
    }

    @Test func retry() async throws {
        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        let recorder = RequestRecorder()
        let client = UpdateCheck { request in
            let index = await recorder.record(request)
            return (winner, Self.response(for: request, status: index == 0 ? 500 : 200))
        }
        await #expect(throws: (any Error).self) { try await client.check(installed: "beta-1") }
        let result = try await client.check(installed: "beta-1")
        #expect(result?.tag == "beta-2")
        let requests = await recorder.requests
        let pages = Self.pages(in: requests)
        #expect(pages == [1, 1])
    }

    @Test func cancelBetweenPages() async throws {
        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        let recorder = RequestRecorder()
        let client = UpdateCheck { request in
            let index = await recorder.record(request)
            if index == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            return (winner, Self.response(for: request,
                                          link: index == 0 ? #"<https://example.com/next>; rel="next""# : nil))
        }
        let task = Task { try await client.check(installed: "beta-1") }
        await #expect(throws: CancellationError.self) { try await task.value }
        let requests = await recorder.requests
        let pages = Self.pages(in: requests)
        #expect(pages == [1])
    }

    @Test func delayedCheck() async throws {
        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        for (cancel, fail) in [(false, false), (true, false), (true, true)] {
            let loader = HeldLoader()
            let client = UpdateCheck { request in
                try await loader.hold()
                return (winner, Self.response(for: request))
            }
            let task = Task { try await client.check(installed: "beta-1") }
            await loader.waitForRequest()
            #expect(await loader.requests == 1)
            if cancel { task.cancel() }
            await loader.finish(fail: fail)
            if cancel {
                await #expect(throws: CancellationError.self) { try await task.value }
                #expect(task.isCancelled)
            } else {
                let result = try await task.value
                #expect(result?.tag == "beta-2")
            }
            #expect(await loader.requests == 1)
        }
    }

    private actor HeldLoader {
        private(set) var requests = 0
        private var waiting: CheckedContinuation<Void, Never>?
        private var held: CheckedContinuation<Void, any Error>?

        func hold() async throws {
            requests += 1
            try await withCheckedThrowingContinuation { continuation in
                held = continuation
                waiting?.resume()
                waiting = nil
            }
        }

        func waitForRequest() async {
            if held != nil { return }
            await withCheckedContinuation { waiting = $0 }
        }

        func finish(fail: Bool) {
            let continuation = held
            held = nil
            if fail {
                continuation?.resume(throwing: URLError(.timedOut))
            } else {
                continuation?.resume()
            }
        }
    }

    private actor RequestRecorder {
        private(set) var requests: [URLRequest] = []

        func record(_ request: URLRequest) -> Int {
            let index = requests.count
            requests.append(request)
            return index
        }
    }

    private static func pages(in requests: [URLRequest]) -> [Int] {
        requests.compactMap { request in
            guard let url = request.url,
                  let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "page" })?.value else { return nil }
            return Int(value)
        }
    }

    private func check(_ installed: String, _ records: [Any]) async throws -> UpdateCheck.Release? {
        let data = try JSONSerialization.data(withJSONObject: records)
        return try await UpdateCheck { request in
            (data, Self.response(for: request))
        }.check(installed: installed)
    }

    private func release(_ tag: String) -> [String: Any] {
        [
            "tag_name": tag,
            "html_url": "https://github.com/andretmarques/Kinetic/releases/tag/\(tag)",
            "draft": false,
            "prerelease": false,
            "published_at": "2026-12-01T12:00:00Z",
            "assets": [asset()],
        ]
    }

    private func asset(name: String = "Kinetic.dmg", state: String = "uploaded", size: Any = 1) -> [String: Any] {
        ["name": name, "state": state, "size": size]
    }

    private static func response(
        for request: URLRequest, status: Int = 200, link: String? = nil
    ) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                        headerFields: link.map { ["Link": $0] })!
    }
}
