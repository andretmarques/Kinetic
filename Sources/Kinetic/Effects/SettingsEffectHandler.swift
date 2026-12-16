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
    private var learnTask: Task<Void, Never>?
    private var profileTimeout: Task<Void, Never>?
    private var needsStartupRead = true

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(store: SettingsStore, repository: ConfigRepository) {
        self.store = store
        self.repository = repository
    }

    func handle(_ effect: SettingsEffect) {
        switch effect {
        case .requestProfile:
            readProfile(.editor)
        case .startObserving:
            startObserving()
        case .ensureAgentRunning:
            agent.ensureRunning()
            reportAgentState()
        case let .persist(edit):
            persist(edit)
        case let .setRegistered(isRegistered):
            setRegistered(isRegistered)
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
        case .startLearning:
            startLearning()
        case .stopLearning:
            stopLearning()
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

    private func startObserving() {
        observe(.configChanged) { [weak self] store, _ in
            guard let self else { return }
            let config = repository.loadConfig()
            let changed = config != store.state.config
            store.send(.configLoaded(config))
            if changed { refreshProfile(afterChange: true) }
        }
        observe(.statusChanged) { [weak self] store, _ in
            guard let self else { return }
            let status = repository.loadStatus()
            let changed = status != store.state.status
            store.send(.statusLoaded(status))
            if changed { refreshProfile(afterChange: true) }
        }
        observe(.agentQuitByUser) { [weak self] store, _ in
            guard let self else { return }
            store.send(.cancelProfile(now: uptime))
            store.send(.agentQuitByUser)
            profileTimeout?.cancel()
        }
        observe(.profileOpened) { [weak self] _, payload in
            self?.receiveProfileOpen(payload)
        }
        observe(.profileCancelled) { store, payload in
            guard let generation = AgentChannel.decode(UUID.self, from: payload) else { return }
            store.send(.profileCancelled(generation))
        }
        observe(.profileConfirmed) { [weak self] _, payload in
            self?.receiveProfileConfirmation(payload)
        }
        observe(.buttonPressed) { store, payload in
            if let payload, let button = Int(payload) {
                store.send(.buttonPressed(button))
            }
        }

        store.send(.statusLoaded(repository.loadStatus()))
        reportAgentState()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.reportAgentState()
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
            refreshProfile()
        } else {
            profileTimeout?.cancel()
        }
    }

    private func refreshProfile(afterChange: Bool = false) {
        if let pending = store.state.pendingProfile {
            if afterChange { readProfile(pending.purpose, deadline: pending.deadline) }
            return
        }
        readProfile(.refresh)
    }

    private func readProfile(_ purpose: ProfilePurpose, deadline: TimeInterval? = nil) {
        let now = uptime
        let deadline = deadline ?? now + 1
        guard now < deadline else { return }
        let id = UUID()
        store.send(.beginProfile(id, purpose: purpose, deadline: deadline))
        guard store.state.pendingProfile?.id == id else { return }
        let read = ProfileRead(id: id, generation: purpose.generation, startup: needsStartupRead)
        needsStartupRead = false
        profileTimeout?.cancel()
        profileTimeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(deadline - now))
                self?.store.send(.expireProfile(id))
            } catch {}
        }
        AgentChannel.post(.profileRequested, payload: AgentChannel.encode(read))
    }

    private func receiveProfileOpen(_ payload: String?) {
        let now = uptime
        guard let request = AgentChannel.decode(ProfileOpen.self, from: payload),
              request.clickedAt > store.state.profileClickCutoff,
              request.isValid(for: Bundle.main.bundleURL, now: now),
              request.isReady(in: repository.directory) else { return }
        if !store.state.agentRunning {
            guard agent.isRunning else { return }
            store.send(.agentObserved(isRunning: true, registration: agent.registration))
        }
        readProfile(.menu(generation: request.id, clickedAt: request.clickedAt),
                    deadline: min(now + 1, request.clickedAt + ProfileOpen.lifetime))
    }

    private func receiveProfileConfirmation(_ payload: String?) {
        guard let reply = AgentChannel.decode(ProfileConfirmation.self, from: payload),
              let pending = store.state.pendingProfile, pending.id == reply.id,
              uptime < pending.deadline, agent.isRunning else { return }
        let config = repository.loadConfig()
        let status = repository.loadStatus()
        let configChanged = config != store.state.config
        let statusChanged = status != store.state.status
        store.send(.configLoaded(config))
        store.send(.statusLoaded(status))
        let matches = AgentChannel.digest(status) == reply.digest
        if configChanged || (statusChanged && !matches) {
            readProfile(pending.purpose, deadline: pending.deadline)
            return
        }
        guard matches else {
            store.send(.expireProfile(reply.id))
            return
        }
        let now = uptime
        guard store.state.pendingProfile == pending, now < pending.deadline else { return }
        if let generation = pending.purpose.generation,
           store.state.confirmedProfile(from: status).key != nil,
           !store.state.isOnboardingPresented,
           !ProfileOpen.consume(generation, in: repository.directory) {
            store.send(.profileCancelled(generation))
            return
        }
        profileTimeout?.cancel()
        store.send(.confirmProfile(reply.id, status, now: now))
    }

    private func persist(_ edit: ConfigEdit) {
        do {
            let config = try repository.update(edit)
            AgentChannel.post(.configChanged)
            store.send(.configLoaded(config))
            refreshProfile(afterChange: true)
        } catch {
            store.send(.failed("Kinetic couldn't save your settings: \(error.localizedDescription)"))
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

    private func repairAgent(mayRelaunch: Bool, mayRegister: Bool) {
        if mayRelaunch && agent.relaunchAppIfAllowed(onFailure: { [store] in store.send(.repairFinished(didRegister: false)) }) {
            return
        }
        guard mayRegister else {
            store.send(.repairFinished(didRegister: false))
            return
        }
        Task {
            await agent.registerAgain()
            store.send(.repairFinished(didRegister: true))
            reportAgentState()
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

    /// Learn mode expires unless renewed, so a crash here can never leave the mouse's side buttons dead.
    private func startLearning() {
        learnTask?.cancel()
        learnTask = Task {
            var isRenewing = false
            while !Task.isCancelled {
                if NSApp.isActive {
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            store.send(.imported(try ConfigRepository.importConfig(from: Data(contentsOf: url))))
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
