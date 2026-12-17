import AppKit
import KineticDomain
import KineticInfrastructure
import UniformTypeIdentifiers

/// Performs what the reducer asks for, and reports what happens as new intents.
@MainActor
final class SettingsEffectHandler {
    private unowned let store: SettingsStore
    private let repository: ConfigRepository
    private let agent = AgentService()

    private var observers: [NSObjectProtocol] = []
    private var pollTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var pollingTest: BindingTest?
    private var terminationReply: (() -> Void)?
    private var learnTask: Task<Void, Never>?
    private var profileTimeout: Task<Void, Never>?
    private var profileProof: (nonce: UUID, writer: UUID)?

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(store: SettingsStore, repository: ConfigRepository) {
        self.store = store
        self.repository = repository
    }

    func handle(_ effect: SettingsEffect) {
        switch effect {
        case .requestProfile:
            readProfile(.editor)
        case let .discardProfile(cutoff):
            if store.state.pendingProfile == nil { profileTimeout?.cancel() }
            try? repository.discardProfile(for: Bundle.main.bundleURL, through: cutoff)
        case .startObserving:
            startObserving()
        case .ensureAgentRunning:
            guard store.state.allowsAutomaticAgentStart else { return }
            agent.ensureRunning()
            reportAgentState()
        case let .persist(edit):
            persist(.edit(edit))
        case let .commit(change):
            persist(change)
        case let .setRegistered(isRegistered):
            if persist(.edit(.setAgentEnabled(isRegistered))) { setRegistered(isRegistered) }
        case .restartAgent:
            agent.restart()
        case let .repairAgent(mayRelaunch, mayRegister):
            repairAgent(mayRelaunch: mayRelaunch, mayRegister: mayRegister)
        case .openLoginItems:
            agent.openLoginItems()
        case let .requestPermission(permission):
            request(permission)
        case .bringAppForward:
            NSApp.activate()
        case .checkStatus:
            AgentChannel.post(.statusRequested)
        case .reapply:
            AgentChannel.post(.reapplyRequested)
        case let .beginButtonTest(test):
            beginTest(test)
        case let .confirmButtonTest(id):
            confirmTest(id)
        case let .cancelButtonTest(id):
            cancelTest(id)
        case let .finishButtonTest(id):
            finishTest(id)
        case .startLearning:
            startLearning()
        case .stopLearning:
            // Cancellation can settle synchronously and restart learning before this effect runs.
            if !store.state.isIdentifyingButtons { stopLearning() }
        case let .clearHighlight(generation):
            clearHighlight(generation: generation)
        case let .exportSettings(config):
            export(config)
        case .importSettings:
            importSettings()
        case .loadShortcutNames:
            loadShortcutNames()
        }
    }

    func deferTermination(reply: @escaping () -> Void) -> Bool {
        if terminationReply != nil { return true }
        guard let test = pollingTest, test.phase.canCancel else { return false }
        cancelTrackedTest()
        guard let current = pollingTest, current.id == test.id, current.phase.canCancel else { return false }
        terminationReply = reply
        return true
    }

