import Foundation
import Observation

@MainActor
@Observable
public final class UpdateMonitor {
    public enum Result {
        case idle, current, available(UpdateCheck.Release), failed
        case installing(UpdateCheck.Release), installFailed(UpdateCheck.Release)
    }

    public let installed: String
    public private(set) var result: Result = .idle

    public var release: UpdateCheck.Release? {
        switch result {
        case .available(let release), .installing(let release), .installFailed(let release): release
        case .idle, .current, .failed: nil
        }
    }

    /// Whether this copy of Kinetic can replace itself where it is.
    public let canInstall: Bool
    public var isInstalling: Bool { installation != nil }

    public var hasKnownInstalledVersion: Bool { installed != "Unknown" }
    public var isChecking: Bool { request != nil }

    private static let interval: TimeInterval = 86_400

    private let checker: UpdateCheck
    private let defaults: UserDefaults
    private let now: () -> Date
    private let monotonicNow: () -> ContinuousClock.Instant
    private let sleep: (Duration) async throws -> Void
    private let performInstall: @Sendable (UpdateCheck.Release) async throws -> Void
    private let relaunch: @MainActor () async -> Void
    private(set) var request: Task<Void, Never>?
    private(set) var installation: Task<Void, Never>?
    @ObservationIgnored private(set) var predecessor: Task<Void, Never>?
    @ObservationIgnored private(set) var schedule: Task<Void, Never>?
    @ObservationIgnored private var deadline: ContinuousClock.Instant?

    public convenience init(installed: String, relaunch: @escaping @MainActor () async -> Void) {
        let app = Bundle.main.bundleURL
        self.init(installed: installed, checker: UpdateCheck(), defaults: .standard,
                  now: { .now }, monotonicNow: { ContinuousClock.now },
                  sleep: { try await Task.sleep(for: $0) },
                  canInstall: UpdateInstaller.canReplace(app),
                  install: { try await UpdateInstaller().install($0, over: app) },
                  relaunch: relaunch)
    }

    init(installed: String, checker: UpdateCheck, defaults: UserDefaults,
         now: @escaping () -> Date, monotonicNow: @escaping () -> ContinuousClock.Instant,
         sleep: @escaping (Duration) async throws -> Void,
         canInstall: Bool,
         install: @escaping @Sendable (UpdateCheck.Release) async throws -> Void,
         relaunch: @escaping @MainActor () async -> Void) {
        self.installed = installed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Unknown" : installed
        self.checker = checker
        self.defaults = defaults
        self.now = now
        self.monotonicNow = monotonicNow
        self.sleep = sleep
        self.canInstall = canInstall
        performInstall = install
        self.relaunch = relaunch
    }

    public func start() {
        guard schedule == nil, hasKnownInstalledVersion else { return }
        if deadline == nil { deadline = monotonicNow().advanced(by: persistedDelay) }
        schedule = Task { [weak self, monotonicNow, sleep] in
            while !Task.isCancelled {
                if let request = self?.request {
                    await request.value
                    continue
                }
                guard let deadline = self?.deadline else { return }
                let remaining = monotonicNow().duration(to: deadline)
                if remaining > .zero {
                    do { try await sleep(remaining) }
                    catch { return }
                } else {
                    self?.beginCheck(manual: false)
                }
            }
        }
    }

    public func stop() {
        schedule?.cancel()
        schedule = nil
        if let request {
            request.cancel()
            predecessor = request
            self.request = nil
        }
    }

    public func checkNow() {
        beginCheck(manual: true)
    }

    public func install() {
        guard canInstall, request == nil, !isInstalling else { return }
        let release: UpdateCheck.Release
        switch result {
        case .available(let offered), .installFailed(let offered): release = offered
        default: return
        }
        result = .installing(release)
        installation = Task { [performInstall, relaunch] in
            do {
                try await performInstall(release)
                await relaunch()
            } catch {
                result = .installFailed(release)
            }
            installation = nil
        }
    }

    /// Cancels an install that hasn't swapped the app yet. After the swap this waits for the relaunch.
    public func finishBeforeQuit() async {
        installation?.cancel()
        await installation?.value
    }

    private var attemptKey: String { "Kinetic.updateAttempt.\(installed)" }

    private var persistedDelay: Duration {
        guard let lastAttempt = defaults.object(forKey: attemptKey) as? Date else { return .zero }
        let elapsed = now().timeIntervalSince(lastAttempt)
        guard elapsed.isFinite, elapsed >= 0 else { return .zero }
        return .seconds(max(0, Self.interval - elapsed))
    }

    private func beginCheck(manual: Bool) {
        guard schedule != nil, request == nil else { return }
        deadline = monotonicNow().advanced(by: .seconds(Self.interval))
        // After the deadline moves, so the schedule sleeps instead of spinning.
        if case .installing = result { return }
        defaults.set(now(), forKey: attemptKey)
        if manual { result = .idle }
        request = Task { [weak self, checker, installed, predecessor] in
            // A cancelled transport can still be draining when Settings reappears.
            await predecessor?.value
            guard !Task.isCancelled, self != nil else { return }
            do {
                let release = try await checker.check(installed: installed)
                guard !Task.isCancelled else { return }
                self?.result = release.map(Result.available) ?? .current
            } catch {
                guard !Task.isCancelled else { return }
                if manual { self?.result = .failed }
            }
            self?.request = nil
        }
        predecessor = nil
    }
}
