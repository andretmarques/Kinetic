import ApplicationServices
import Carbon.HIToolbox
import Foundation
import KineticDomain
import KineticInfrastructure

/// Connects the agent's store to the system: observations become intents, effects become system calls.
@MainActor
final class AgentController {
    private static let statusCheckInterval: TimeInterval = 10
    private static let reapplyDelay: TimeInterval = 1
    private static let replacementTimeout: TimeInterval = 3

    private let repository = ConfigRepository()
    private let store: Store<AgentReducer>
    private let tap: EventTap
    private let actions: ActionRunner
    private var activeTest: UUID?
    private var testPoll: Task<Void, Never>?
    private let deviceMonitor = DeviceMonitor()
    private let pointer: PointerApplier
    private let keyMapper: KeyMapper
    private let wakeMonitor = WakeMonitor()
    private let launchShowsMenuBarIcon: Bool
    private let menuBar: MenuBarModule?
    private var removalCheck = AppRemovalCheck()

    private var observers: [NSObjectProtocol] = []
    private var statusTimer: Timer?
    private let profileWriter = UUID()
    private var answeredProfile: UUID?
    private var terminationSource: DispatchSourceSignal?

    init() {
        let snapshot = (try? repository.loadSnapshot(quarantineCorruption: true)) ?? ConfigSnapshot()
        let store = Store<AgentReducer>(initialState: AgentState(config: snapshot.config, history: snapshot.history))
        self.store = store
        launchShowsMenuBarIcon = snapshot.config.showMenuBarIcon
        menuBar = launchShowsMenuBarIcon ? MenuBarModule() : nil
        let actions = ActionRunner()
        self.actions = actions
        tap = EventTap(recordTestClaim: { [repository] test, route in
            repository.recordClaim(test, route: route)
        }) { action, location in
            actions.runBinding(action, at: location, report: { store.send(.actionFailureChanged($0)) })
        }
        pointer = PointerApplier(directory: repository.directory)
        keyMapper = KeyMapper(directory: repository.directory)
    }

    /// Never returns: the main thread goes to AppKit if the menu bar is loaded, or a plain run loop if not.
    func run() {
        store.effectHandler = { [weak self] effect in
            self?.handle(effect)
        }
        quitNormallyOnSIGTERM()
        observeAppRemoval()
        replaceOtherInstances()
        start()
        if let menuBar {
            menuBar.run()
        } else {
            RunLoop.main.run()
        }
    }

    private func start() {
        menuBar?.start { [weak self] command in
            self?.store.send(.menu(command))
        }
        tap.onTestClaim = { [weak self] id, command, point in
            self?.claimTest(id, command: command, point: point)
        }
        tap.onStateChange = { [weak self] in
            Task { @MainActor in
                self?.observeStatus()
                if let self, let id = self.activeTest { self.reconcileTest(id) }
            }
        }
        deviceMonitor.onChange = { [weak self] devices in
            guard let self else { return }
            guard devices == store.state.devices else {
                store.send(.devicesChanged(devices))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.reapplyDelay) { [weak self] in
                guard let self else { return }
                keyMapper.refresh(store.state)
            }
        }

        observeMessages()
        refreshConfig()
        deviceMonitor.start()
        wakeMonitor.onWake = { [weak self] in
            self?.cancelActiveTest()
            self?.store.send(.reapplyRequested)
        }
        wakeMonitor.start()
        tap.start()
        store.send(.started)
        observeStatus()
        startStatusTimer()
    }

    private func quit() {
        cancelActiveTest()
        _ = revokeProfileOpen()
        pointer.restore()
        keyMapper.restore()
        exit(EXIT_SUCCESS)
    }

    /// launchd only restarts the agent after a crash, so the normal exit this leads to stops it for good.
    private func observeAppRemoval() {
        if removalCheck.isAppRemoved {
            store.send(.appRemoved)
        }
    }

    /// Replacing the app can look like a removal for one sample, so the timer waits for a second.
    private func confirmAppRemoval() {
        if removalCheck.isConfirmedRemoved() {
            store.send(.appRemoved)
        }
    }

