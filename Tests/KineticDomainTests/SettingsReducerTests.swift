import Foundation
import Testing
@testable import KineticDomain

@Suite struct SettingsReducerTests {
    private let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "M", isApple: false, isBuiltIn: false)

    private func makeState(config: KineticConfig = KineticConfig(), devices: [DeviceInfo] = []) -> SettingsState {
        SettingsState(config: config, status: AgentStatus(devices: devices))
    }

    private func click(at now: TimeInterval) -> ProfileOpen {
        ProfileOpen(id: UUID(), bundle: "/Kinetic.app", writer: UUID(), clickedAt: now, ready: true)
    }

    @Test func liveProfileOnly() {
        var state = makeState()
        state.agentRunning = true
        var live = AgentStatus(eventTapActive: true, devices: [mouse])
        live.profile = .device(key: mouse.key, name: mouse.name)
        state.config.mice[mouse.key] = MouseProfile()
        state.status = live
        #expect(state.liveProfile == .unavailable)

        let read = UUID()
        let newer = UUID()
        _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: .refresh, deadline: 2))
        _ = SettingsReducer.reduce(&state, .confirmProfile(UUID(), live, now: 1))
        #expect(state.liveProfile == .unavailable)
        _ = SettingsReducer.reduce(&state, .beginProfile(newer, purpose: .refresh, deadline: 2))
        _ = SettingsReducer.reduce(&state, .confirmProfile(read, live, now: 1))
        #expect(state.liveProfile == .unavailable)
        _ = SettingsReducer.reduce(&state, .confirmProfile(newer, live, now: 1))
        #expect(state.liveProfile == live.profile)
        _ = SettingsReducer.reduce(&state, .confirmProfile(newer, AgentStatus(), now: 1))
        #expect(state.liveProfile == live.profile)

        var speedOnly = state.config
        speedOnly.mice[mouse.key]?.pointer.speed = 4
        _ = SettingsReducer.reduce(&state, .configLoaded(speedOnly))
        #expect(state.liveProfile == live.profile)
        var keyboardOnly = live
        keyboardOnly.devices.append(DeviceInfo(kind: .keyboard, vendorID: 5, productID: 6, name: "K", isApple: false, isBuiltIn: false))
        _ = SettingsReducer.reduce(&state, .statusLoaded(keyboardOnly, live: true))
        #expect(state.liveProfile == live.profile)

        func confirm(_ candidate: AgentStatus, expected: MouseProfileUse) {
            let id = UUID()
            _ = SettingsReducer.reduce(&state, .beginProfile(id, purpose: .refresh, deadline: 4))
            _ = SettingsReducer.reduce(&state, .confirmProfile(id, candidate, now: 3))
            #expect(state.liveProfile == expected)
        }
        var config = state.config
        config.hiddenDevices.insert(mouse.key)
        _ = SettingsReducer.reduce(&state, .configLoaded(config))
        confirm(live, expected: .unavailable)
        var inactive = live
        inactive.eventTapActive = false
        confirm(inactive, expected: .unavailable)
        var zero = AgentStatus(eventTapActive: true)
        zero.profile = .noMouse
        confirm(zero, expected: .noMouse)
        config.paused = true
        _ = SettingsReducer.reduce(&state, .configLoaded(config))
        zero.profile = .paused
        confirm(zero, expected: .paused)

        _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: .refresh, deadline: 4))
        _ = SettingsReducer.reduce(&state, .confirmProfile(read, zero, now: 4))
        #expect(state.liveProfile == .unavailable)
        confirm(zero, expected: .paused)
        _ = SettingsReducer.reduce(&state, .agentQuitByUser)
        #expect(state.liveProfile == .unavailable)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        #expect(state.liveProfile == .unavailable)
        confirm(zero, expected: .paused)
        #expect(state.recovery.downPolls == 0)
    }

    @Test func profileSelection() {
        var state = makeState()
        state.agentRunning = true
        state.section = .buttons
        state.selectedMouseKey = mouse.key
        state.config.mice[mouse.key] = MouseProfile()
        let other = DeviceInfo(kind: .mouse, vendorID: 2, productID: 3, name: "B", isApple: false, isBuiltIn: false)
        var live = AgentStatus(eventTapActive: true, devices: [mouse, other])
        live.profile = .multiple
        let read = UUID()
        _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: .refresh, deadline: 2))
        _ = SettingsReducer.reduce(&state, .confirmProfile(read, live, now: 1))
        #expect(state.selectedMouseKey == mouse.key)

        #expect(SettingsReducer.reduce(&state, .openProfile(now: 1)) == [.discardProfile(1), .requestProfile])
        _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: .editor, deadline: 2))
        _ = SettingsReducer.reduce(&state, .confirmProfile(read, live, now: 1))
        #expect(state.selectedMouseKey == "*")
        #expect(state.section == .buttons)

        let first = UUID()
        let latest = UUID()
        let menu = ProfilePurpose.menu(click(at: 2))
        _ = SettingsReducer.reduce(&state, .beginProfile(first, purpose: menu, deadline: 4))
        _ = SettingsReducer.reduce(&state, .beginProfile(latest, purpose: .menu(click(at: 2.5)), deadline: 4))
        _ = SettingsReducer.reduce(&state, .confirmProfile(first, live, now: 3))
        #expect(state.section == .buttons)
        live.devices = [mouse]
        live.profile = .device(key: mouse.key, name: mouse.name)
        _ = SettingsReducer.reduce(&state, .confirmProfile(latest, live, now: 3))
        #expect(state.selectedMouseKey == mouse.key)
        #expect(state.section == .scrolling)
    }

    @Test func cancelProfileNavigation() {
        let now = ProcessInfo.processInfo.systemUptime
        let read = UUID()
        let menu = ProfilePurpose.menu(click(at: now - 1))
        var confirmed = AgentStatus(eventTapActive: true, devices: [mouse])
        confirmed.profile = .shared

        for cancellation in [SettingsIntent.selectSection(.keyboard, now: now),
                             .selectMouse(mouse.key, now: now), .openProfile(now: now)] {
            for claimFirst in [false, true] {
                var state = makeState(devices: [mouse])
                state.agentRunning = true
                if claimFirst {
                    _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: menu, deadline: now + 1))
                }
                let effects = SettingsReducer.reduce(&state, cancellation)
                #expect(effects.first == .discardProfile(now))
                let selected = state.selectedMouseKey
                _ = SettingsReducer.reduce(&state, .confirmProfile(read, confirmed, now: now))
                _ = SettingsReducer.reduce(&state, .beginProfile(UUID(), purpose: menu, deadline: now + 1))
                #expect(state.pendingProfile == nil)
                #expect(state.selectedMouseKey == selected)
                if case .selectSection = cancellation {
                    #expect(state.section == .keyboard)
                } else {
                    #expect(state.section == .pointer)
                }

                let latest = ProfilePurpose.menu(click(at: now + 1))
                _ = SettingsReducer.reduce(&state, .beginProfile(read, purpose: latest, deadline: now + 3))
                _ = SettingsReducer.reduce(&state, .beginProfile(UUID(), purpose: latest, deadline: now + 4))
                _ = SettingsReducer.reduce(&state, .expireProfile(UUID(), now: now + 2))
                #expect(state.pendingProfile?.id == read)
                _ = SettingsReducer.reduce(&state, .confirmProfile(read, confirmed, now: now + 2))
                #expect(state.section == .scrolling)
            }
        }
    }

    @Test func setupAsksForPermissionsInOrderOnceTheAgentRuns() {
        var state = makeState()
        #expect(state.nextPermissionToRequest == nil)

        state.agentRunning = true
        #expect(state.nextPermissionToRequest == .accessibility)

        state.status.accessibilityGranted = true
        #expect(state.nextPermissionToRequest == .inputMonitoring)

        state.status.inputMonitoringGranted = true
        #expect(state.nextPermissionToRequest == nil)
    }

    @Test func setupAsksForEachPermissionOnlyOnce() {
        var state = makeState()
        state.agentRunning = true
        #expect(SettingsReducer.reduce(&state, .askNextPermission) == [.requestPermission(.accessibility)])
        #expect(SettingsReducer.reduce(&state, .askNextPermission).isEmpty)

        state.status.accessibilityGranted = true
        #expect(SettingsReducer.reduce(&state, .askNextPermission) == [.requestPermission(.inputMonitoring)])
    }

    @Test func setupOnlyBringsTheAppBackAfterAsking() {
        var state = makeState()
        #expect(SettingsReducer.reduce(&state, .permissionsGranted).isEmpty)

        state.agentRunning = true
        _ = SettingsReducer.reduce(&state, .askNextPermission)
        #expect(SettingsReducer.reduce(&state, .permissionsGranted) == [.bringAppForward])
    }

    @Test func dismissingSetupForgetsWhatItAsked() {
        var state = makeState()
        state.agentRunning = true
        _ = SettingsReducer.reduce(&state, .askNextPermission)
        _ = SettingsReducer.reduce(&state, .onboardingDismissed)
        #expect(state.askedPermissions.isEmpty)
    }

    @Test func setupDoesNotAskForInputMonitoringWhenTheTapAlreadyRuns() {
        var state = makeState()
        state.agentRunning = true
        state.status.accessibilityGranted = true
        state.status.eventTapActive = true
        #expect(state.nextPermissionToRequest == nil)
    }

    @Test func firstLaunchShowsOnboardingAndStartsTheAgent() {
        var state = makeState()
        let effects = SettingsReducer.reduce(&state, .started)
        #expect(state.isOnboardingPresented)
        #expect(effects.contains(.ensureAgentRunning))
    }

    @Test func aTurnedOffAgentStaysOffWhenReopening() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        let effects = SettingsReducer.reduce(&state, .started)
        #expect(!effects.contains(.ensureAgentRunning))
        #expect(state.banner == .turnedOff)
    }

    @Test func startupOffObservations() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        state.status.eventTapActive = true
        let saved = state.snapshot

        for registration in [AgentRegistration.enabled, .requiresApproval, .unavailable, .notRegistered] {
            for running in [true, false] {
                let observation = SettingsIntent.agentObserved(isRunning: running, registration: registration)
                for _ in 0..<4 {
                    #expect(SettingsReducer.reduce(&state, observation).isEmpty)
                }
                #expect(state.registration == registration)
                #expect(state.agentRunning == running)
                #expect(state.isListening == running)
                #expect(state.health == (running ? .active : .notRunning))
                if registration == .notRegistered && !running {
                    #expect(state.banner == .turnedOff)
                } else {
                    #expect(state.banner == .startupOff(registration))
                    #expect(SettingsReducer.reduce(&state, .openLoginItems) == [.openLoginItems])
                }
                #expect(!state.isAgentEnabled && !state.allowsAutomaticAgentStart)
                #expect(state.recovery.downPolls == 0)
                #expect(state.snapshot == saved)
            }
        }
    }

    @Test func editsChangeStateAndArePersisted() {
        var state = makeState()
        let effects = SettingsReducer.reduce(&state, .edit(.setPaused(true)))
        #expect(!state.config.paused)
        #expect(effects == [.persist(.setPaused(true))])
        finishEdit(.setPaused(true), in: &state)
        #expect(state.config.paused)
    }

    @Test func showingSetupAgainNeverOverwritesSettings() {
        var config = KineticConfig()
        config.onboardingDone = true
        var state = makeState(config: config)
        let choices = OnboardingChoices(accelerationOff: true, reverseScroll: true, desktopButtons: true, keyboards: [])
        _ = SettingsReducer.reduce(&state, .finishOnboarding(choices))
        #expect(state.config.mice["*"]?.pointer.acceleration == .system)
        #expect(!state.isOnboardingPresented)
    }

    @Test func selectionFallsBackWhenTheMouseGoesAway() {
        var state = makeState(devices: [mouse])
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        #expect(state.selectedMouseKey == mouse.key)
        _ = SettingsReducer.reduce(&state, .statusLoaded(AgentStatus()))
        #expect(state.selectedMouseKey == KineticConfig.allMiceKey)
    }

    @Test func selectionStaysForAnUnpluggedMouseWithItsOwnProfile() {
        var config = KineticConfig()
        config.mice[mouse.key] = MouseProfile()
        var state = makeState(config: config, devices: [mouse])
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        _ = SettingsReducer.reduce(&state, .statusLoaded(AgentStatus()))
        #expect(state.selectedMouseKey == mouse.key)
        #expect(state.savedMouseKeys == [mouse.key])
    }

    @Test func hidingTheSelectedMouseClearsTheSelection() {
        var state = makeState(devices: [mouse])
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        let edit = ConfigEdit.setDeviceHidden(key: mouse.key, true)
        #expect(SettingsReducer.reduce(&state, .edit(edit)) == [.persist(edit)])
        #expect(state.selectedMouseKey == mouse.key)
        finishEdit(edit, in: &state)
        #expect(state.selectedMouseKey == KineticConfig.allMiceKey)
    }

    @Test func staleStatusIsNotShownWhileTheAgentIsDown() {
        var state = makeState()
        _ = SettingsReducer.reduce(
            &state,
            .statusLoaded(AgentStatus(eventTapActive: true, accessibilityGranted: true, inputMonitoringGranted: true))
        )
        #expect(!state.isListening)
        #expect(!state.accessibilityGranted)
        #expect(state.health == .notRunning)
    }

    @Test func aRunningTapCountsAsInputMonitoring() {
        var state = makeState()
        state.agentRunning = true
        state.status = AgentStatus(eventTapActive: true, accessibilityGranted: true, inputMonitoringGranted: false)
        #expect(state.inputMonitoringGranted)
        #expect(state.banner == nil)
    }

    @Test func buttonHighlightOnlyClearsForTheLatestPress() {
        var state = makeState()
        _ = SettingsReducer.reduce(&state, .buttonPressed(3))
        let first = state.highlightGeneration
        _ = SettingsReducer.reduce(&state, .buttonPressed(4))
        _ = SettingsReducer.reduce(&state, .highlightExpired(generation: first))
        #expect(state.highlightedButton == 4)
        _ = SettingsReducer.reduce(&state, .highlightExpired(generation: state.highlightGeneration))
        #expect(state.highlightedButton == nil)
        #expect(state.buttonRows.contains(4))
    }

    @Test func restartingAnUnregisteredAgentRegistersIt() {
        var state = makeState()
        let effects = SettingsReducer.reduce(&state, .restartAgent)
        #expect(effects.contains(.setRegistered(true)))
    }

    private func finishEdit(_ edit: ConfigEdit, in state: inout SettingsState) {
        var committed = state.config
        edit.apply(to: &committed)
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: committed), change: .edit(edit)))
    }

    @Test(arguments: [true, false]) func importingKeepsThisMacsAgentSwitch(enabled: Bool) {
        var file = KineticConfig()
        file.agentEnabled = !enabled
        var config = KineticConfig()
        config.agentEnabled = enabled
        var state = makeState(config: config)
        let shown = state.snapshot
        let change = ConfigChange.replace(file, kind: .importSettings, expected: shown)
        let effects = SettingsReducer.reduce(&state, .imported(file, expected: shown))
        #expect(effects == [.commit(change)])
        #expect(state.config == config)
        file.agentEnabled = enabled
        file.onboardingDone = true
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: file), change: change))
        #expect(state.config.agentEnabled == enabled)
        if !enabled { #expect(state.banner == .turnedOff) }
    }

    @Test func resettingKeepsATurnedOffAgentOff() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        let shown = state.snapshot
        let change = ConfigChange.replace(KineticConfig(), kind: .reset, expected: shown)
        let effects = SettingsReducer.reduce(&state, .resetToDefaults(expected: shown))
        #expect(effects == [.commit(change)])
        config.onboardingDone = true
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: config), change: change))
        #expect(!state.config.agentEnabled)
        #expect(state.banner == .turnedOff)
    }

    @Test func importAndResetReplaceEverythingButTheAgentSwitch() {
        var current = KineticConfig()
        current.agentEnabled = false
        var state = makeState(config: current, devices: [mouse])
        state.selectedMouseKey = mouse.key
        var file = KineticConfig()
        file.paused = true
        file.mice[mouse.key] = MouseProfile(pointer: PointerSettings(speed: 3))
        var expected = file
        expected.onboardingDone = true
        expected.agentEnabled = false
        let shown = state.snapshot
        let replacement = ConfigChange.replace(file, kind: .importSettings, expected: shown)
        #expect(SettingsReducer.reduce(&state, .imported(file, expected: shown)) == [.commit(replacement)])
        #expect(state.config == current && state.selectedMouseKey == mouse.key)
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: expected), change: replacement))
        #expect(state.config == expected && state.selectedMouseKey == KineticConfig.allMiceKey)
        var fresh = KineticConfig()
        fresh.onboardingDone = true
        fresh.agentEnabled = false
        let imported = state.snapshot
        let reset = ConfigChange.replace(KineticConfig(), kind: .reset, expected: imported)
        #expect(SettingsReducer.reduce(&state, .resetToDefaults(expected: imported)) == [.commit(reset)])
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: fresh), change: reset))
        #expect(state.config == fresh)
    }

    @Test func dismissedReadFailureStaysDismissedUntilSettingsLoad() {
        var config = KineticConfig()
        config.paused = true
        let revision = UUID()
        let undo = RecoveryAction(slot: UUID(), revision: revision, kind: .edit)
        let history = HistoryControls(revision: revision, undo: undo)
        var state = SettingsState(config: config, status: AgentStatus(), history: history)

        _ = SettingsReducer.reduce(&state, .configReadFailed("Read failed"))
        #expect(state.alertMessage == "Read failed")
        _ = SettingsReducer.reduce(&state, .alertDismissed)
        _ = SettingsReducer.reduce(&state, .configReadFailed("Read failed"))
        #expect(state.alertMessage == nil)
        #expect(state.snapshot == ConfigSnapshot(config: config, history: history))

        _ = SettingsReducer.reduce(&state, .failed("Save failed"))
        _ = SettingsReducer.reduce(&state, .configReadFailed("Read failed"))
        #expect(state.alertMessage == "Save failed")
        _ = SettingsReducer.reduce(&state, .alertDismissed)
        _ = SettingsReducer.reduce(&state, .configLoaded(config, history: history))
        _ = SettingsReducer.reduce(&state, .configReadFailed("Read failed again"))
        #expect(state.alertMessage == "Read failed again")
    }

    @Test func failedSettingsEdit() {
        var saved = KineticConfig()
        let key = mouse.key
        saved.mice[key] = MouseProfile()
        var state = makeState(config: saved)
        state.selectedMouseKey = key
        let revision = UUID()
        let shown = RecoveryAction(slot: UUID(), revision: revision, kind: .edit)
        let history = HistoryControls(revision: revision, undo: shown)
        state.history = history
        let snapshot = state.snapshot
        let removal = ConfigEdit.removeMouseProfile(key)
        let replacement = KineticConfig()
        let attempts: [(SettingsIntent, SettingsEffect)] = [
            (.edit(removal), .persist(removal)),
            (.setAgentEnabled(false), .setRegistered(false)),
            (.imported(replacement, expected: snapshot), .commit(.replace(replacement, kind: .importSettings, expected: snapshot))),
            (.resetToDefaults(expected: snapshot), .commit(.replace(replacement, kind: .reset, expected: snapshot))),
        ]
        var registrationCalls = 0
        for (intent, expected) in attempts {
            #expect(SettingsReducer.reduce(&state, intent) == [expected])
            // Both the save and reread failed, so the handler can only report an error.
            let followUp = SettingsReducer.reduce(&state, .failed("Couldn’t save. Try again."))
            registrationCalls += followUp.filter { $0 == .setRegistered(false) || $0 == .setRegistered(true) }.count
            #expect(state.config == saved && state.selectedMouseKey == key)
            #expect(state.history == history)
        }
        #expect(registrationCalls == 0)
    }

    @Test func historyRefresh() {
        var config = KineticConfig()
        config.mice[mouse.key] = MouseProfile()
        var state = makeState(config: config)
        state.selectedMouseKey = mouse.key
        let first = UUID()
        let old = RecoveryAction(slot: UUID(), revision: first, kind: .edit)
        state.history = HistoryControls(revision: first, undo: old)
        let revision = UUID()
        let shown = RecoveryAction(slot: UUID(), revision: revision, kind: .edit)
        let history = HistoryControls(revision: revision, undo: shown)
        #expect(SettingsReducer.reduce(&state, .configLoaded(config, history: history)).isEmpty)
        #expect(state.history == history && state.selectedMouseKey == mouse.key)
        let effects = SettingsReducer.reduce(&state, .restore(shown))
        #expect(effects == [.commit(.restore(shown))])
        config.mice[mouse.key] = nil
        _ = SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: config), change: .restore(shown)))
        #expect(state.selectedMouseKey == KineticConfig.allMiceKey && state.history.undo == nil)
    }

    @Test func recoveredEditRespectsAutomaticStartConditions() {
        for (enabled, quit, running, registration) in [
            (false, false, false, AgentRegistration.notRegistered),
            (true, true, false, .notRegistered),
            (true, false, true, .notRegistered),
            (true, false, false, .enabled),
        ] {
            var state = makeState()
            state.configAvailable = false
            if quit { _ = SettingsReducer.reduce(&state, .agentQuitByUser) }
            _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: running, registration: registration))
            var config = KineticConfig()
            config.agentEnabled = enabled
            config.paused = true
            let saved = ConfigSnapshot(config: config, history: HistoryControls(revision: UUID()))
            #expect(SettingsReducer.reduce(&state, .committed(saved, change: .edit(.setPaused(true)))).isEmpty)
            #expect(state.configAvailable)
            #expect(state.snapshot == saved)
        }
    }

    @Test(arguments: [true, false]) func registrationCommitDoesNotStartAgentAgain(enabled: Bool) {
        var state = makeState()
        state.configAvailable = false
        state.config.agentEnabled = !enabled
        #expect(SettingsReducer.reduce(&state, .setAgentEnabled(enabled)) == [.setRegistered(enabled)])
        var saved = state.config
        saved.agentEnabled = enabled
        let change = ConfigChange.edit(.setAgentEnabled(enabled))
        #expect(SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: saved), change: change)).isEmpty)
        #expect(state.configAvailable)
        #expect(state.config.agentEnabled == enabled)
        #expect(SettingsReducer.reduce(&state, .configLoaded(saved)).isEmpty)

        state.configAvailable = false
        state.registration = enabled ? .notRegistered : .requiresApproval
        let rollback = ConfigEdit.setAgentEnabled(!enabled)
        #expect(SettingsReducer.reduce(&state, .registrationFailed("Nope")) == [.persist(rollback)])
        saved.agentEnabled = !enabled
        #expect(SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: saved), change: .edit(rollback))).isEmpty)
        #expect(state.configAvailable)
        #expect(state.config.agentEnabled == !enabled)
    }

    @Test func aFailedRegistrationTurnsTheSwitchBackOff() {
        var state = makeState()
        state.registration = .notRegistered
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        finishEdit(.setAgentEnabled(false), in: &state)
        #expect(!state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects == [.persist(.setAgentEnabled(false))])
    }

    @Test func aFailedUnregistrationTurnsTheSwitchBackOn() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        state.registration = .enabled
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        finishEdit(.setAgentEnabled(true), in: &state)
        #expect(state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects == [.persist(.setAgentEnabled(true))])
    }

    @Test func aRegistrationAwaitingApprovalKeepsTheSwitchOn() {
        var state = makeState()
        state.registration = .requiresApproval
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        #expect(state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects.isEmpty)
        #expect(state.banner == .needsLoginItemApproval)
    }

    @Test func aFailureThatLeavesTheLoginItemOffKeepsTheSwitchOff() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        state.registration = .notRegistered
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        #expect(!state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects.isEmpty)
    }

    @Test func aFailureThatLeavesTheLoginItemOnKeepsTheSwitchOn() {
        var state = makeState()
        state.registration = .enabled
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        #expect(state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects.isEmpty)
    }

    @Test func aFailureThatLeavesApprovalPendingTurnsTheSwitchOn() {
        var config = KineticConfig()
        config.agentEnabled = false
        var state = makeState(config: config)
        state.registration = .requiresApproval
        let effects = SettingsReducer.reduce(&state, .registrationFailed("Nope"))
        finishEdit(.setAgentEnabled(true), in: &state)
        #expect(state.config.agentEnabled)
        #expect(state.alertMessage == "Nope")
        #expect(effects == [.persist(.setAgentEnabled(true))])
        #expect(state.banner == .needsLoginItemApproval)
    }
}

