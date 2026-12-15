import Foundation
import KineticDomain
import Testing

@Suite struct KineticReleaseTests {
    @Test func choosesTheNewestVersionWithAnUploadedDMG() throws {
        let releases = try decode("""
        [
            {"tag_name":"alpha-1.10","draft":false,"assets":[{"name":"Kinetic.dmg","state":"uploaded"}]},
            {"tag_name":"alpha-1.9","draft":false,"assets":[{"name":"Kinetic.dmg","state":"uploaded"}]},
            {"tag_name":"alpha-1.12","draft":false,"assets":[{"name":"Kinetic.dmg","state":"new"}]},
            {"tag_name":"alpha-1.13","draft":true,"assets":[{"name":"Kinetic.dmg","state":"uploaded"}]},
            {"tag_name":"v2.0.0","draft":false,"assets":[]}
        ]
        """)
        let update = KineticRelease.newestUpdate(in: releases, installedVersion: "alpha-1.8")
        #expect(update?.page.absoluteString == "https://github.com/andretmarques/Kinetic/releases/tag/alpha-1.10")
        #expect(KineticRelease.newestUpdate(in: releases, installedVersion: "alpha-1.10") == nil)
    }

    @Test func alphaCanUpgradeToStableButStableDoesNotGetPreviewOffers() throws {
        let releases = try decode("""
        [
            {"tag_name":"alpha-100.0","draft":false,"assets":[{"name":"Kinetic.dmg","state":"uploaded"}]},
            {"tag_name":"v1.0.0","draft":false,"assets":[{"name":"Kinetic.dmg","state":"uploaded"}]}
        ]
        """)
        #expect(KineticRelease.newestUpdate(in: releases, installedVersion: "alpha-1.4")?.tag == "v1.0.0")
        #expect(KineticRelease.newestUpdate(in: releases, installedVersion: "1.0.0") == nil)
    }

    private func decode(_ json: String) throws -> [KineticRelease] {
        try JSONDecoder().decode([KineticRelease].self, from: Data(json.utf8))
    }
}
