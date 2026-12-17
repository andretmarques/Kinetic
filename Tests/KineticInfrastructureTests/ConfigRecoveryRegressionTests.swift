import Foundation
import KineticDomain
import Testing
import KineticInfrastructure

extension KineticConfig {
    static var recoveredDefaults: Self {
        var config = KineticConfig()
        config.agentEnabled = false
        return config
    }
}

@Suite struct ConfigRecoveryRegressionTests {
    private func makeRepository() -> ConfigRepository {
        ConfigRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func unavailableSettingsCannotStartOrRepairAgent() throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let unsupported = Data(#"{"version":99,"agentEnabled":false}"#.utf8)
        try unsupported.write(to: file)
        let loaded = try? repository.loadSnapshot()
        #expect(loaded == nil)
        let fallback = loaded ?? ConfigSnapshot()
        var state = SettingsState(config: fallback.config, status: AgentStatus(),
                                  history: fallback.history, configAvailable: loaded != nil)

        #expect(state.config.agentEnabled)
        #expect(SettingsReducer.reduce(&state, .started) == [.startObserving, .loadShortcutNames])
        for registration in [AgentRegistration.notRegistered, .enabled] {
            for _ in 0..<4 {
                #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: registration)).isEmpty)
            }
        }
        #expect(try Data(contentsOf: file) == unsupported)

        try ConfigRepository.exportData(KineticConfig()).write(to: file)
        let saved = try repository.commit(.edit(.setPaused(true))).snapshot
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered))
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history)) == [.ensureAgentRunning])
        #expect(state.configAvailable)
        #expect(SettingsReducer.reduce(&state, .started).contains(.ensureAgentRunning))
        for _ in 0..<2 {
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled)).isEmpty)
        }
        #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled)) ==
                [.repairAgent(mayRelaunch: false, mayRegister: true)])
        _ = SettingsReducer.reduce(&state, .repairFinished(didRegister: false))

        try unsupported.write(to: file)
        #expect(throws: ConfigImportError.self) { try repository.loadSnapshot() }
        _ = SettingsReducer.reduce(&state, .failed("Save failed"))
        _ = SettingsReducer.reduce(&state, .configReadFailed("Read failed"))
        #expect(!state.configAvailable)
        #expect(state.snapshot == saved)
        #expect(state.alertMessage == "Save failed")
        for _ in 0..<4 {
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled)).isEmpty)
        }

        _ = SettingsReducer.reduce(&state, .agentQuitByUser)
        _ = SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history))
        #expect(state.configAvailable)
        #expect(!SettingsReducer.reduce(&state, .started).contains(.ensureAgentRunning))
        for _ in 0..<4 {
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled)).isEmpty)
        }
    }

    @Test func firstReadableEditStartsUnregisteredAgentOnce() throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let unsupported = Data(#"{"version":99,"agentEnabled":false}"#.utf8)
        try unsupported.write(to: file)
        var state = SettingsState(config: KineticConfig(), status: AgentStatus(), configAvailable: false)
        let change = ConfigChange.edit(.setPaused(true))
        #expect(throws: ConfigImportError.self) { try repository.commit(change) }
        #expect(try Data(contentsOf: file) == unsupported)
        for _ in 0..<4 {
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered)).isEmpty)
        }
        #expect(!state.configAvailable)

        try ConfigRepository.exportData(KineticConfig()).write(to: file)
        let saved = try repository.commit(change).snapshot
        #expect(SettingsReducer.reduce(&state, .committed(saved, change: change)) == [.ensureAgentRunning])
        #expect(state.configAvailable)
        #expect(state.snapshot == saved)
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history)).isEmpty)
        let resume = ConfigChange.edit(.setPaused(false))
        let next = try repository.commit(resume).snapshot
        #expect(SettingsReducer.reduce(&state, .committed(next, change: resume)).isEmpty)
        for _ in 0..<4 {
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered)).isEmpty)
        }
    }

    private func checkExplicitEnable(_ repository: ConfigRepository, damaged: Data) throws {
        let saved = try repository.loadSnapshot()
        var state = SettingsState(config: saved.config, status: AgentStatus(), history: saved.history)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered))
        #expect(SettingsReducer.reduce(&state, .setAgentEnabled(true)) == [.setRegistered(true)])
        let change = ConfigChange.edit(.setAgentEnabled(true))
        let result = try repository.commit(change)
        #expect(result.changed)
        let enabled = result.snapshot
        #expect(SettingsReducer.reduce(&state, .committed(enabled, change: change)).isEmpty)
        #expect(SettingsReducer.reduce(&state, .configLoaded(enabled.config, history: enabled.history)).isEmpty)
        let reopened = ConfigRepository(directory: repository.directory)
        #expect(try reopened.loadSnapshot().config.agentEnabled)
        #expect(try Data(contentsOf: repository.directory.appendingPathComponent("config.corrupt.json")) == damaged)
    }

    @Test(arguments: [false, true]) func corruptEditKeepsLoginOff(running: Bool) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        let prior = try repository.commit(.edit(.setAgentEnabled(false))).snapshot
        var state = SettingsState(config: prior.config, status: AgentStatus(), history: prior.history)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered))
        let damaged = Data("{".utf8)
        try damaged.write(to: file)
        #expect(throws: DecodingError.self) { try repository.loadSnapshot() }
        #expect(try Data(contentsOf: file) == damaged)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        _ = SettingsReducer.reduce(&state, .configReadFailed(nil))
        #expect(!state.configAvailable)

        let poll = SettingsIntent.agentObserved(isRunning: running, registration: running ? .enabled : .notRegistered)
        #expect(SettingsReducer.reduce(&state, poll).isEmpty)
        let change = ConfigChange.edit(.setPaused(true))
        let result = try repository.commit(change)
        let saved = result.snapshot
        #expect(result.changed)
        #expect(saved.config.paused)
        #expect(!saved.config.agentEnabled)
        #expect(SettingsReducer.reduce(&state, .committed(saved, change: change)).isEmpty)
        #expect(state.configAvailable && state.snapshot == saved)
        let expectedBanner: SettingsBanner = running ? .startupOff(.enabled) : .turnedOff
        #expect(state.banner == expectedBanner)
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history)).isEmpty)
        #expect(state.banner == expectedBanner)
        #expect(SettingsReducer.reduce(&state, poll).isEmpty)
        #expect(state.agentRunning == running)
        #expect(!state.isAgentEnabled && !state.allowsAutomaticAgentStart)
        #expect(state.snapshot == saved)
        let peer = ConfigRepository(directory: repository.directory)
        #expect(try peer.loadSnapshot() == saved)
        #expect(try Data(contentsOf: backup) == damaged)
        let undo = try #require(saved.history.undo)
        #expect(try peer.commit(.restore(undo)).snapshot.config == .recoveredDefaults)
        #expect(try Data(contentsOf: backup) == damaged)
        try checkExplicitEnable(peer, damaged: damaged)
    }

    @Test func coldStartQuarantinesMalformedSettings() throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        let damaged = Data("{".utf8)
        try damaged.write(to: file)
        let peer = ConfigRepository(directory: repository.directory)
        for (reader, quarantine) in [(repository, true), (peer, false), (peer, true)] {
            let snapshot = try reader.loadSnapshot(quarantineCorruption: quarantine)
            #expect(snapshot == ConfigSnapshot(config: .recoveredDefaults))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(try Data(contentsOf: backup) == damaged)
            var state = SettingsState(config: snapshot.config, status: AgentStatus(), history: snapshot.history)
            #expect(SettingsReducer.reduce(&state, .started) == [.startObserving, .loadShortcutNames])
            #expect(state.banner == .turnedOff)
            for registration in [AgentRegistration.notRegistered, .enabled] {
                for _ in 0..<4 {
                    #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: registration)).isEmpty)
                }
            }
            #expect(state.banner == .startupOff(.enabled))
            #expect(SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled)).isEmpty)
            #expect(state.agentRunning)
            #expect(state.banner == .startupOff(.enabled))
            #expect(!state.isAgentEnabled && !state.allowsAutomaticAgentStart)
            #expect(state.snapshot == snapshot)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(try Data(contentsOf: backup) == damaged)
        }

        let result = try peer.commit(.menu([.setPaused(true)]))
        let saved = result.snapshot
        #expect(result.changed)
        #expect(saved.config.paused)
        #expect(!saved.config.agentEnabled)
        #expect(try repository.loadSnapshot() == saved)
        #expect(try Data(contentsOf: backup) == damaged)
        var state = SettingsState(config: KineticConfig(), status: AgentStatus(), configAvailable: false)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered))
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history)).isEmpty)
        #expect(state.configAvailable && state.snapshot == saved)
        try checkExplicitEnable(repository, damaged: damaged)
    }

    @Test(arguments: [false, true]) func validPreferenceWinsOverBackup(enabled: Bool) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        let damaged = Data("{".utf8)
        try damaged.write(to: backup)
        var config = KineticConfig()
        config.agentEnabled = enabled
        try ConfigRepository.exportData(config).write(to: repository.directory.appendingPathComponent("config.json"))
        #expect(try repository.loadSnapshot().config == config)
        #expect(try repository.loadSnapshot(quarantineCorruption: true).config == config)

        var state = SettingsState(config: KineticConfig(), status: AgentStatus(), configAvailable: false)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .notRegistered))
        let change = ConfigChange.edit(.setPaused(true))
        let saved = try repository.commit(change).snapshot
        config.paused = true
        #expect(saved.config == config)
        #expect(SettingsReducer.reduce(&state, .committed(saved, change: change)) == (enabled ? [.ensureAgentRunning] : []))
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved.config, history: saved.history)).isEmpty)
        #expect(try ConfigRepository(directory: repository.directory).loadSnapshot() == saved)
        #expect(try Data(contentsOf: backup) == damaged)
    }

    @Test(arguments: [-1, 0]) func legacyImportKeepsRecovery(version: Int) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        try repository.update(.setPointerSpeed(mouse: "*", 13))
        let original = try repository.loadSnapshot()
        let legacy = Data("""
        {"version":\(version),"mice":{"*":{"pointer":{"speed":7}}}}
        """.utf8)
        let imported = try ConfigRepository.importConfig(from: legacy)
        let replacement = try repository.commit(.replace(imported, kind: .importSettings, expected: original)).snapshot
        let first = try repository.commit(.edit(.setPaused(true))).snapshot
        let second = try repository.commit(.edit(.setPointerSpeed(mouse: "*", 11))).snapshot

        let reopened = ConfigRepository(directory: repository.directory)
        let loaded = try reopened.loadSnapshot()
        #expect(loaded.config.version == KineticConfig().version)
        #expect(loaded.history == second.history)
        #expect(loaded.history.checkpoint?.slot == replacement.history.checkpoint?.slot)
        let undo = try #require(loaded.history.undo)
        let undone = try reopened.commit(.restore(undo)).snapshot
        #expect(undone.config == first.config)
        let checkpoint = try #require(undone.history.checkpoint)
        let restored = try reopened.commit(.restore(checkpoint)).snapshot
        #expect(restored.config.mouseProfile(for: "*").pointer.speed == 13)
        #expect(restored.history.undo == nil && restored.history.checkpoint == nil)
    }

    @Test func legacySavedSettingsCanBeExportedAndUndone() throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let legacy = Data(#"{"version":0,"mice":{"*":{"pointer":{"speed":7}}}}"#.utf8)
        try legacy.write(to: file)
        let loaded = try repository.loadSnapshot()
        #expect(try Data(contentsOf: file) == legacy)
        #expect(loaded.config.version == KineticConfig().version)
        #expect(loaded.config.mouseProfile(for: "*").pointer.speed == 7)
        let exported = try ConfigRepository.exportData(loaded.config)
        let root = try #require(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        #expect(root["version"] as? Int == KineticConfig().version)
        #expect(root["_revision"] == nil && root["_recovery"] == nil)
        #expect(try ConfigRepository.importConfig(from: exported) == loaded.config)

        try repository.update(.setPointerSpeed(mouse: "*", 11))
        let reopened = ConfigRepository(directory: repository.directory)
        let undo = try #require(reopened.loadSnapshot().history.undo)
        #expect(try reopened.commit(.restore(undo)).snapshot.config == loaded.config)
    }

    @Test(arguments: [false, true]) func staleActionLeavesDamagedSettingsAndBackup(restore: Bool) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        let beforeFirstEdit = try repository.loadSnapshot()
        let edited = try repository.commit(.edit(.setPaused(true))).snapshot
        let action = try #require(edited.history.undo)
        let change: ConfigChange = restore ? .restore(action) : .replace(KineticConfig(), kind: .reset, expected: beforeFirstEdit)
        let damaged = Data("{".utf8)
        let previousBackup = Data("previous backup".utf8)
        try damaged.write(to: file)
        try previousBackup.write(to: backup)

        #expect(throws: RecoveryError.stale) { try repository.commit(change) }
        let bytesAfterRejection = try? Data(contentsOf: file)
        let backupAfterRejection = try Data(contentsOf: backup)
        #expect(bytesAfterRejection == damaged)
        #expect(backupAfterRejection == previousBackup)

        #expect(throws: DecodingError.self) { try repository.loadSnapshot(quarantineCorruption: false) }
        #expect(try Data(contentsOf: file) == damaged)
        #expect(try Data(contentsOf: backup) == previousBackup)

        var settings = SettingsState(config: edited.config, status: AgentStatus(), history: edited.history)
        var agent = AgentState(config: edited.config, history: edited.history)
        let rules = agent.inputRules
        let message = "Settings changed. Review them and try again."
        _ = SettingsReducer.reduce(&settings, .configReadFailed(nil))
        _ = SettingsReducer.reduce(&settings, .failed(message))
        _ = AgentReducer.reduce(&agent, .menuFinished(nil, error: message))

        let peer = ConfigRepository(directory: repository.directory)
        for _ in 0..<2 {
            for reader in [repository, peer] {
                #expect(throws: DecodingError.self) { try reader.loadSnapshot() }
                #expect((try? Data(contentsOf: file)) == damaged)
                #expect(try Data(contentsOf: backup) == previousBackup)
            }
            #expect(SettingsReducer.reduce(&settings, .configReadFailed("Read failed")).isEmpty)
            #expect(SettingsReducer.reduce(&settings, .agentObserved(isRunning: false, registration: .enabled)).isEmpty)
            #expect(!settings.configAvailable)
            #expect(settings.snapshot == edited)
            #expect(settings.alertMessage == message)
            #expect(AgentReducer.reduce(&agent, .configReadFailed("Read failed")).isEmpty)
            #expect(agent.config == edited.config)
            #expect(agent.history == edited.history)
            #expect(agent.inputRules == rules)
            #expect(agent.menuError == message)
        }

        #expect(try repository.update(.setPaused(true)).paused)
        #expect(try Data(contentsOf: backup) == damaged)
    }

    @Test(arguments: ["null", "true", "\"0\"", "0.5", "99"])
    func savedVersionIsValidated(version: String) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let unsupported = Data("""
        {"version":\(version),"mice":{}}
        """.utf8)
        try unsupported.write(to: file)
        #expect(throws: ConfigImportError.self) { try repository.loadSnapshot() }
        #expect(throws: ConfigImportError.self) { try repository.update(.setPaused(true)) }
        #expect(try Data(contentsOf: file) == unsupported)
    }
}
