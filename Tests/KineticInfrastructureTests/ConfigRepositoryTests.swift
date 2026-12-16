import Foundation
import KineticDomain
import Testing
@testable import KineticInfrastructure

@Suite struct ConfigRepositoryTests {
    private func makeRepository() -> ConfigRepository {
        ConfigRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func missingFileLoadsDefaults() {
        #expect(makeRepository().loadConfig() == KineticConfig())
    }

    @Test func updatesPersist() throws {
        let repository = makeRepository()
        try repository.update(.setPaused(true))
        #expect(repository.loadConfig().paused)
    }

    @Test func twoWritersDoNotOverwriteEachOther() throws {
        let settingsApp = makeRepository()
        let agent = ConfigRepository(directory: settingsApp.directory)
        try settingsApp.update(.setPaused(true))
        try agent.update(.setFKeyMode(.standard))
        let config = settingsApp.loadConfig()
        #expect(config.paused)
        #expect(config.keyboard.fKeyMode == .standard)
    }

    @Test @MainActor func menuCommitWins() throws {
        let settings = makeRepository()
        let agent = ConfigRepository(directory: settings.directory)
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false)
        try agent.update(.setReverseVertical(mouse: mouse.key, true))
        try agent.update(.setButtonAction(mouse: mouse.key, button: 3, .mute))
        try agent.update(.setButtonAction(mouse: "*", button: 3, .missionControl))
        let store = Store<AgentReducer>(initialState: AgentState(config: agent.loadConfig()))
        store.send(.devicesChanged([mouse]))
        store.send(.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: false))

        var applied: [(KineticConfig, InputRules)] = []
        var published: AgentStatus?
        var rendered: MenuBarModel?
        store.effectHandler = { effect in
            switch effect {
            case let .persist(edit):
                do {
                    try settings.update(.setDeviceHidden(key: mouse.key, true))
                    let committed = try agent.update(edit)
                    store.send(.configLoaded(committed))
                } catch {
                    Issue.record(error)
                }
            case .finishMenu:
                store.send(.menuFinished(agent.loadConfig()))
            case let .publish(status):
                published = status
            case .renderMenu:
                rendered = MenuBarModel(state: store.state)
            case let .applySettings(config, _, rules, _):
                applied.append((config, rules))
            default: break
            }
        }
        store.send(.menu(.setPointerSpeed(4)))

