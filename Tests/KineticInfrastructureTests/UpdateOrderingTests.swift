import Foundation
import Testing
@testable import KineticInfrastructure

@Suite struct UpdateOrderingTests {
    @Test func patchReleaseIsNewer() async throws {
        #expect(try await offer(of: "alpha-1.5.1", to: "alpha-1.5") == "alpha-1.5.1")
    }

    @Test func patchReleaseIsNotDowngraded() async throws {
        // The older version gets this record, so only the order can withhold it below.
        #expect(try await offer(of: "alpha-1.5", to: "alpha-1.4") == "alpha-1.5")
        #expect(try await offer(of: "alpha-1.5", to: "alpha-1.5.1") == nil)
    }

    private func offer(of tag: String, to installed: String) async throws -> String? {
        let digest = String(repeating: "a", count: 64)
        let page = """
            [{"tag_name": "\(tag)", "html_url": "https://github.com/andretmarques/Kinetic/releases/tag/\(tag)",
              "draft": false, "prerelease": false, "published_at": "2026-12-22T12:00:00Z",
              "assets": [{"name": "Kinetic.dmg", "state": "uploaded", "size": 1, "digest": "sha256:\(digest)"}]}]
            """
        return try await UpdateCheck(load: { request in
            (Data(page.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }).check(installed: installed)?.tag
    }
}
