import Foundation
import Testing
@testable import KineticDomain

@Suite struct SettingsReducerTests {
    private let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "M", isApple: false, isBuiltIn: false)

    private func makeState(config: KineticConfig = KineticConfig(), devices: [DeviceInfo] = []) -> SettingsState {
        SettingsState(config: config, status: AgentStatus(devices: devices))
    }

    /// Edits reach state only after the repository commits them.
    @discardableResult
    private func commit(_ state: inout SettingsState, _ edit: ConfigEdit) -> [SettingsEffect] {
        var config = state.config
        edit.apply(to: &config)
        return SettingsReducer.reduce(&state, .committed(ConfigSnapshot(config: config, history: state.history), change: .edit(edit)))
    }

    private func click(at now: TimeInterval) -> ProfileOpen {
        ProfileOpen(id: UUID(), bundle: "/Kinetic.app", writer: UUID(), clickedAt: now, ready: true)
    }

    private func testState() -> SettingsState {
        var state = makeState()
        state.agentRunning = true
        state.section = .buttons
        ConfigEdit.setButtonAction(mouse: "*", button: 3, .rightClick).apply(to: &state.config)
        var status = AgentStatus(eventTapActive: true, accessibilityGranted: true, devices: [mouse])
        status.writer = UUID()
        _ = SettingsReducer.reduce(&state, .statusLoaded(status, live: true))
        _ = SettingsReducer.reduce(&state, .buttonsScreenAppeared)
        return state
    }

    @Test func requestLifecycle() throws {
        var state = testState()
        let id = UUID()
        let intent = SettingsIntent.testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 10)
        #expect(SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .mute, id: id, now: 10)).isEmpty)
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        #expect(SettingsReducer.reduce(&state, intent).isEmpty)
        _ = SettingsReducer.reduce(&state, .selectMouse("*"))
        let effects = SettingsReducer.reduce(&state, intent)
        var reply = try #require(state.buttonTest)
        #expect(effects == [.beginButtonTest(reply)])
        let secondEffects = SettingsReducer.reduce(&state, intent)
        #expect(secondEffects.isEmpty)
        reply.phase = .ready
        #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.confirmButtonTest(id)])
        reply.phase = .confirmed
        #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.stopLearning])
        #expect(!state.isIdentifyingButtons)
        reply.phase = .sent
        #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.finishButtonTest(id), .startLearning])
        reply.phase = .armed(armedAt: 12)
        #expect(SettingsReducer.reduce(&state, .testChanged(reply)).isEmpty)
        #expect(state.buttonTest?.phase == .sent)
        let newerID = UUID()
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: newerID, now: 15))
        _ = SettingsReducer.reduce(&state, .testChanged(reply))
        _ = SettingsReducer.reduce(&state, .testUnavailable(id))
        #expect(state.buttonTest?.id == newerID)
        _ = SettingsReducer.reduce(&state, .testUnavailable(newerID))
        #expect(state.buttonTest?.phase == .unavailable)
        #expect(state.buttonTestMessage == "No result received")

        let base = testState().config
        var paused = base
        paused.paused = true
        for invalidation: SettingsIntent in [
            .buttonsScreenDisappeared, .selectSection(.pointer, now: 1), .selectMouse(mouse.key),
            .committed(ConfigSnapshot(config: paused), change: .edit(.setPaused(true))),
            .agentQuitByUser, .restartAgent, .presentOnboarding, .statusLoaded(AgentStatus()),
            .committed(ConfigSnapshot(), change: .replace(KineticConfig(), kind: .reset, expected: ConfigSnapshot(config: base))),
        ] {
            var active = testState()
            _ = SettingsReducer.reduce(&active, intent)
            let cancellation = SettingsReducer.reduce(&active, invalidation)
            #expect(cancellation.first == .cancelButtonTest(id))
            #expect(active.buttonTest == nil)
        }
    }

    @Test func cancelledRequestNeverConfirmsAfterFailedPersistence() throws {
        for detach in [false, true] {
            var state = testState()
            let id = UUID()
            let intent = SettingsIntent.testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 10)
            _ = SettingsReducer.reduce(&state, intent)
            var reply = try #require(state.buttonTest)
            let cancellation: SettingsIntent = detach ? .buttonsScreenDisappeared : .cancelButtonTest
            #expect(SettingsReducer.reduce(&state, cancellation).first == .cancelButtonTest(id))
            // The first cancellation attempt failed, so the next successful read still returns ready.
            reply.phase = .ready
            let effects = SettingsReducer.reduce(&state, .testChanged(reply))
            #expect(!effects.contains(.confirmButtonTest(id)))
            #expect(state.buttonTestCancellationID == id)
        }
    }

    @Test func cancellationStopsWakeRetriesEvenAfterLeavingButtons() throws {
        for detach in [false, true] {
            var state = testState()
            let id = UUID()
            let intent = SettingsIntent.testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 10)
            _ = SettingsReducer.reduce(&state, intent)
            var reply = try #require(state.buttonTest)
            reply.phase = .confirmed
            _ = SettingsReducer.reduce(&state, .testChanged(reply))
            #expect(state.shouldWakeButtonTest(reply))
            _ = SettingsReducer.reduce(&state, detach ? .buttonsScreenDisappeared : .cancelButtonTest)
            #expect(!state.shouldWakeButtonTest(reply))
            reply.phase = .cancelling(armedAt: 12)
            #expect(state.shouldWakeButtonTest(reply))
        }
    }

    private func profileTest() throws -> (SettingsState, BindingTest) {
        var state = testState()
        ConfigEdit.setButtonAction(mouse: mouse.key, button: 3, .mute).apply(to: &state.config)
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: UUID(), now: 10))
        return (state, try #require(state.buttonTest))
    }

    @Test(arguments: [false, true]) func manualCancellationSurvivesLateArm(alreadyArmed: Bool) throws {
        var (state, test) = try profileTest()
        let id = test.id
        test.phase = .ready
        #expect(SettingsReducer.reduce(&state, .testChanged(test)) == [.confirmButtonTest(id)])
        test.phase = .confirmed
        #expect(SettingsReducer.reduce(&state, .testChanged(test)) == [.stopLearning])
        let confirmed = test
        test.phase = .armed(armedAt: 12)
        if alreadyArmed { _ = SettingsReducer.reduce(&state, .testChanged(test)) }
        #expect(SettingsReducer.reduce(&state, .cancelButtonTest) == [.cancelButtonTest(id)])
        #expect(!state.shouldWakeButtonTest(confirmed))

        func checkWaiting(_ phase: BindingTest.Phase) {
            #expect(state.buttonTestCancellationID == id)
            #expect(state.buttonTestCancellationMessage == "Waiting for the previous test to end. Its action may still run. Wait before pressing a mouse button.")
            #expect(state.buttonTestAction == .rightClick && state.buttonTest?.phase == phase)
            #expect(!state.isIdentifyingButtons && !state.canTestButton(3))
        }
        checkWaiting(alreadyArmed ? test.phase : .confirmed)
        #expect(SettingsReducer.reduce(&state, .testChanged(test)).isEmpty)
        checkWaiting(test.phase)
        let armed = state
        for claimed in [false, true] {
            state = armed
            test.phase = claimed ? .running(startedAt: 13) : .cancelling(armedAt: 12)
            #expect(SettingsReducer.reduce(&state, .testChanged(test)).isEmpty)
            checkWaiting(test.phase)
            #expect(state.shouldWakeButtonTest(test) == !claimed)
            test.phase = claimed ? .sent : .cancelled
            #expect(SettingsReducer.reduce(&state, .testChanged(test)) == [.finishButtonTest(id), .startLearning])
            #expect(state.buttonTestCancellationMessage == nil && state.buttonTestCancellationID == nil)
            #expect(state.buttonTestMessage == (claimed ? "Sent" : "Cancelled"))
            #expect(SettingsReducer.reduce(&state, .testChanged(test)).isEmpty)
        }
    }

    @Test func profileSwitchWaitsForTest() throws {
        for alreadyArmed in [true, false] {
            var (state, reply) = try profileTest()
            let id = reply.id
            reply.phase = .ready
            #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.confirmButtonTest(id)])
            reply.phase = .confirmed
            #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.stopLearning])
            reply.phase = .armed(armedAt: 12)
            if alreadyArmed { _ = SettingsReducer.reduce(&state, .testChanged(reply)) }
            #expect(SettingsReducer.reduce(&state, .selectMouse(mouse.key, now: 1)) == [.cancelButtonTest(id), .discardProfile(1)])
            #expect(state.selectedMouseKey == mouse.key)
            func checkWaiting() {
                #expect(state.buttonTestCancellationMessage == "Waiting for the previous test to end. Its action may still run. Wait before pressing a mouse button.")
                #expect(state.buttonTest == nil && state.buttonTestAction == nil)
                #expect(state.buttonTestCancellationID == id)
                #expect(!state.isIdentifyingButtons && !state.canTestButton(3))
            }
            checkWaiting()
            let mute = SettingsIntent.testButton(mouse: mouse.key, button: 3, expected: .mute, id: UUID(), now: 13)
            #expect(SettingsReducer.reduce(&state, mute).isEmpty)
            #expect(SettingsReducer.reduce(&state, .selectMouse("*", now: 2)) == [.discardProfile(2)])
            checkWaiting()
            for intent: SettingsIntent in [.buttonsScreenDisappeared, .buttonsScreenAppeared, .testChanged(reply)] {
                #expect(SettingsReducer.reduce(&state, intent).isEmpty)
                checkWaiting()
            }
            reply.phase = .running(startedAt: 13)
            #expect(SettingsReducer.reduce(&state, .testChanged(reply)).isEmpty)
            checkWaiting()
            reply.phase = .sent
            #expect(SettingsReducer.reduce(&state, .testChanged(reply)) == [.finishButtonTest(id), .startLearning])
            #expect(state.canTestButton(3) && state.buttonTestMessage == nil)
        }
    }

    @Test func profileCancellationCleanup() throws {
        var (snapshot, reply) = try profileTest()
        let id = reply.id
        var early = snapshot
        let effects = SettingsReducer.reduce(&early, .selectMouse(mouse.key, now: 1))
        #expect(effects == [.cancelButtonTest(id), .discardProfile(1), .stopLearning])
        reply.phase = .cancelled
        #expect(SettingsReducer.reduce(&early, .testChanged(reply)) == [.finishButtonTest(id), .startLearning])
        #expect(early.isIdentifyingButtons)

        reply.phase = .armed(armedAt: 12)
        _ = SettingsReducer.reduce(&snapshot, .testChanged(reply))
        _ = SettingsReducer.reduce(&snapshot, .selectMouse(mouse.key))
        #expect(SettingsReducer.reduce(&snapshot, .testUnavailable(id, missingResult: false)).isEmpty)
        #expect(snapshot.buttonTestCancellationID == id)
        for visible in [true, false] {
            for phase: BindingTest.Phase in [.cancelled, .expired, .unavailable] {
                var state = snapshot
                if !visible { _ = SettingsReducer.reduce(&state, .buttonsScreenDisappeared) }
                if phase == .cancelled {
                    reply.phase = .cancelling(armedAt: 12)
                    #expect(SettingsReducer.reduce(&state, .testChanged(reply)).isEmpty)
                    #expect(state.buttonTestCancellationID == id)
                }
                reply.phase = phase
                let timeout = phase == .unavailable
                let intent: SettingsIntent = timeout ? .testUnavailable(id) : .testChanged(reply)
                var expected: [SettingsEffect] = timeout ? [.cancelButtonTest(id)] : []
                expected.append(.finishButtonTest(id))
                if visible { expected.append(.startLearning) }
                #expect(SettingsReducer.reduce(&state, intent) == expected)
                #expect(state.buttonTestCancellationID == nil && state.buttonTestCancellationMessage == nil)
                #expect(state.buttonTestMessage == nil && state.buttonTest == nil)
                #expect(SettingsReducer.reduce(&state, intent).isEmpty)
                #expect(state.isIdentifyingButtons == visible)
                if !visible {
                    #expect(SettingsReducer.reduce(&state, .buttonsScreenAppeared) == [.startLearning])
                }
                #expect(state.canTestButton(3))
            }
        }
    }

    @Test func unreadConfirmedClickBoundary() throws {
        var (state, test) = try profileTest()
        test.phase = .ready
        #expect(SettingsReducer.reduce(&state, .testChanged(test)) == [.confirmButtonTest(test.id)])
        test.phase = .confirmed
        #expect(SettingsReducer.reduce(&state, .testChanged(test)) == [.stopLearning])
        let early = test.deadline + BindingTest.handshake
        let bound = early + BindingTest.armLifetime
        #expect(state.buttonTestCancellationID == nil)
        #expect(!state.shouldTimeOutButtonTest(test, now: early))
        #expect(!state.shouldTimeOutButtonTest(test, now: bound - 1))
        #expect(state.shouldTimeOutButtonTest(test, now: bound))
        #expect(SettingsReducer.reduce(&state, .testUnavailable(test.id)) == [
            .cancelButtonTest(test.id), .finishButtonTest(test.id), .startLearning
        ])
        #expect(state.buttonTestMessage == "No result received" && state.buttonTestCancellationID == nil)
        #expect(SettingsReducer.reduce(&state, .testUnavailable(test.id)).isEmpty)

        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        _ = SettingsReducer.reduce(&state, .testButton(mouse: mouse.key, button: 3, expected: .mute, id: UUID(), now: 10))
        var mute = try #require(state.buttonTest)
        mute.phase = .confirmed
        _ = SettingsReducer.reduce(&state, .testChanged(mute))
        #expect(state.shouldTimeOutButtonTest(mute, now: early))
    }

    @Test func profileCleanupBoundary() throws {
        for phase: BindingTest.Phase in [.armed(armedAt: 12), .cancelling(armedAt: 12), .confirmed, .running(startedAt: 13)] {
            var (state, test) = try profileTest()
            test.phase = phase
            _ = SettingsReducer.reduce(&state, .testChanged(test))
            _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
            let bound = test.deadline + BindingTest.handshake + (phase == .confirmed ? BindingTest.armLifetime : 0)
            #expect(!state.shouldTimeOutButtonTest(test, now: bound - 1))
            #expect(state.shouldTimeOutButtonTest(test, now: bound))
            let effects = SettingsReducer.reduce(&state, .testUnavailable(test.id))
            #expect(effects == [.cancelButtonTest(test.id), .finishButtonTest(test.id), .startLearning])
            #expect(!state.shouldTimeOutButtonTest(test, now: bound))
            #expect(state.buttonTestCancellationID == nil && state.canTestButton(3))
        }
    }

    @Test func profileCancellationIsolation() throws {
        var (state, old) = try profileTest()
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        old.phase = .cancelled
        _ = SettingsReducer.reduce(&state, .testChanged(old))
        var mute = BindingTest(id: UUID(), writer: old.writer, mouse: mouse.key, button: 3, issued: 20)
        let intent = SettingsIntent.testButton(mouse: mouse.key, button: 3, expected: .mute, id: mute.id, now: 20)
        #expect(SettingsReducer.reduce(&state, intent) == [.beginButtonTest(mute)])
        #expect(state.buttonTestAction == .mute)
        mute.phase = .ready
        #expect(SettingsReducer.reduce(&state, .testChanged(mute)) == [.confirmButtonTest(mute.id)])
        #expect(SettingsReducer.reduce(&state, .testChanged(mute)).isEmpty)
        mute.phase = .sent
        #expect(SettingsReducer.reduce(&state, .testChanged(mute)) == [.finishButtonTest(mute.id)])
        #expect(state.buttonTestMessage == "Sent")

        _ = SettingsReducer.reduce(&state, .selectMouse("*"))
        let id = UUID()
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 30))
        var current = try #require(state.buttonTest)
        _ = SettingsReducer.reduce(&state, .selectMouse(mouse.key))
        #expect(SettingsReducer.reduce(&state, .testUnavailable(old.id)).isEmpty)
        #expect(SettingsReducer.reduce(&state, .testUnavailable(UUID())).isEmpty)
        for stale in [
            old, mute,
            BindingTest(id: UUID(), writer: old.writer, mouse: "*", button: 3, issued: 30, phase: .cancelled),
            BindingTest(id: id, writer: UUID(), mouse: "*", button: 3, issued: 30, phase: .cancelled),
            BindingTest(id: id, writer: old.writer, mouse: mouse.key, button: 3, issued: 30, phase: .cancelled),
            BindingTest(id: id, writer: old.writer, mouse: "*", button: 4, issued: 30, phase: .cancelled),
            BindingTest(id: id, writer: old.writer, mouse: "*", button: 3, issued: 31, phase: .cancelled),
        ] {
            #expect(!state.acceptsButtonTestUpdate(stale))
            #expect(SettingsReducer.reduce(&state, .testChanged(stale)).isEmpty)
            #expect(state.buttonTestCancellationID == id)
            #expect(!state.canTestButton(3) && !state.isIdentifyingButtons)
        }
        current.phase = .cancelled
        #expect(SettingsReducer.reduce(&state, .testChanged(current)) == [.finishButtonTest(id), .startLearning])
        #expect(state.canTestButton(3))
    }

    @Test func buttonsPresentation() throws {
        var state = testState()
        #expect(!state.canTestButton(0))
        #expect(!state.canTestButton(2))
        #expect(state.canTestButton(3))
        commit(&state, .setPaused(true))
        #expect(!state.canTestButton(3))
        #expect(state.isIdentifyingButtons)
        commit(&state, .setPaused(false))
        let id = UUID()
        _ = SettingsReducer.reduce(&state, .testButton(mouse: "*", button: 3, expected: .rightClick, id: id, now: 1))
        #expect(!state.canTestButton(3))
        #expect(state.buttonTestMessage == "Waiting for Kinetic Agent")
        var reply = try #require(state.buttonTest)
        reply.phase = .armed(armedAt: 2)
        _ = SettingsReducer.reduce(&state, .testChanged(reply))
        #expect(reply.targetInstructions == "Move the pointer to the target, then press Back (button 4) within 10 seconds. Other buttons work normally.")
        #expect(state.buttonTestMessage == "Armed")
        #expect(!state.isIdentifyingButtons)
        _ = SettingsReducer.reduce(&state, .statusLoaded(AgentStatus(), live: false))
        #expect(!state.canTestButton(3))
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

extension SettingsReducerTests {
    @Test func desktopGuidance() {
        #expect(ActionFailure.desktopDisabled(1).guidance == "Turn on ‘Switch to Desktop 1’ in System Settings → Keyboard → Keyboard Shortcuts → Mission Control. Then try again.")
        #expect(ActionFailure.desktopDisabled(2).guidance == "Turn on ‘Switch to Desktop 2’ in System Settings → Keyboard → Keyboard Shortcuts → Mission Control. Then try again.")
        #expect(ActionFailure.desktopDisabled(16).guidance == "Turn on ‘Switch to Desktop 16’ in System Settings → Keyboard → Keyboard Shortcuts → Mission Control. Then try again.")
        #expect(ActionFailure.desktopUnavailable(1).guidance == "Kinetic couldn’t read ‘Switch to Desktop 1’. Check System Settings → Keyboard → Keyboard Shortcuts → Mission Control.")
        #expect(ActionFailure.desktopUnavailable(2).guidance == "Kinetic couldn’t read ‘Switch to Desktop 2’. Check System Settings → Keyboard → Keyboard Shortcuts → Mission Control.")
        #expect(ActionFailure.desktopUnavailable(16).guidance == "Kinetic couldn’t read ‘Switch to Desktop 16’. Check System Settings → Keyboard → Keyboard Shortcuts → Mission Control.")
    }

    @Test func dictationGuidance() {
        #expect(ActionFailure.shortcutDisabled("Dictation").guidance == "The Dictation shortcut is off. Choose a shortcut in System Settings → Keyboard → Dictation → Shortcut, then try again.")
        #expect(ActionFailure.shortcutUnavailable("Dictation").guidance == "Kinetic couldn’t read the Dictation shortcut. Check System Settings → Keyboard → Dictation → Shortcut.")
    }

    @Test func openFailureGuidance() {
        #expect(ActionFailure.openFailed.guidance == "The macOS open tool failed. Try opening the app from Finder.")
    }

    @Test func liveActionGuidanceSurvivesSavedMouseChange() {
        var live = AgentStatus(eventTapActive: true, accessibilityGranted: true, devices: [mouse])
        live.profile = .shared
        live.actionFailure = .desktopDisabled(2)
        var state = makeState()
        state.section = .keyboard
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        let refresh = UUID()
        _ = SettingsReducer.reduce(&state, .beginProfile(refresh, purpose: .refresh, deadline: 2))
        _ = SettingsReducer.reduce(&state, .confirmProfile(refresh, live, now: 1))
        #expect(state.liveProfile == .shared)
        #expect(state.actionGuidance == live.actionFailure?.guidance)

        let edit = ConfigEdit.setPointerSpeed(mouse: mouse.key, 4)
        #expect(SettingsReducer.reduce(&state, .edit(edit)) == [.persist(edit)])
        commit(&state, edit)
        #expect(state.config.mice[mouse.key]?.pointer.speed == 4)
        #expect(state.liveProfile == .unavailable)
        #expect(state.actionGuidance == live.actionFailure?.guidance)

        _ = SettingsReducer.reduce(&state, .statusLoaded(live, live: true))
        #expect(state.liveProfile == .unavailable)
        #expect(state.actionGuidance == live.actionFailure?.guidance)
        #expect(state.section == .keyboard && state.selectedMouseKey == KineticConfig.allMiceKey)
    }

    @Test func liveGuidance() {
        var live = AgentStatus(eventTapActive: true, accessibilityGranted: true, inputMonitoringGranted: true)
        live.profile = .noMouse
        live.actionFailure = .desktopDisabled(2)
        var state = SettingsState(config: KineticConfig(), status: live)
        state.section = .keyboard
        #expect(state.actionGuidance == nil)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        _ = SettingsReducer.reduce(&state, .statusLoaded(live))
        #expect(state.actionGuidance == nil)

        func confirm(_ candidate: AgentStatus) {
            let id = UUID()
            _ = SettingsReducer.reduce(&state, .beginProfile(id, purpose: .refresh, deadline: 2))
            _ = SettingsReducer.reduce(&state, .confirmProfile(id, candidate, now: 1))
        }

        confirm(live)
        #expect(state.actionGuidance == live.actionFailure?.guidance)
        #expect(state.liveProfile == .noMouse)
        #expect(state.section == .keyboard && state.selectedMouseKey == KineticConfig.allMiceKey)

        _ = SettingsReducer.reduce(&state, .statusLoaded(live, live: false))
        #expect(state.actionGuidance == nil)
        confirm(live)
        let expired = UUID()
        _ = SettingsReducer.reduce(&state, .beginProfile(expired, purpose: .refresh, deadline: 3))
        _ = SettingsReducer.reduce(&state, .confirmProfile(expired, live, now: 3))
        #expect(state.actionGuidance == nil)

        confirm(live)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: false, registration: .enabled))
        #expect(state.actionGuidance == nil)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        #expect(state.actionGuidance == nil)

        var noPermission = live
        noPermission.accessibilityGranted = false
        confirm(noPermission)
        #expect(state.banner == .needsPermissions && state.actionGuidance == nil)
        confirm(live)
        commit(&state, .setPaused(true))
        var paused = live
        paused.profile = .paused
        confirm(paused)
        #expect(state.liveProfile == .paused && state.actionGuidance == nil)
        commit(&state, .setPaused(false))

        confirm(live)
        #expect(state.actionGuidance == live.actionFailure?.guidance)
        _ = SettingsReducer.reduce(&state, .agentQuitByUser)
        #expect(state.actionGuidance == nil)
        _ = SettingsReducer.reduce(&state, .agentObserved(isRunning: true, registration: .enabled))
        #expect(state.actionGuidance == nil)

        confirm(live)
        var cleared = live
        cleared.actionFailure = nil
        _ = SettingsReducer.reduce(&state, .statusLoaded(cleared, live: true))
        #expect(state.actionGuidance == nil)
        #expect(state.liveProfile == .noMouse && state.section == .keyboard)
    }
}
