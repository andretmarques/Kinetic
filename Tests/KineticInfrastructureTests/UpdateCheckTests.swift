import CryptoKit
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

    @Test func downloadDigest() async throws {
        let hex = String(repeating: "a", count: 64)
        let malformed: [String?] = [nil, "", "sha256:", "sha256:" + String(repeating: "a", count: 63),
                                    "sha256:" + String(repeating: "A", count: 64), "md5:" + hex,
                                    "sha256:" + hex + "a", "sha256:" + String(repeating: "g", count: 64)]
        for digest in malformed {
            var record = release("beta-2")
            record["assets"] = [asset(digest: digest)]
            let result = try await check("beta-1", [record])
            #expect(result == nil, "Accepted \(digest ?? "no digest")")
        }

        let result = try #require(try await check("beta-1", [release("beta-2")]))
        #expect(result.digest == hex)
        #expect(result.download.absoluteString
            == "https://github.com/andretmarques/Kinetic/releases/download/beta-2/Kinetic.dmg")
        #expect(result.version == "beta-2")
        let stable = try #require(try await check("1.2.0", [release("v1.2.3")]))
        #expect(stable.version == "1.2.3")
    }

    @Test func downloadChecksBytes() async throws {
        let bytes = Data("dmg".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let folder = FileManager.default.temporaryDirectory.appending(path: "UpdateCheckTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        for (status, expected) in [(200, digest), (200, String(repeating: "0", count: 64)), (404, digest)] {
            let recorder = RequestRecorder()
            let client = UpdateCheck(load: { _ in throw URLError(.badURL) }, fetch: { request in
                _ = await recorder.record(request)
                return (bytes, Self.response(for: request, status: status))
            })
            let release = UpdateCheck.Release(tag: "beta-2", url: folder, digest: expected)
            let file = folder.appending(path: "\(UUID()).dmg")
            if status == 200, expected == digest {
                try await client.download(release, to: file)
                #expect(try Data(contentsOf: file) == bytes)
            } else {
                await #expect(throws: (any Error).self) { try await client.download(release, to: file) }
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
            let requests = await recorder.requests
            #expect(requests.map(\.url) == [release.download])
            #expect(requests.first?.value(forHTTPHeaderField: "User-Agent") == "Kinetic")
        }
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

    @MainActor
    @Test func checkRelease() async throws {
        for automatic in [false, true] {
            let wrongURL = release("beta-20").merging(["html_url": "https://example.com"]) { _, new in new }
            let zeroSize = release("beta-21").merging(["assets": [asset(size: 0)]]) { _, new in new }
            let eligible = try JSONSerialization.data(withJSONObject: [
                release("alpha-99"), release("beta-2"), release("beta-10"),
            ])
            let rejected = try JSONSerialization.data(withJSONObject: [release("alpha-99"), wrongURL, zeroSize])
            for body in [eligible, rejected, Data("[]".utf8)] {
                let recorder = RequestRecorder()
                let client = UpdateCheck { request in
                    let index = await recorder.record(request)
                    return (index == 0 ? body : Data("[]".utf8), Self.response(for: request))
                }
                let context = MonitorContext()
                defer { context.clean() }
                let monitor = context.makeMonitor(checker: client)
                defer { monitor.stop() }
                #expect(monitor.hasKnownInstalledVersion)
                try await context.run(monitor, automatic: automatic)
                if body == eligible {
                    #expect(monitor.release?.url.absoluteString == "https://github.com/andretmarques/Kinetic/releases/tag/beta-10")
                } else {
                    guard case .current = monitor.result else {
                        Issue.record("Expected a complete current result")
                        continue
                    }
                    #expect(monitor.release == nil)
                }
                #expect(!monitor.isChecking)
                let requests = await recorder.requests
                #expect(Self.pages(in: requests) == [1])
                for request in requests {
                    #expect(request.url?.absoluteString == "https://api.github.com/repos/andretmarques/Kinetic/releases?per_page=100&page=1")
                    #expect(request.httpMethod == "GET")
                    #expect(request.httpBody == nil)
                    #expect(request.httpBodyStream == nil)
                    #expect(request.allHTTPHeaderFields == [
                        "Accept": "application/vnd.github+json", "User-Agent": "Kinetic",
                    ])
                    #expect(!request.httpShouldHandleCookies)
                }
                if body == eligible {
                    if automatic { context.clock.wake(at: 86_400) }
                    try await context.run(monitor, automatic: automatic)
                    if case .current = monitor.result {} else { Issue.record("Expected a complete current result") }
                    #expect(monitor.release == nil)
                    #expect(Self.pages(in: await recorder.requests) == [1, 1])
                }
            }
        }

        for version in ["Unknown", "", "  \n"] {
            let recorder = RequestRecorder()
            let context = MonitorContext()
            defer { context.clean() }
            let monitor = context.makeMonitor(installed: version, checker: UpdateCheck { request in
                _ = await recorder.record(request)
                throw URLError(.badServerResponse)
            })
            monitor.start()
            monitor.checkNow()
            await monitor.schedule?.value
            await monitor.request?.value
            #expect(monitor.installed == "Unknown")
            #expect(!monitor.hasKnownInstalledVersion)
            #expect(await recorder.requests.isEmpty)
            monitor.stop()
        }
    }

    @MainActor
    @Test func dailyChecks() async {
        let context = MonitorContext()
        defer { context.clean() }
        let recorder = RequestRecorder()
        let monitor = context.makeMonitor(checker: UpdateCheck { request in
            _ = await recorder.record(request)
            return (Data("[]".utf8), Self.response(for: request))
        })
        defer { monitor.stop() }
        monitor.start()
        _ = await context.clock.nextSleep()
        var counts = [await recorder.requests.count]
        for time: TimeInterval in [86_399, 86_400, 345_600] {
            context.clock.wake(at: time)
            _ = await context.clock.nextSleep()
            counts.append(await recorder.requests.count)
        }
        #expect(counts == [1, 1, 2, 3])
        let schedule = monitor.schedule
        monitor.stop()
        await schedule?.value
        context.clock.wake(at: 432_000)
        #expect(!monitor.isChecking)
        #expect(await recorder.requests.count == 3)
    }

    @MainActor
    @Test func wallClockRollbackAfterManualCheck() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let recorder = RequestRecorder()
        let monitor = context.makeMonitor(checker: UpdateCheck { request in
            _ = await recorder.record(request)
            return (Data("[]".utf8), Self.response(for: request))
        })
        defer { monitor.stop() }
        monitor.start()
        let initialDelay = await context.clock.nextSleep()
        #expect(initialDelay == .seconds(86_400))
        var counts = [await recorder.requests.count]

        context.clock.elapsed = 86_399
        context.clock.now = Date(timeIntervalSinceReferenceDate: 86_399)
        try await context.run(monitor, automatic: false)
        counts.append(await recorder.requests.count)

        for elapsed: TimeInterval in [86_400, 172_798, 172_799] {
            context.clock.wake(at: elapsed, wallTime: elapsed - 2)
            _ = await context.clock.nextSleep()
            counts.append(await recorder.requests.count)
        }
        #expect(counts == [1, 2, 2, 2, 3])
    }

    @MainActor
    @Test func relaunchThrottle() async throws {
        for manual in [false, true] {
            let context = MonitorContext()
            defer { context.clean() }
            let recorder = RequestRecorder()
            let client = UpdateCheck { request in
                _ = await recorder.record(request)
                throw URLError(.notConnectedToInternet)
            }
            let first = context.makeMonitor(checker: client)
            first.start()
            _ = await context.clock.nextSleep()
            await context.stop(first)

            context.clock.wake(at: 86_399)
            let relaunched = context.makeMonitor(checker: client)
            defer { relaunched.stop() }
            relaunched.start()
            let delay = await context.clock.nextSleep()
            #expect(delay == .seconds(1))
            #expect(await recorder.requests.count == 1)
            if case .idle = relaunched.result {} else { Issue.record("Throttled relaunch should be idle") }

            if manual {
                try await context.run(relaunched, automatic: false)
                #expect(await recorder.requests.count == 2)
                context.clock.wake(at: 86_400)
                let postponed = await context.clock.nextSleep()
                #expect(postponed == .seconds(86_399))
                #expect(await recorder.requests.count == 2)
                context.clock.wake(at: 172_799)
            } else {
                context.clock.wake(at: 86_400)
            }
            _ = await context.clock.nextSleep()
            #expect(await recorder.requests.count == (manual ? 3 : 2))
            await context.stop(relaunched)

            let replacement = context.makeMonitor(installed: "beta-2", checker: client)
            defer { replacement.stop() }
            try await context.run(replacement, automatic: true)
            #expect(await recorder.requests.count == (manual ? 4 : 3))
        }

        for stamp: Any? in [nil, "invalid", Date(timeIntervalSinceReferenceDate: 1),
                            Date(timeIntervalSinceReferenceDate: .infinity),
                            Date(timeIntervalSinceReferenceDate: .nan)] {
            let context = MonitorContext()
            defer { context.clean() }
            context.defaults.set(stamp, forKey: "Kinetic.updateAttempt.beta-1")
            let recorder = RequestRecorder()
            let monitor = context.makeMonitor(checker: UpdateCheck { request in
                _ = await recorder.record(request)
                return (Data("[]".utf8), Self.response(for: request))
            })
            defer { monitor.stop() }
            try await context.run(monitor, automatic: true)
            #expect(await recorder.requests.count == 1)
        }
    }

    @MainActor
    @Test func stopAndReplace() async throws {
        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        for fail in [false, true] {
            let context = MonitorContext()
            defer { context.clean() }
            let held = HeldLoader()
            let old = context.makeMonitor(checker: UpdateCheck { request in
                try await held.hold()
                return (winner, Self.response(for: request))
            })
            old.start()
            old.checkNow()
            let cancelled = try #require(old.request)
            await held.waitForRequest()
            old.stop()
            old.checkNow()
            #expect(!old.isChecking)
            #expect(cancelled.isCancelled)

            let replacement = context.makeMonitor(installed: "beta-2", checker: UpdateCheck { request in
                (winner, Self.response(for: request))
            })
            defer { replacement.stop() }
            try await context.run(replacement, automatic: true)
            await held.finish(fail: fail)
            await cancelled.value
            #expect(old.release == nil)
            if case .idle = old.result {} else { Issue.record("Cancelled result escaped") }
            #expect(replacement.release == nil)
            if case .current = replacement.result {} else { Issue.record("Expected the replacement to be current") }
        }

        let context = MonitorContext()
        defer { context.clean() }
        let first = HeldLoader()
        let second = HeldLoader()
        let recorder = RequestRecorder()
        let monitor = context.makeMonitor(checker: UpdateCheck { request in
            let index = await recorder.record(request)
            try await (index == 0 ? first : second).hold()
            return (winner, Self.response(for: request))
        })
        defer { monitor.stop() }
        monitor.start()
        monitor.checkNow()
        let cancelled = try #require(monitor.request)
        await first.waitForRequest()
        monitor.stop()
        #expect(monitor.predecessor == cancelled)

        for _ in 0..<2 {
            monitor.start()
            monitor.checkNow()
            #expect(monitor.isChecking)
            monitor.stop()
        }
        monitor.start()
        monitor.checkNow()
        let current = try #require(monitor.request)
        // Give the new check time to send a request, which it must not do while the cancelled one drains.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await recorder.requests.count == 1)
        await first.finish(fail: false)
        await cancelled.value
        await second.waitForRequest()
        #expect(monitor.isChecking)
        #expect(monitor.release == nil)
        await second.finish(fail: false)
        await current.value
        #expect(!monitor.isChecking)
        #expect(monitor.release?.tag == "beta-2")
        #expect(Self.pages(in: await recorder.requests) == [1, 1])
    }

    @MainActor
    @Test func oneFlight() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let automatic = HeldLoader()
        let manual = HeldLoader()
        let recorder = RequestRecorder()
        let next = #"<https://example.com/next>; rel="next""#
        let monitor = context.makeMonitor(checker: UpdateCheck { request in
            let index = await recorder.record(request)
            if index == 0 { try await automatic.hold() }
            if index == 2 { try await manual.hold() }
            return (Data("[]".utf8), Self.response(for: request, link: index == 0 ? next : nil))
        })
        defer { monitor.stop() }
        monitor.start()
        await automatic.waitForRequest()
        let initial = try #require(monitor.request)
        let schedule = monitor.schedule
        monitor.start()
        monitor.checkNow()
        monitor.checkNow()
        #expect(monitor.request == initial)
        #expect(monitor.schedule == schedule)
        #expect(await automatic.requests == 1)
        #expect(await recorder.requests.count == 1)

        await automatic.finish(fail: false)
        _ = await context.clock.nextSleep()
        #expect(Self.pages(in: await recorder.requests) == [1, 2])

        context.clock.wake(at: 86_399)
        let delay = await context.clock.nextSleep()
        #expect(delay == .seconds(1))
        monitor.checkNow()
        let retry = try #require(monitor.request)
        await manual.waitForRequest()
        context.clock.wake(at: 86_400)
        monitor.start()
        monitor.checkNow()
        #expect(monitor.request == retry)
        #expect(await manual.requests == 1)
        #expect(Self.pages(in: await recorder.requests) == [1, 2, 1])

        await manual.finish(fail: false)
        let postponed = await context.clock.nextSleep()
        #expect(postponed == .seconds(86_399))
        #expect(!monitor.isChecking)
        #expect(Self.pages(in: await recorder.requests) == [1, 2, 1])
    }

    @MainActor
    @Test func quietRetry() async throws {
        let winner = try JSONSerialization.data(withJSONObject: [release("beta-2")])
        let partial = try JSONSerialization.data(withJSONObject: [release("beta-3")])
        let next = #"<https://example.com/next>; rel="next""#
        for malformed in [false, true] {
            let context = MonitorContext()
            defer { context.clean() }
            let recorder = RequestRecorder()
            let monitor = context.makeMonitor(checker: UpdateCheck { request in
                switch await recorder.record(request) {
                case 0: throw URLError(.notConnectedToInternet)
                case 1: throw URLError(.timedOut)
                case 2: return (winner, Self.response(for: request))
                case 3: return (partial, Self.response(for: request, link: next))
                case 4 where malformed: return (Data("not JSON".utf8), Self.response(for: request))
                case 4: return (Data(), Self.response(for: request, status: 500))
                default: return (Data("[]".utf8), Self.response(for: request))
                }
            })
            defer { monitor.stop() }
            try await context.run(monitor, automatic: true)
            if case .idle = monitor.result {} else { Issue.record("Automatic failure must stay quiet") }
            #expect(!monitor.isChecking)

            try await context.run(monitor, automatic: false)
            if case .failed = monitor.result {} else { Issue.record("Manual failure must be visible") }
            #expect(!monitor.isChecking)

            try await context.run(monitor, automatic: false)
            #expect(monitor.release?.tag == "beta-2")
            #expect(!monitor.isChecking)

            context.clock.wake(at: 86_400)
            _ = await context.clock.nextSleep()
            #expect(monitor.release?.tag == "beta-2")
            #expect(!monitor.isChecking)

            monitor.checkNow()
            let retry = try #require(monitor.request)
            if case .idle = monitor.result {} else { Issue.record("Manual retry must clear old details") }
            #expect(monitor.isChecking)
            await retry.value
            if case .current = monitor.result {} else { Issue.record("Successful empty retry must be current") }
            #expect(monitor.release == nil)
            #expect(!monitor.isChecking)
            #expect(Self.pages(in: await recorder.requests) == [1, 1, 1, 1, 2, 1])
        }
    }

    @MainActor
    @Test func installSuccess() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let recorder = RequestRecorder()
        let held = HeldLoader()
        var relaunches = 0
        let monitor = context.makeMonitor(checker: offering("beta-2", recorder), install: { release in
            #expect(release.tag == "beta-2")
            try await held.hold()
        }, relaunch: { relaunches += 1 })
        defer { monitor.stop() }
        try await context.run(monitor, automatic: false)
        _ = await context.clock.nextSleep()

        monitor.install()
        guard case .installing = monitor.result else {
            Issue.record("Install must show as installing")
            return
        }
        #expect(monitor.release?.tag == "beta-2")
        #expect(monitor.isInstalling)
        await held.waitForRequest()

        monitor.checkNow()
        #expect(monitor.request == nil)
        context.clock.wake(at: 86_400)
        _ = await context.clock.nextSleep()
        #expect(monitor.request == nil)
        #expect(await recorder.requests.count == 1)
        #expect(relaunches == 0)

        let installation = monitor.installation
        await held.finish(fail: false)
        await installation?.value
        #expect(relaunches == 1)
        #expect(!monitor.isInstalling)
        // The app is about to quit, so nothing may replace the installing state.
        monitor.checkNow()
        monitor.install()
        #expect(monitor.request == nil)
        #expect(monitor.installation == nil)
        guard case .installing = monitor.result else {
            Issue.record("Still installing until quit")
            return
        }
    }

    @MainActor
    @Test func installFailure() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let attempts = RequestRecorder()
        var relaunches = 0
        let monitor = context.makeMonitor(checker: offering("beta-2"), install: { release in
            _ = await attempts.record(URLRequest(url: release.url))
            throw URLError(.cannotWriteToFile)
        }, relaunch: { relaunches += 1 })
        defer { monitor.stop() }
        try await context.run(monitor, automatic: false)

        for attempt in 1...2 {
            monitor.install()
            await monitor.installation?.value
            guard case .installFailed = monitor.result else {
                Issue.record("Failure must show")
                return
            }
            #expect(monitor.release?.tag == "beta-2")
            #expect(!monitor.isInstalling)
            #expect(await attempts.requests.count == attempt)
        }
        #expect(relaunches == 0)
    }

    @MainActor
    @Test func installUnavailable() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let attempts = RequestRecorder()
        let monitor = context.makeMonitor(checker: offering("beta-2"), canInstall: false, install: { release in
            _ = await attempts.record(URLRequest(url: release.url))
        })
        defer { monitor.stop() }
        try await context.run(monitor, automatic: false)

        monitor.install()
        await monitor.installation?.value
        guard case .available = monitor.result else {
            Issue.record("Release stays available")
            return
        }
        #expect(!monitor.canInstall)
        #expect(await attempts.requests.isEmpty)
    }

    @MainActor
    @Test func installQuitBeforeSwap() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        let (started, signal) = AsyncStream<Void>.makeStream()
        var relaunches = 0
        let monitor = context.makeMonitor(checker: offering("beta-2"), install: { _ in
            signal.yield()
            try await Task.sleep(for: .seconds(60))
        }, relaunch: { relaunches += 1 })
        try await context.run(monitor, automatic: false)
        monitor.install()
        try #require(monitor.isInstalling)
        for await _ in started { break }
        monitor.stop()
        #expect(monitor.isInstalling)

        await monitor.finishBeforeQuit()

        #expect(!monitor.isInstalling)
        #expect(relaunches == 0)
    }

    @MainActor
    @Test func installQuitAfterSwap() async throws {
        let context = MonitorContext()
        defer { context.clean() }
        // `HeldLoader` ignores cancellation, like the swap and the restart after it.
        let held = HeldLoader()
        var relaunches = 0
        var quit = false
        let monitor = context.makeMonitor(checker: offering("beta-2"), install: { _ in
            try await held.hold()
        }, relaunch: { relaunches += 1 })
        try await context.run(monitor, automatic: false)
        monitor.install()
        try #require(monitor.isInstalling)
        await held.waitForRequest()
        monitor.stop()
        #expect(monitor.isInstalling)

        let quitting = Task {
            await monitor.finishBeforeQuit()
            quit = true
        }
        for _ in 0..<10 { await Task.yield() }
        #expect(!quit)
        await held.finish(fail: false)
        await quitting.value

        #expect(relaunches == 1)
        #expect(!monitor.isInstalling)
    }

    private func offering(_ tag: String, _ recorder: RequestRecorder = RequestRecorder()) -> UpdateCheck {
        let records = [release(tag)]
        let data = try! JSONSerialization.data(withJSONObject: records)
        return UpdateCheck { request in
            _ = await recorder.record(request)
            return (data, Self.response(for: request))
        }
    }

    @MainActor
    private final class MonitorContext {
        let suite = "UpdateCheckTests.\(UUID())"
        let defaults: UserDefaults
        let clock = ManualClock()

        init() { defaults = UserDefaults(suiteName: suite)! }

        func clean() { defaults.removePersistentDomain(forName: suite) }

        func makeMonitor(
            installed: String = "beta-1", checker: UpdateCheck, canInstall: Bool = true,
            install: @escaping @Sendable (UpdateCheck.Release) async throws -> Void = { _ in },
            relaunch: @escaping @MainActor () async -> Void = {}
        ) -> UpdateMonitor {
            UpdateMonitor(installed: installed, checker: checker, defaults: defaults,
                          now: { self.clock.now }, monotonicNow: { self.clock.instant },
                          sleep: clock.sleep, canInstall: canInstall, install: install, relaunch: relaunch)
        }

        func stop(_ monitor: UpdateMonitor) async {
            let schedule = monitor.schedule
            monitor.stop()
            await schedule?.value
        }

        func run(_ monitor: UpdateMonitor, automatic: Bool) async throws {
            monitor.start()
            if automatic {
                _ = await clock.nextSleep()
            } else {
                monitor.checkNow()
                let request = try #require(monitor.request)
                await request.value
            }
        }
    }

    @MainActor
    private final class ManualClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        var elapsed: TimeInterval = 0
        private let origin = ContinuousClock.now
        var instant: ContinuousClock.Instant { origin.advanced(by: .seconds(elapsed)) }
        private var sleeper: (id: UUID, continuation: CheckedContinuation<Void, any Error>)?
        private let delays = AsyncStream<Duration>.makeStream()
        private lazy var iterator = delays.stream.makeAsyncIterator()

        func sleep(_ delay: Duration) async throws {
            try Task.checkCancellation()
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    sleeper = (id, continuation)
                    delays.continuation.yield(delay)
                }
            } onCancel: {
                Task { @MainActor in
                    guard let sleeper = self.sleeper, sleeper.id == id else { return }
                    self.sleeper = nil
                    sleeper.continuation.resume(throwing: CancellationError())
                }
            }
        }

        func nextSleep() async -> Duration? {
            var next = iterator
            let delay = await next.next(isolation: MainActor.shared)
            iterator = next
            return delay
        }

        func wake(at seconds: TimeInterval, wallTime: TimeInterval? = nil) {
            elapsed = seconds
            now = Date(timeIntervalSinceReferenceDate: wallTime ?? seconds)
            let previous = sleeper
            sleeper = nil
            previous?.continuation.resume()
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

    private func asset(
        name: String = "Kinetic.dmg", state: String = "uploaded", size: Any = 1,
        digest: String? = "sha256:" + String(repeating: "a", count: 64)
    ) -> [String: Any] {
        var fields: [String: Any] = ["name": name, "state": state, "size": size]
        fields["digest"] = digest
        return fields
    }

    private static func response(
        for request: URLRequest, status: Int = 200, link: String? = nil
    ) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                        headerFields: link.map { ["Link": $0] })!
    }
}