    /// launchd stops the agent with SIGTERM, and settings only get restored on a normal quit.
    private func quitNormallyOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.quit()
            }
        }
        source.resume()
        terminationSource = source
    }

    /// Two agents would mean two event taps, applying every remap twice. System Settings can start a
    /// second one through "Quit & Reopen". The newest wins, once the old one has restored settings.
    private func replaceOtherInstances() {
        let others = RunningProcesses.identifiers(named: KineticIdentifiers.agentExecutable).filter { $0 != getpid() }
        guard !others.isEmpty else { return }

        others.forEach { kill($0, SIGTERM) }
        let deadline = Date.now.addingTimeInterval(Self.replacementTimeout)
        while others.contains(where: { kill($0, 0) == 0 }) && Date.now < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        others.filter { kill($0, 0) == 0 }.forEach { kill($0, SIGKILL) }
    }

    private var needsRelaunch: Bool {
        store.state.config.showMenuBarIcon != launchShowsMenuBarIcon
    }

    /// AppKit can't be unloaded, and the icon setting decides whether it gets loaded at all,
    /// so changing it starts this same process over.
    private func relaunch() {
        guard needsRelaunch else { return }
        cancelActiveTest()
        // execv preserves the PID. Retire the last reply before Settings can mistake it for the new agent's.
        guard (try? repository.retireStatus(store.state.status, forMenuBarIcon: store.state.config.showMenuBarIcon)) == true else { return }
        AgentChannel.post(.statusChanged)
        _ = revokeProfileOpen()
        if let path = Bundle.main.executablePath {
            var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
            execv(path, &arguments)
        }
        exit(EXIT_FAILURE)
    }

    private func handle(_ effect: AgentEffect) {
        switch effect {
        case let .applySettings(config, keyboards, rules, force):
            pointer.apply(config: config, force: force)
            keyMapper.apply(config: config, keyboards: keyboards, force: force)
            tap.update(rules: rules)
        case .scheduleReapply:
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.reapplyDelay) { [weak self] in
                MainActor.assumeIsolated {
                    self?.store.send(.reapplyRequested)
                }
            }
        case let .publish(status):
            publish(status)
        case let .persist(edit):
            persist(edit)
        case .renderMenu:
            menuBar?.render(MenuBarModel(state: store.state))
        case let .requestPermission(permission):
            request(permission)
            observeStatus()
        case .openSettings:
            openSettingsApp()
        case .openProfile:
            openSettingsApp(showProfile: true)
        case .relaunch:
            relaunch()
            store.send(.relaunchDeferred)
        case .stop:
            quit()
        case .quit:
            AgentChannel.post(.agentQuitByUser)
            quit()
        }
    }

    private func persist(_ change: ConfigChange) {
        do {
            let (snapshot, changed) = try repository.commit(change)
            if let activeTest { reconcileTest(activeTest) }
            // Reducer effects can replace this process when restoring icon visibility.
            if changed { AgentChannel.post(.configChanged) }
            store.send(.menuFinished(snapshot))
        } catch {
            let snapshot = try? repository.loadSnapshot()
            let message = error as? RecoveryError == .stale ? "Settings changed. Try again." : "Couldn’t save. Try again."
            store.send(.menuFinished(snapshot, error: message))
        }
    }

    private func refreshConfig() {
        do {
            let snapshot = try repository.loadSnapshot()
            store.send(.configLoaded(snapshot.config, history: snapshot.history))
        } catch {
            store.send(.configReadFailed("Couldn’t read settings. Try again."))
        }
    }

    private func observeMessages() {
        observe(.configChanged) { controller, _ in
            if let id = controller.activeTest { controller.reconcileTest(id) }
            controller.refreshConfig()
        }
        observe(.bindingTestChanged) { controller, payload in
            if let payload, let id = UUID(uuidString: payload) { controller.reconcileTest(id) }
        }
        observe(.reapplyRequested) { controller, _ in
            controller.store.send(.reapplyRequested)
        }
        observe(.statusRequested) { controller, payload in
            controller.refreshConfig()
            guard let payload else {
                controller.observeStatus()
                return
            }
            guard let nonce = UUID(uuidString: payload) else { return }
            controller.observeStatus()
            controller.publish(controller.store.state.status, answering: nonce)
        }
        observe(.permissionRequested) { controller, payload in
            if let payload, let permission = Permission(rawValue: payload) {
                controller.store.send(.permissionRequested(permission))
            }
        }
        observe(.learnRenew) { controller, _ in
            controller.tap.renewLearnMode()
        }
        observe(.learnStop) { controller, _ in
            controller.tap.stopLearnMode()
        }
    }

    private var testTapUsable: Bool { tap.isActive && AXIsProcessTrusted() }

    private func reconcileTest(_ id: UUID) {
        guard activeTest == nil || activeTest == id else { return }
        guard let test = try? repository.readTest(id), test.writer == profileWriter else {
            if activeTest == id, tap.retireTest(id) { stopTrackingTest(id) }
            return
        }
        if test.phase.isSettled {
            stopTrackingTest(id)
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        switch test.phase {
        case .requested:
            guard testTapUsable, now < test.deadline else {
                _ = advanceTest(test, to: .unavailable)
                return
            }
            if advanceTest(test, to: .ready) { trackTest(id) }
        case .ready:
            if activeTest == id, now >= test.deadline || !testTapUsable {
                settleTest(test, as: .unavailable)
            }
        case .confirmed:
            guard activeTest == id, now < test.deadline, testTapUsable else {
                settleTest(test, as: .unavailable)
                return
            }
            if let action = try? repository.takeTest(test, tapUsable: { testTapUsable }, install: tap.installTest) {
                notifyTest(id)
                if action.category != .mouse { runTest(id, command: .run(action), point: nil) }
            } else if let current = try? repository.readTest(id) {
                settleTest(current, as: .unavailable)
            }
        case .armed, .cancelling:
            Self.reconcileArm(test, activeTest: activeTest, now: now, tap: tap,
                              usable: testTapUsable, settle: settleTest(_:as:))
        case .running:
            if activeTest == id, now >= test.deadline { stopTrackingTest(id) }
        default:
            break
        }
    }

    static func reconcileArm(
        _ test: BindingTest, activeTest: UUID?, now: UInt64, tap: EventTap,
        usable: @autoclosure () -> Bool, settle: (BindingTest, BindingTest.Phase) -> Void
    ) {
        let id = test.id
        // A failed read can retire the arm before Settings retries cancellation.
        if activeTest != id {
            guard activeTest == nil, case .cancelling = test.phase else { return }
        }
        let phase: BindingTest.Phase
        if now >= test.deadline { phase = .expired }
        else if case .cancelling = test.phase { phase = .cancelled }
        else if !usable() || !tap.hasPendingTest(id) { phase = .unavailable }
        else { return }
        if tap.retireTest(id) { settle(test, phase) }
    }

    private func trackTest(_ id: UUID) {
        activeTest = id
        testPoll?.cancel()
        testPoll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                self?.reconcileTest(id)
            }
        }
    }

    private func stopTrackingTest(_ id: UUID) {
        guard activeTest == id else { return }
        tap.finishTest(id)
        activeTest = nil
        testPoll?.cancel()
        testPoll = nil
    }

    private func cancelActiveTest() {
        guard let id = activeTest else { return }
        guard let test = try? repository.readTest(id) else {
            if tap.retireTest(id) { stopTrackingTest(id) }
            return
        }
        switch test.phase {
        case .requested, .ready, .confirmed, .armed, .cancelling:
            if tap.retireTest(id) { settleTest(test, as: .unavailable) }
        default:
            break
        }
    }

    private func advanceTest(_ test: BindingTest, to phase: BindingTest.Phase) -> Bool {
        guard (try? repository.advanceTest(test, to: phase)) == true else { return false }
        notifyTest(test.id)
        return true
    }

    private func settleTest(_ test: BindingTest, as phase: BindingTest.Phase) {
        if test.phase.isSettled { notifyTest(test.id) }
        else if !advanceTest(test, to: phase) { return }
        stopTrackingTest(test.id)
    }

    private func notifyTest(_ id: UUID) {
        AgentChannel.post(.bindingTestChanged, payload: id.uuidString)
    }

    private func claimTest(_ id: UUID, command: InputCommand?, point: CGPoint) {
        guard activeTest == id else { return }
        notifyTest(id)
        tap.finishTest(id)
        runTest(id, command: command, point: point)
    }

    private func runTest(_ id: UUID, command: InputCommand?, point: CGPoint?) {
        Self.dispatchTest(command, at: point, runner: actions) { [weak self] result in
            guard let self, activeTest == id, let current = try? repository.readTest(id),
                  case .running = current.phase else { return }
            settleTest(current, as: result)
        }
    }

    static func dispatchTest(
        _ command: InputCommand?, at point: CGPoint?, runner: ActionRunner,
        completion: @escaping @MainActor @Sendable (BindingTest.Phase) -> Void
    ) {
        if case let .run(action) = command {
            runner.run(action, at: point) { completion(BindingTest.Phase(outcome: $0)) }
        } else {
            completion(.sent)
        }
    }

    private func observe(_ message: AgentMessage, handler: @escaping @MainActor (AgentController, String?) -> Void) {
        observers.append(
            AgentChannel.observe(message) { [weak self] payload in
                if let self {
                    handler(self, payload)
                }
            }
        )
    }

    private func startStatusTimer() {
        let timer = Timer(timeInterval: Self.statusCheckInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.confirmAppRemoval()
                self?.relaunch()
                self?.tap.reviveIfDisabled()
                self?.observeStatus()
            }
        }
        timer.tolerance = Self.statusCheckInterval / 2
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    private func observeStatus() {
        store.send(
            .statusObserved(
                accessibility: AXIsProcessTrusted(),
                inputMonitoring: CGPreflightListenEventAccess(),
                tapActive: tap.isActive,
                fnLocked: tap.isLocked,
                secureInputOn: IsSecureEventInputEnabled()
            )
        )
    }

    private func request(_ permission: Permission) {
        switch permission {
        case .accessibility:
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .inputMonitoring:
            CGRequestListenEventAccess()
        }
    }

    private func publish(_ status: AgentStatus, answering nonce: UUID? = nil) {
        var stamped = status
        stamped.writer = profileWriter
        stamped.writerPID = getpid()
        stamped.requestID = nonce ?? answeredProfile
        guard (try? repository.saveStatus(stamped)) != nil else { return }
        answeredProfile = stamped.requestID
        AgentChannel.post(.statusChanged)
    }

    private var enclosingApp: URL {
        Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func revokeProfileOpen() -> Bool {
        do {
            try repository.revokeProfile(writer: profileWriter)
            return true
        } catch {
            SystemBeep.play()
            return false
        }
    }

    private func openSettingsApp(showProfile: Bool = false) {
        let bundle = enclosingApp
        guard showProfile else {
            if revokeProfileOpen() { SystemOpener.open(path: bundle.path) }
            return
        }
        let request: ProfileOpen
        do {
            request = try repository.beginProfile(for: bundle, writer: profileWriter, now: ProcessInfo.processInfo.systemUptime)
        } catch {
            SystemBeep.play()
            return
        }
        SystemOpener.open(path: bundle.path, onSuccess: { [weak self] in
            guard let self else { return }
            do {
                if try repository.markReady(request, now: ProcessInfo.processInfo.systemUptime) {
                    AgentChannel.post(.statusChanged)
                }
            } catch {
                SystemBeep.play()
            }
        })
        let expiry = request.clickedAt + ProfileOpen.lifetime
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiry - ProcessInfo.processInfo.systemUptime)))
            try? self?.repository.revokeProfile(writer: request.writer, id: request.id)
        }
    }
}