        let disk = agent.loadConfig()
        let (lastConfig, lastRules) = try #require(applied.last)
        #expect(lastRules == InputRules(config: disk, devices: [mouse]))
        #expect(lastConfig == disk)
        #expect(!lastRules.reverseVertical)
        #expect(lastRules.buttonActions[3] == .missionControl)
        #expect(published?.profile == .noMouse)
        #expect(store.state.publishedStatus == published)
        #expect(rendered?.profile == .noMouse)
        #expect(disk.hiddenDevices.contains(mouse.key))
        #expect(disk.mice[mouse.key]?.pointer.speed == 4)
    }

    @Test @MainActor func menuFinishAppliesDiskAfterEveryWrite() throws {
        for skipWrites in [false, true] {
            let repository = makeRepository()
            let mice = (1...2).map {
                DeviceInfo(kind: .mouse, vendorID: $0, productID: 1, name: "Mouse", isApple: false, isBuiltIn: false)
            }
            for mouse in mice {
                try repository.update(.setPointerSpeed(mouse: mouse.key, 8))
            }
            let store = Store<AgentReducer>(initialState: AgentState(config: repository.loadConfig()))
            store.send(.devicesChanged(mice))
            var operations: [String] = []
            store.effectHandler = { effect in
                switch effect {
                case let .persist(edit):
                    operations.append("persist")
                    if !skipWrites, (try? repository.update(edit)) == nil {
                        Issue.record("Could not save menu edit")
                    }
                case .finishMenu:
                    operations.append("finish")
                    store.send(.menuFinished(repository.loadConfig()))
                case let .applySettings(config, _, rules, _):
                    operations.append("apply")
                    #expect(config == repository.loadConfig())
                    #expect(rules == InputRules(config: config, devices: mice))
                case .renderMenu:
                    operations.append("render")
                case .publish:
                    Issue.record("Pointer speed changed the published status")
                default: break
                }
            }
            store.send(.menu(.setPointerSpeed(4)))
            #expect(operations == ["persist", "persist", "persist", "finish", "apply", "render"])
            for mouse in mice {
                #expect(store.state.config.mice[mouse.key]?.pointer.speed == (skipWrites ? 8 : 4))
            }
            #expect(store.state.config.mice["*"]?.pointer.speed == (skipWrites ? 10 : 4))
        }
    }

    @Test func profileCompatibility() throws {
        let repository = makeRepository()
        let legacy = #"{"eventTapActive":true,"accessibilityGranted":true,"inputMonitoringGranted":true,"devices":[],"fnLocked":false,"secureInputOn":false}"#
        let file = repository.directory.appendingPathComponent("status.json")
        try Data(legacy.utf8).write(to: file)
        #expect(repository.loadStatus().eventTapActive)
        #expect(repository.loadStatus().profile == nil)
        for profile in [MouseProfileUse.device(key: "mouse:1:2", name: "M"), .shared, .multiple, .noMouse, .paused, .unavailable] {
            var status = AgentStatus(eventTapActive: true)
            status.profile = profile
            try repository.saveStatus(status)
            #expect(repository.loadStatus() == status)
        }
        try Data("{".utf8).write(to: file)
        #expect(repository.loadStatus() == AgentStatus())
    }

    @Test func profileHandoff() throws {
        let directory = makeRepository().directory
        let bundle = directory.appendingPathComponent("Kinetic.app")
        let first = ProfileOpen(bundle: bundle, clickedAt: 10)
        let second = ProfileOpen(bundle: bundle, clickedAt: 11)
        #expect(!first.isReady(in: directory))
        #expect(!ProfileOpen.consume(first.id, in: directory))
        #expect(!first.markReady(in: directory, current: second.id, now: 11))
        #expect(!first.markReady(in: directory, current: first.id, now: 15))
        #expect(first.markReady(in: directory, current: first.id, now: 11))
        let wake = try #require(AgentChannel.encode(first))
        let claimed = try #require(AgentChannel.decode(ProfileOpen.self, from: wake))
        #expect(claimed.isValid(for: bundle, now: 14.99))
        #expect(!claimed.isValid(for: bundle, now: 15))
        #expect(!claimed.isValid(for: bundle, now: 9))
        #expect(!claimed.isValid(for: directory, now: 11))
        #expect(AgentChannel.decode(ProfileOpen.self, from: "{") == nil)
        #expect(claimed.isReady(in: directory))

        first.revoke(in: directory)
        #expect(!ProfileOpen.consume(claimed.id, in: directory))
        #expect(second.markReady(in: directory, current: second.id, now: 11))
        #expect(ProfileOpen.consume(second.id, in: directory))
        #expect(!ProfileOpen.consume(second.id, in: directory))

        let read = ProfileRead(id: UUID(), generation: claimed.id, startup: false)
        let cached = AgentStatus(eventTapActive: true)
        let digest = try #require(AgentChannel.digest(cached))
        let confirmation = ProfileConfirmation(id: read.id, digest: digest)
        let payload = try #require(AgentChannel.encode(confirmation))
        #expect(AgentChannel.decode(ProfileConfirmation.self, from: payload)?.id == read.id)
        #expect(AgentChannel.decode(ProfileConfirmation.self, from: payload)?.digest == AgentChannel.digest(cached))
        #expect(digest != AgentChannel.digest(AgentStatus()))
    }

    @Test func concurrentEditsAreAllKept() async throws {
        let repository = makeRepository()
        let keys = (0..<200).map { "keyboard:\($0)" }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask {
                    try? repository.update(.setDeviceHidden(key: key, true))
                }
            }
        }
        #expect(repository.loadConfig().hiddenDevices == Set(keys))
    }

    @Test func unreadableConfigIsKeptAsABackup() throws {
        let repository = makeRepository()
        let configURL = repository.directory.appendingPathComponent("config.json")
        try Data("not json".utf8).write(to: configURL)
        #expect(repository.loadConfig() == KineticConfig())
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func statusRoundTrips() throws {
        let repository = makeRepository()
        let status = AgentStatus(eventTapActive: true, fnLocked: true)
        try repository.saveStatus(status)
        #expect(repository.loadStatus() == status)
    }

    @Test func importRejectsThingsThatAreNotKineticSettings() {
        for invalid in ["{}", #"{"foo":1}"#, "not json", "[]", #"{"version":1}"#] {
            #expect(throws: (any Error).self) {
                try ConfigRepository.importConfig(from: Data(invalid.utf8))
            }
        }
    }

    @Test func importRejectsNewerVersions() {
        #expect(throws: ConfigImportError.self) {
            try ConfigRepository.importConfig(from: Data(#"{"version":99,"mice":{}}"#.utf8))
        }
    }

    @Test func everyActionSurvivesExportAndImport() throws {
        var config = KineticConfig()
        let actions = KineticAction.catalog + [
            .passThrough,
            .keyCombo(KeyCombo(keyCode: 1, modifiers: KeyCombo.command)),
            .openApp(bundleID: "a.b", name: "B"),
            .runShortcut(name: "S"),
        ]
        for (index, action) in actions.enumerated() {
            config.mice["*"]?.buttons[String(index + 2)] = action
        }
        config.hiddenDevices = ["keyboard:046d:c54d"]
        let restored = try ConfigRepository.importConfig(from: ConfigRepository.exportData(config))
        #expect(restored == config)
    }
}