@Suite struct AgentRecoveryTests {
    private func observeDown(_ state: inout SettingsState) -> [SettingsEffect] {
        SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled))
    }

    @Test func repairStartsAfterRepeatedDownPolls() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        let effects = observeDown(&state)
        #expect(effects.isEmpty)
        let secondEffects = observeDown(&state)
        #expect(secondEffects.isEmpty)
        let thirdEffects = observeDown(&state)
        #expect(thirdEffects == [.repairAgent(mayRelaunch: false, mayRegister: true)])
    }

    @Test func aFailedRegistrationAllowsARelaunch() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        for _ in 1...3 {
            _ = observeDown(&state)
        }
        _ = SettingsReducer.reduce(&state, .repairFinished(didRegister: true))
        for _ in 1...2 {
            _ = observeDown(&state)
        }
        let effects = observeDown(&state)
        #expect(effects == [.repairAgent(mayRelaunch: true, mayRegister: true)])
    }

    @Test func aFailedRelaunchAllowsAnotherRepair() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        for _ in 1...3 {
            _ = observeDown(&state)
        }
        _ = SettingsReducer.reduce(&state, .repairFinished(didRegister: true))
        for _ in 1...3 {
            _ = observeDown(&state)
        }
        _ = SettingsReducer.reduce(&state, .repairFinished(didRegister: false))
        for _ in 1...2 {
            _ = observeDown(&state)
        }
        #expect(observeDown(&state) == [.repairAgent(mayRelaunch: true, mayRegister: true)])
        #expect(state.recovery.registrations == 1)
    }

    @Test func onlyOneRepairRunsAtATime() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        for _ in 1...3 {
            _ = observeDown(&state)
        }
        let effects = observeDown(&state)
        #expect(effects.isEmpty)
    }

    @Test func aQuitByTheUserIsNotRepaired() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        _ = SettingsReducer.reduce(&state, .agentQuitByUser)
        for _ in 1...5 {
            let effects = observeDown(&state)
            #expect(effects.isEmpty)
        }
    }

    @Test func recoveryResetsOnceTheAgentIsBack() {
        var state = SettingsState(config: KineticConfig(), status: AgentStatus())
        _ = SettingsReducer.reduce(&state, .agentQuitByUser)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        #expect(state.recovery == AgentRecovery())
    }
}
