import Foundation
import Testing
@testable import KineticDomain

@Suite struct AgentReducerTests {
    private let keyboard = DeviceInfo(kind: .keyboard, vendorID: 1, productID: 1, name: "K", isApple: false, isBuiltIn: false)

    private func hasApply(_ effects: [AgentEffect], force: Bool) -> Bool {
        effects.contains { effect in
            if case let .applySettings(_, _, _, isForced) = effect {
                return isForced == force
            }
            return false
        }
    }

    private func completeMenu(_ effects: [AgentEffect], in state: inout AgentState) -> [AgentEffect] {
        guard effects.count == 1, case let .persist(.menu(edits)) = effects[0] else {
            Issue.record("Expected one menu commit")
            return []
        }
        var config = state.config
        edits.forEach { $0.apply(to: &config) }
        return AgentReducer.reduce(&state, .menuFinished(ConfigSnapshot(config: config)))
    }

    @Test func startupForcesAFullApply() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .started)
        #expect(hasApply(effects, force: true))
    }

    @Test func unchangedConfigDoesNothing() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .configLoaded(KineticConfig()))
        #expect(effects.isEmpty)
    }

    @Test func changingTheMenuBarIconRelaunches() {
        var state = AgentState(config: KineticConfig())
        var config = KineticConfig()
        config.showMenuBarIcon.toggle()

        let effects = AgentReducer.reduce(&state, .configLoaded(config))

        #expect(effects == [.relaunch])
        #expect(state.config == config)
    }

    @Test func deferredRelaunchAppliesAcceptedConfig() {
        var config = KineticConfig()
        config.showMenuBarIcon.toggle()
        config.paused = true

        for intent in [AgentIntent.configLoaded(config), .menuFinished(ConfigSnapshot(config: config))] {
            var state = AgentState(config: KineticConfig())
            state.tapActive = true
            state.publishedStatus = state.status
            #expect(AgentReducer.reduce(&state, intent) == [.relaunch])

            let effects = AgentReducer.reduce(&state, .relaunchDeferred)
            let apply = AgentEffect.applySettings(config, keyboards: [], rules: InputRules(config: config, devices: []), force: false)
            #expect(hasApply(effects, force: false))
            #expect(effects == [apply, .renderMenu, .publish(state.status)])
            #expect(state.profile == .paused)
            #expect(AgentReducer.reduce(&state, .relaunchDeferred) == [apply, .renderMenu])
        }
    }

    @Test func menuBarValuesSurviveCrossingToTheLibrary() throws {
        let revision = UUID()
        let undo = RecoveryAction(slot: UUID(), revision: revision, kind: .edit)
        let checkpoint = RecoveryAction(slot: UUID(), revision: revision, kind: .importSettings)
        let history = HistoryControls(revision: revision, undo: undo, checkpoint: checkpoint)
        var state = AgentState(config: KineticConfig(), history: history)
        state.menuError = "Settings changed. Try again."
        let model = MenuBarModel(state: state)
        let decodedModel = try JSONDecoder().decode(MenuBarModel.self, from: JSONEncoder().encode(model))
        #expect(decodedModel == model)

        for command in [MenuBarCommand.setPointerSpeed(7), .restore(undo), .restore(checkpoint)] {
            let decodedCommand = try JSONDecoder().decode(MenuBarCommand.self, from: JSONEncoder().encode(command))
            #expect(decodedCommand == command)
        }
    }

    @Test func recoveryRefreshAndFailedReread() {
        var state = AgentState(config: KineticConfig())
        let revision = UUID()
        let action = RecoveryAction(slot: UUID(), revision: revision, kind: .reset)
        let history = HistoryControls(revision: revision, undo: action, checkpoint: action)
        let saved = state.config
        #expect(AgentReducer.reduce(&state, .configLoaded(saved, history: history)) == [.renderMenu])
        #expect(AgentReducer.reduce(&state, .menu(.restore(action))) == [.persist(.restore(action))])
        _ = AgentReducer.reduce(&state, .menuFinished(ConfigSnapshot(config: saved, history: history), error: "Settings changed. Try again."))
        #expect(state.config == saved && state.history == history)
        #expect(MenuBarModel(state: state).menuError == "Settings changed. Try again.")
        _ = AgentReducer.reduce(&state, .menuFinished(ConfigSnapshot(config: saved, history: history), error: "Couldn’t save. Try again."))
        #expect(state.config == saved && state.history == history)
        #expect(MenuBarModel(state: state).menuError == "Couldn’t save. Try again.")
        let completed = AgentReducer.reduce(&state, .menuFinished(ConfigSnapshot(config: saved, history: .init(revision: UUID()))))
        #expect(completed == [.renderMenu])
        #expect(MenuBarModel(state: state).menuError == nil)
        #expect(state.history.undo == nil)
    }

    @Test func readFailureClearsOnAnUnchangedSnapshotWithoutReapplyingInput() {
        var config = KineticConfig()
        config.paused = true
        let revision = UUID()
        let undo = RecoveryAction(slot: UUID(), revision: revision, kind: .edit)
        let history = HistoryControls(revision: revision, undo: undo)
        var state = AgentState(config: config, history: history)
        let error = "Couldn’t read settings. Try again."
        let failedRefresh = AgentIntent.configReadFailed(error)

        #expect(AgentReducer.reduce(&state, failedRefresh) == [.renderMenu])
        #expect(MenuBarModel(state: state).menuError == error)
        #expect(state.config == config && state.history == history)
        #expect(AgentReducer.reduce(&state, failedRefresh).isEmpty)
        #expect(AgentReducer.reduce(&state, .configLoaded(config, history: history)) == [.renderMenu])
        #expect(MenuBarModel(state: state).menuError == nil)

        let saveError = "Couldn’t save. Try again."
        let failedSave = AgentReducer.reduce(&state, .menuFinished(nil, error: saveError))
        #expect(hasApply(failedSave, force: false))
        #expect(failedSave.contains(.renderMenu))
        _ = AgentReducer.reduce(&state, failedRefresh)
        #expect(MenuBarModel(state: state).menuError == saveError)
        _ = AgentReducer.reduce(&state, .configLoaded(config, history: history))
        #expect(MenuBarModel(state: state).menuError == saveError)
        #expect(state.config == config && state.history == history)
    }

    @Test func newDevicesApplyPublishAndScheduleARetry() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .devicesChanged([keyboard]))
        #expect(state.devices == [keyboard])
        #expect(hasApply(effects, force: false))
        #expect(effects.contains(.scheduleReapply))
        #expect(effects.contains(.publish(state.status)))
    }

    @Test func sameDevicesDoNothing() {
        var state = AgentState(config: KineticConfig())
        _ = AgentReducer.reduce(&state, .devicesChanged([keyboard]))
        let effects = AgentReducer.reduce(&state, .devicesChanged([keyboard]))
        #expect(effects.isEmpty)
    }

    @Test func statusIsOnlyPublishedWhenItChanges() {
        var state = AgentState(config: KineticConfig())
        let observed = AgentIntent.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: false)
        let effects = AgentReducer.reduce(&state, observed)
        #expect(effects.contains(.publish(state.status)))
        let secondEffects = AgentReducer.reduce(&state, observed)
        #expect(secondEffects.isEmpty)
    }

    @Test func profilePublication() throws {
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "M", isApple: false, isBuiltIn: false)
        var state = AgentState(config: KineticConfig())

        func check(_ intent: AgentIntent, _ profile: MouseProfileUse) {
            let effects = AgentReducer.reduce(&state, intent)
            #expect(effects.contains(.publish(state.status)))
            #expect(state.status.profile == profile)
            #expect(MenuBarModel(state: state).profile == profile)
        }
        let tapUp = AgentIntent.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: false)
        check(.devicesChanged([mouse]), .unavailable)
        check(tapUp, .shared)
        var config = state.config
        config.mice[mouse.key] = MouseProfile()
        check(.configLoaded(config), .device(key: mouse.key, name: mouse.name))
        config.hiddenDevices.insert(mouse.key)
        check(.configLoaded(config), .noMouse)
        config.hiddenDevices = []
        config.mice[mouse.key] = nil
        check(.configLoaded(config), .shared)
        let pause = AgentReducer.reduce(&state, .menu(.togglePause))
        #expect(pause == [.persist(.menu([.setPaused(true)]))])
        config.paused = true
        check(.menuFinished(ConfigSnapshot(config: config)), .paused)
        #expect(AgentReducer.reduce(&state, .menu(.openProfile)).isEmpty)
        let resume = AgentReducer.reduce(&state, .menu(.togglePause))
        #expect(resume == [.persist(.menu([.setPaused(false)]))])
        config.paused = false
        check(.menuFinished(ConfigSnapshot(config: config)), .shared)
        check(.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: true), .shared)
        #expect(AgentReducer.reduce(&state, .menu(.openSettings)) == [.openSettings])
        let command = try JSONDecoder().decode(MenuBarCommand.self, from: JSONEncoder().encode(MenuBarCommand.openProfile))
        #expect(AgentReducer.reduce(&state, .menu(command)) == [.openProfile])
        let model = MenuBarModel(state: state)
        #expect(try JSONDecoder().decode(MenuBarModel.self, from: JSONEncoder().encode(model)) == model)
        check(.devicesChanged([]), .noMouse)
        check(.statusObserved(accessibility: true, inputMonitoring: true, tapActive: false, fnLocked: false, secureInputOn: false), .unavailable)
        #expect(AgentReducer.reduce(&state, .configLoaded(config)).isEmpty)
    }

    @Test func wakeForcesAnApply() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .reapplyRequested)
        #expect(hasApply(effects, force: true))
    }

    @Test func menuEditsChangeStateAndArePersisted() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .menu(.togglePause))
        #expect(!state.config.paused)
        #expect(effects == [.persist(.menu([.setPaused(true)]))])
        _ = completeMenu(effects, in: &state)
        #expect(state.config.paused)
    }

    @Test func removedAppStopsTheAgentWithoutCountingAsAUserQuit() {
        var state = AgentState(config: KineticConfig())
        #expect(AgentReducer.reduce(&state, .appRemoved) == [.stop])
    }

    @Test func menuEditsTheProfileInUse() {
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "M", isApple: false, isBuiltIn: false)
        var config = KineticConfig()
        config.mice[mouse.key] = MouseProfile()
        var state = AgentState(config: config)
        _ = AgentReducer.reduce(&state, .devicesChanged([mouse]))
        let effects = AgentReducer.reduce(&state, .menu(.setPointerSpeed(4)))
        _ = completeMenu(effects, in: &state)
        #expect(state.config.mice[mouse.key]?.pointer.speed == 4)
        #expect(state.config.mice["*"]?.pointer.speed == 10)
    }

    private func attachedMice(acceleration: [AccelerationMode]) -> (AgentState, [DeviceInfo]) {
        let mice = (2...4).map {
            DeviceInfo(kind: .mouse, vendorID: 1, productID: $0, name: "M\($0)", isApple: false, isBuiltIn: false)
        }
        var config = KineticConfig()
        for (mouse, mode) in zip(mice, acceleration) {
            var profile = MouseProfile()
            profile.pointer.acceleration = mode
            config.mice[mouse.key] = profile
        }
        var state = AgentState(config: config)
        _ = AgentReducer.reduce(&state, .devicesChanged(mice))
        return (state, mice)
    }

    @Test func menuSpeedReachesEveryConnectedProfile() {
        var (state, mice) = attachedMice(acceleration: [.system, .system])
        let unattached = DeviceInfo.key(kind: .mouse, vendorID: 9, productID: 9)
        state.config.mice[unattached] = MouseProfile()
        let effects = AgentReducer.reduce(&state, .menu(.setPointerSpeed(4)))
        let expected: [ConfigEdit] = [
            .setPointerSpeed(mouse: "*", 4), .setPointerSpeed(mouse: mice[0].key, 4), .setPointerSpeed(mouse: mice[1].key, 4),
        ]
        #expect(effects == [.persist(.menu(expected))])
        #expect(state.config.mice["*"]?.pointer.speed == 10)
        _ = completeMenu(effects, in: &state)
        #expect(state.config.mice["*"]?.pointer.speed == 4)
        #expect(state.config.mice[mice[0].key]?.pointer.speed == 4)
        #expect(state.config.mice[mice[1].key]?.pointer.speed == 4)
        #expect(state.config.mice[mice[2].key] == nil)
        #expect(state.config.mice[unattached]?.pointer.speed == 10)
    }

    @Test func menuAccelerationTurnsAllConnectedProfilesOff() {
        var (state, mice) = attachedMice(acceleration: [.system, .system])
        let effects = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(effects, in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .off)
        #expect(state.config.mice[mice[0].key]?.pointer.acceleration == .off)
        #expect(state.config.mice[mice[1].key]?.pointer.acceleration == .off)
    }

    @Test func menuAccelerationTurnsAllConnectedProfilesOnTogether() {
        var (state, mice) = attachedMice(acceleration: [.off, .system])
        state.config.mice["*"] = MouseProfile(pointer: PointerSettings(acceleration: .off))
        state.config.mice[mice[1].key]?.pointer = PointerSettings(acceleration: .system, curve: 1.0)
        let effects = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(effects, in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .system)
        #expect(state.config.mice[mice[0].key]?.pointer.acceleration == .system)
        #expect(state.config.mice[mice[1].key]?.pointer.acceleration == .system)
    }

    @Test func customSurvivesTheAccelerationToggle() {
        var config = KineticConfig()
        config.mice["*"] = MouseProfile(pointer: PointerSettings(acceleration: .custom, curve: 0.9))
        var state = AgentState(config: config)
        let effects = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(effects, in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .off)
        let retry = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(retry, in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .custom)
    }

    @Test func customAtTheDefaultCurveTurnsBackOnAsCustom() {
        var config = KineticConfig()
        config.mice["*"] = MouseProfile(pointer: PointerSettings(acceleration: .custom))
        var state = AgentState(config: config)
        let effects = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(effects, in: &state)
        let retry = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(retry, in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .custom)
        #expect(state.config.mice["*"]?.pointer.curve == PointerMath.macOSDefaultScaling)
    }

    @Test func macOSAtAnyCurveTurnsBackOnAsMacOS() {
        for curve in [PointerMath.macOSDefaultScaling, 1.0] {
            var config = KineticConfig()
            config.mice["*"] = MouseProfile(pointer: PointerSettings(acceleration: .system, curve: curve))
            var state = AgentState(config: config)
            _ = completeMenu(AgentReducer.reduce(&state, .menu(.toggleAcceleration)), in: &state)
            #expect(state.config.mice["*"]?.pointer.acceleration == .off)
            _ = completeMenu(AgentReducer.reduce(&state, .menu(.toggleAcceleration)), in: &state)
            #expect(state.config.mice["*"]?.pointer.acceleration == .system)
            #expect(state.config.mice["*"]?.pointer.curve == curve)
        }
    }

    @Test func menuAccelerationRestoresEachProfilesMode() {
        var (state, mice) = attachedMice(acceleration: [.custom, .system])
        state.config.mice["*"]?.pointer.acceleration = .custom
        state.config.mice[mice[1].key]?.pointer.curve = 1.0
        for key in ["*", mice[0].key, mice[1].key] { state.config.mice[key]?.pointer.acceleration = .off }
        _ = completeMenu(AgentReducer.reduce(&state, .menu(.toggleAcceleration)), in: &state)
        #expect(state.config.mice["*"]?.pointer.acceleration == .custom)
        #expect(state.config.mice[mice[0].key]?.pointer.acceleration == .custom)
        #expect(state.config.mice[mice[1].key]?.pointer.acceleration == .system)
    }

    @Test func menuModelDescribesTheState() {
        var state = AgentState(config: KineticConfig())
        let effects = AgentReducer.reduce(&state, .menu(.toggleAcceleration))
        _ = completeMenu(effects, in: &state)
        let model = MenuBarModel(state: state)
        #expect(model.tiles.count == 6)
        #expect(model.statusText == "Needs permissions")
        #expect(model.showsGain)
        #expect(model.speedDescription(for: 10) == "10  ·  0.42×")
    }
}

extension AgentReducerTests {
    @Test func failureStatus() {
        var state = AgentState(config: KineticConfig())
        #expect(state.status.actionFailure == nil)
        #expect(AgentReducer.reduce(&state, .actionFailureChanged(nil)).isEmpty)

        let failure = ActionFailure.desktopDisabled(2)
        let effects = AgentReducer.reduce(&state, .actionFailureChanged(failure))
        #expect(effects == [.publish(state.status)])
        #expect(state.status.actionFailure == failure)
        #expect(AgentReducer.reduce(&state, .actionFailureChanged(failure)).isEmpty)

        let poll = AgentIntent.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: false)
        #expect(AgentReducer.reduce(&state, poll).contains(.publish(state.status)))
        #expect(state.status.actionFailure == failure)
        #expect(AgentReducer.reduce(&state, poll).isEmpty)

        let clear = AgentReducer.reduce(&state, .actionFailureChanged(nil))
        #expect(clear == [.publish(state.status)])
        #expect(state.status.actionFailure == nil)
        #expect(AgentReducer.reduce(&state, .actionFailureChanged(nil)).isEmpty)
        #expect(AgentState(config: state.config).status.actionFailure == nil)
    }
}
