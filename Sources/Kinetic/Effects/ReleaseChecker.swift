import Foundation
import KineticDomain
import Observation

@MainActor
@Observable
final class ReleaseChecker {
    enum Status {
        case idle, checking, current, available(KineticRelease), failed
    }

    private(set) var status = Status.idle

    var availableRelease: KineticRelease? {
        if case let .available(release) = status { return release }
        return nil
    }

    var isChecking: Bool {
        if case .checking = status { return true }
        return false
    }

    func check() async {
        guard !isChecking else { return }
        guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            status = .failed
            return
        }
        let publishedReleases = URL(string: "https://api.github.com/repos/andretmarques/Kinetic/releases?per_page=30")!
        status = .checking
        do {
            var request = URLRequest(url: publishedReleases, timeoutInterval: 12)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                status = .failed
                return
            }
            let releases = try JSONDecoder().decode([KineticRelease].self, from: data)
            let update = KineticRelease.newestUpdate(in: releases, installedVersion: installed)
            status = update.map(Status.available) ?? .current
        } catch {
            status = Task.isCancelled ? .idle : .failed
        }
    }
}
