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
    private let actions = ActionRunner()
    private let tap: EventTap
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
        let snapshot = (try? repository.loadSnapshot()) ?? ConfigSnapshot()
        store = Store(initialState: AgentState(config: snapshot.config, history: snapshot.history))
        launchShowsMenuBarIcon = snapshot.config.showMenuBarIcon
        menuBar = launchShowsMenuBarIcon ? MenuBarModule() : nil
        tap = EventTap(actions: actions)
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
        tap.onStateChange = { [weak self] in
            Task { @MainActor in
                self?.observeStatus()
            }
        }
        deviceMonitor.onChange = { [weak self] devices in
            self?.store.send(.devicesChanged(devices))
        }

        observeMessages()
        refreshConfig()
        deviceMonitor.start()
        wakeMonitor.onWake = { [weak self] in
            self?.store.send(.reapplyRequested)
        }
        wakeMonitor.start()
        tap.start()
        store.send(.started)
        observeStatus()
        startStatusTimer()
    }

    private func quit() {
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
            // Reducer effects can replace this process when restoring icon visibility.
            if changed { AgentChannel.post(.configChanged) }
            store.send(.menuFinished(snapshot.config, history: snapshot.history))
        } catch {
            let snapshot = (try? repository.loadSnapshot(quarantineCorruption: false))
                ?? ConfigSnapshot(config: store.state.config, history: store.state.history)
            let message = error as? RecoveryError == .stale ? "Settings changed. Try again." : "Couldn’t save. Try again."
            store.send(.menuFinished(snapshot.config, history: snapshot.history, error: message))
        }
    }

    private func refreshConfig() {
        do {
            let snapshot = try repository.loadSnapshot()
            store.send(.configLoaded(snapshot.config, history: snapshot.history))
        } catch {
            guard store.state.menuError == nil else { return }
            store.send(.menuFinished(store.state.config, history: store.state.history, error: "Couldn’t read settings. Try again."))
        }
    }

    private func observeMessages() {
        observe(.configChanged) { controller, _ in
            controller.refreshConfig()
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
        SystemOpener.open(path: bundle.path) { [weak self] in
            guard let self else { return }
            do {
                if try repository.markReady(request, now: ProcessInfo.processInfo.systemUptime) {
                    AgentChannel.post(.statusChanged)
                }
            } catch {
                SystemBeep.play()
            }
        }
        let expiry = request.clickedAt + ProfileOpen.lifetime
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiry - ProcessInfo.processInfo.systemUptime)))
            try? self?.repository.revokeProfile(writer: request.writer, id: request.id)
        }
    }
}