    private func startObserving() {
        observe(.configChanged) { [weak self] _, _ in
            _ = self?.refreshConfig()
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.refreshConfig()
            }
        })
        observe(.statusChanged) { [weak self] _, _ in
            self?.receiveStatus()
        }
        observe(.agentQuitByUser) { [weak self] store, _ in
            store.send(.agentQuitByUser)
            self?.profileTimeout?.cancel()
            self?.profileProof = nil
        }
        observe(.buttonPressed) { store, payload in
            if store.state.isIdentifyingButtons, NSApp.isActive,
               let payload, let button = Int(payload), (2..<Int.max).contains(button) {
                store.send(.buttonPressed(button))
            }
        }

        observe(.bindingTestChanged) { [weak self] _, payload in
            if let payload, let id = UUID(uuidString: payload) { self?.readTest(id) }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelTrackedTest()
                self?.stopLearning()
            }
        })

        refreshConfig()
        reportAgentState()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.reportAgentState()
                if self?.store.state.configAvailable == false { self?.refreshConfig() }
            }
        }
    }

    private func observe(_ message: AgentMessage, handler: @escaping @MainActor (SettingsStore, String?) -> Void) {
        let store = store
        observers.append(
            AgentChannel.observe(message) { payload in
                handler(store, payload)
            }
        )
    }

    private func reportAgentState() {
        let running = agent.isRunning
        store.send(.agentObserved(isRunning: running, registration: agent.registration))
        if running {
            discoverProfile()
            if store.state.pendingProfile == nil { readProfile(.refresh) }
        } else {
            profileTimeout?.cancel()
            profileProof = nil
        }
    }

    private func discoverProfile() {
        let now = uptime
        guard let request = repository.readyProfile(for: Bundle.main.bundleURL, now: now),
              request.clickedAt > store.state.profileClickCutoff else { return }
        readProfile(.menu(request), deadline: min(now + 1, request.clickedAt + ProfileOpen.lifetime))
    }

    private func readProfile(_ purpose: ProfilePurpose, deadline: TimeInterval? = nil) {
        let now = uptime
        let deadline = deadline ?? now + 1
        guard now < deadline else { return }
        let id = UUID()
        store.send(.beginProfile(id, purpose: purpose, deadline: deadline))
        guard store.state.pendingProfile?.id == id else { return }
        profileTimeout?.cancel()
        profileTimeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(deadline - now))
                guard let self, let pending = store.state.pendingProfile, pending.id == id else { return }
                retireProfile(pending)
                profileProof = nil
            } catch {}
        }
        AgentChannel.post(.statusRequested, payload: id.uuidString)
    }

    private func receiveStatus() {
        discoverProfile()
        var status = repository.loadStatus()
        var writer = repository.hasLiveProfileWriter(status) ? status.writer : nil
        if let replyingWriter = writer, let pending = store.state.pendingProfile, status.requestID == pending.id {
            let now = uptime
            guard now < pending.deadline else {
                retireProfile(pending)
                profileProof = nil
                return
            }
            profileProof = (pending.id, replyingWriter)
            if pending.purpose == .refresh {
                profileTimeout?.cancel()
                if refreshConfig() {
                    store.send(.confirmProfile(pending.id, status, now: now))
                } else {
                    retireProfile(pending)
                    profileProof = nil
                }
                return
            }
            let request: ProfileOpen?
            if case let .menu(click) = pending.purpose { request = click } else { request = nil }
            if !store.state.isOnboardingPresented,
               request.map({ $0.clickedAt > store.state.profileClickCutoff }) ?? true,
               let (snapshot, confirmed) = try? repository.takeProfile(request, for: Bundle.main.bundleURL,
                                                                     nonce: pending.id, deadline: pending.deadline, now: uptime) {
                profileTimeout?.cancel()
                store.send(.configLoaded(snapshot.config, history: snapshot.history))
                store.send(.confirmProfile(pending.id, confirmed, now: now))
                return
            }
            retireProfile(pending)
            status = repository.loadStatus()
            writer = repository.hasLiveProfileWriter(status) ? status.writer : nil
        }
        if writer == nil || writer != profileProof?.writer { profileProof = nil }
        if !refreshConfig() { profileProof = nil }
        store.send(.statusLoaded(status, live: profileProof != nil && status.requestID == profileProof?.nonce))
    }

    private func retireProfile(_ pending: PendingProfile) {
        profileTimeout?.cancel()
        store.send(.expireProfile(pending.id))
        if case let .menu(request) = pending.purpose {
            try? repository.revokeProfile(writer: request.writer, id: request.id)
        }
    }

    @discardableResult
    private func refreshConfig() -> Bool {
        do {
            let snapshot = try repository.loadSnapshot()
            store.send(.configLoaded(snapshot.config, history: snapshot.history))
            return true
        } catch {
            store.send(.configReadFailed("Kinetic couldn't read your settings: \(error.localizedDescription)"))
            return false
        }
    }

    @discardableResult
    private func persist(_ change: ConfigChange) -> Bool {
        do {
            let (snapshot, changed) = try repository.commit(change)
            store.send(.committed(snapshot, change: change))
            if changed { AgentChannel.post(.configChanged) }
            return true
        } catch {
            if let snapshot = try? repository.loadSnapshot() {
                store.send(.configLoaded(snapshot.config, history: snapshot.history))
            } else {
                store.send(.configReadFailed(nil))
            }
            let message = error as? RecoveryError == .stale
                ? "Settings changed. Review them and try again."
                : "Kinetic couldn't save your settings: \(error.localizedDescription)"
            store.send(.failed(message))
            return false
        }
    }

    private func setRegistered(_ isRegistered: Bool) {
        do {
            try agent.setRegistered(isRegistered)
            reportAgentState()
        } catch {
            reportAgentState() // the rollback reads the fresh registration
            store.send(.registrationFailed("Couldn't change Kinetic Agent: \(error.localizedDescription)"))
        }
    }

    private func canRepairAgent() -> Bool {
        store.state.allowsAutomaticAgentStart && refreshConfig() && store.state.allowsAutomaticAgentStart
    }

    private func repairAgent(mayRelaunch: Bool, mayRegister: Bool) {
        guard canRepairAgent() else {
            store.send(.repairFinished(didRegister: false))
            return
        }
        if mayRelaunch && agent.relaunchAppIfAllowed(onFailure: { [store] in store.send(.repairFinished(didRegister: false)) }) {
            return
        }
        guard mayRegister else {
            store.send(.repairFinished(didRegister: false))
            return
        }
        Task {
            let didRegister = await agent.registerAgain(ifAllowed: canRepairAgent)
            store.send(.repairFinished(didRegister: didRegister))
            if didRegister { reportAgentState() }
        }
    }

    private func request(_ permission: Permission) {
        AgentChannel.post(.permissionRequested, payload: permission.rawValue)
        let pane = switch permission {
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func beginTest(_ test: BindingTest) {
        guard terminationReply == nil, store.state.buttonTest == test,
              (try? repository.beginTest(test, expected: store.state.config)) == true else {
            store.send(.testUnavailable(test.id, missingResult: false))
            return
        }
        testTask?.cancel()
        pollingTest = test
        wakeTest(test.id)
        testTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                self?.pollTest(test.id)
            }
        }
    }

    private func readTest(_ id: UUID) {
        guard pollingTest?.id == id, let update = try? repository.readTest(id),
              store.state.acceptsButtonTestUpdate(update) else { return }
        pollingTest = update
        store.send(.testChanged(update))
        if !update.phase.isSettled && !update.phase.canCancel { allowTermination() }
    }

    private func pollTest(_ id: UUID) {
        if store.state.buttonTestCancellationID == id { cancelTest(id) }
        readTest(id)
        guard let test = pollingTest, test.id == id else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if store.state.shouldTimeOutButtonTest(test, now: now) {
            store.send(.testUnavailable(id))
            return
        }
        if store.state.shouldWakeButtonTest(test) { wakeTest(id) }
        else if test.phase == .ready { confirmTest(id) }
    }

    private func confirmTest(_ id: UUID) {
        let state = store.state
        guard state.buttonTestCancellationID != id, pollingTest?.id == id,
              let ready = state.buttonTest, ready.id == id, ready.phase == .ready,
              state.status.writer == ready.writer, state.selectedMouseKey == ready.mouse,
              ready.assignment(in: state.config) == state.buttonTestAction,
              (try? repository.advanceTest(ready, to: .confirmed)) == true else { return }
        var confirmed = ready
        confirmed.phase = .confirmed
        pollingTest = confirmed
        store.send(.testChanged(confirmed))
        wakeTest(id)
    }

    private func cancelTrackedTest() {
        guard let id = pollingTest?.id else { return }
        if store.state.buttonTest?.id == id { store.send(.cancelButtonTest) }
        else { cancelTest(id) }
    }

    private func cancelTest(_ id: UUID) {
        guard let tracked = pollingTest, tracked.id == id, tracked.phase.canCancel else { return }
        if let cancelled = try? repository.requestCancellation(id, writer: tracked.writer),
           store.state.acceptsButtonTestUpdate(cancelled) {
            pollingTest = cancelled
            wakeTest(id)
            store.send(.testChanged(cancelled))
            if !cancelled.phase.isSettled && !cancelled.phase.canCancel { allowTermination() }
        }
    }

    private func finishTest(_ id: UUID) {
        guard let test = pollingTest, test.id == id else { return }
        pollingTest = nil
        testTask?.cancel()
        testTask = nil
        try? repository.removeTest(id, writer: test.writer)
        allowTermination()
    }

    private func allowTermination() {
        let reply = terminationReply
        terminationReply = nil
        reply?()
    }

    private func wakeTest(_ id: UUID) {
        AgentChannel.post(.bindingTestChanged, payload: id.uuidString)
    }

    /// Learn mode expires unless renewed, so a crash here can never leave the mouse's side buttons dead.
    private func startLearning() {
        learnTask?.cancel()
        learnTask = Task {
            var isRenewing = false
            while !Task.isCancelled {
                if NSApp.isActive && store.state.isIdentifyingButtons {
                    AgentChannel.post(.learnRenew)
                    isRenewing = true
                } else if isRenewing {
                    AgentChannel.post(.learnStop)
                    isRenewing = false
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func stopLearning() {
        learnTask?.cancel()
        learnTask = nil
        AgentChannel.post(.learnStop)
    }

    private func clearHighlight(generation: Int) {
        let store = store
        Task {
            try? await Task.sleep(for: .seconds(2))
            store.send(.highlightExpired(generation: generation))
        }
    }

    private func export(_ config: KineticConfig) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Kinetic Settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConfigRepository.exportData(config).write(to: url)
        } catch {
            store.send(.failed("Export failed: \(error.localizedDescription)"))
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard store.state.configAvailable else {
            refreshConfig()
            return
        }
        let expected = store.state.snapshot
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            store.send(.imported(try ConfigRepository.importConfig(from: Data(contentsOf: url)), expected: expected))
        } catch let error as ConfigImportError {
            store.send(.failed(error.localizedDescription))
        } catch {
            store.send(.failed(ConfigImportError.notKineticSettings.localizedDescription))
        }
    }

    private func loadShortcutNames() {
        let store = store
        Task.detached {
            let names = Self.readShortcutNames()
            await store.send(.shortcutNamesLoaded(names))
        }
    }

    private nonisolated static func readShortcutNames() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
