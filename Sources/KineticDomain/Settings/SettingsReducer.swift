import Foundation

public enum SettingsSection: String, CaseIterable, Sendable {
    case pointer = "Pointer"
    case scrolling = "Scrolling"
    case buttons = "Buttons"
    case keyboard = "Keyboard"
    case general = "General"
}

public enum ProfilePurpose: Equatable, Sendable {
    case refresh, editor
    case menu(ProfileOpen)
}

public struct PendingProfile: Equatable, Sendable {
    public let id: UUID
    public let purpose: ProfilePurpose
    public let deadline: TimeInterval
}

public enum AgentRegistration: Equatable, Sendable {
    case enabled, requiresApproval, notRegistered, unavailable
}

public enum SettingsBanner: Equatable, Sendable {
    case startupOff(AgentRegistration)
    case turnedOff, needsLoginItemApproval, notRunning, needsPermissions
}

public enum AgentHealth: Equatable, Sendable {
    case notRunning, paused, active, needsPermission
}

/// Brings the agent back when macOS refuses to launch it, which it does for a newly updated
/// agent until the login item is registered again.
public struct AgentRecovery: Equatable, Sendable {
    public static let pollsBeforeRepair = 3
    public static let maxRegistrations = 4

    public var downPolls = 0
    public var registrations = 0
    public var isRepairing = false
    public var wasQuitByUser = false

    public init() {}
}

public struct SettingsState: Equatable, Sendable {
    public var config: KineticConfig
    public var history: HistoryControls
    public var configAvailable: Bool
    public var status: AgentStatus
    public var agentRunning = false
    public var section: SettingsSection? = .pointer
    fileprivate var hasLiveStatusWriter = false
    public fileprivate(set) var liveProfile: MouseProfileUse = .unavailable
    public fileprivate(set) var pendingProfile: PendingProfile?
    public fileprivate(set) var profileClickCutoff: TimeInterval = -.infinity
    public var registration: AgentRegistration = .notRegistered
    public var recovery = AgentRecovery()
    public var selectedMouseKey = KineticConfig.allMiceKey
    public var isOnboardingPresented = false
    public var askedPermissions: Set<Permission> = []
    public var alertMessage: String?
    fileprivate var reportedConfigReadFailure = false
    public var highlightedButton: Int?
    public var highlightGeneration = 0
    public var detectedButtons: Set<Int> = []
    public var shortcutNames: [String] = []

    public fileprivate(set) var buttonsVisible = false
    fileprivate var trackedButtonTest: BindingTest?
    public var buttonTest: BindingTest? { buttonTestAction == nil ? nil : trackedButtonTest }
    public fileprivate(set) var buttonTestCancellationID: UUID?
    public fileprivate(set) var buttonTestAction: KineticAction?
    fileprivate var testResultMissing = false

    fileprivate var canUseButtonTest: Bool {
        buttonsVisible && section == .buttons && hasLiveStatusWriter && status.writer != nil
            && banner == nil && !config.paused && !isOnboardingPresented
    }

    private var hasPendingButtonTest: Bool { trackedButtonTest?.phase.isSettled == false }

    public var buttonTestCancellationMessage: String? {
        guard hasPendingButtonTest, buttonTestCancellationID == trackedButtonTest?.id else { return nil }
        return "Waiting for the previous test to end. Its action may still run. Wait before pressing a mouse button."
    }

    public var isIdentifyingButtons: Bool {
        buttonsVisible && section == .buttons && isListening && !isOnboardingPresented
            && !(hasPendingButtonTest && buttonTestAction == nil)
            && !(hasPendingButtonTest && buttonTestAction?.category == .mouse && buttonTest?.phase != .requested
                 && buttonTest?.phase != .ready)
    }

    public var buttonTestMessage: String? {
        testResultMissing ? "No result received" : buttonTest?.phase.message
    }

    public func acceptsButtonTestUpdate(_ test: BindingTest) -> Bool {
        guard let current = trackedButtonTest else { return false }
        return current.id == test.id && current.writer == test.writer && current.mouse == test.mouse
            && current.button == test.button && current.issued == test.issued && current.phase.canObserve(test.phase)
    }

    public func shouldTimeOutButtonTest(_ test: BindingTest, now: UInt64) -> Bool {
        guard trackedButtonTest == test, !test.phase.isSettled else { return false }
        var deadline = test.deadline
        if test.phase == .confirmed, buttonTestCancellationID == test.id || buttonTestAction?.category == .mouse {
            // The agent may have installed an arm while mailbox reads were failing.
            deadline += min(BindingTest.armLifetime, UInt64.max - deadline)
        }
        return now >= deadline && now - deadline >= BindingTest.handshake
    }

    public func shouldWakeButtonTest(_ test: BindingTest) -> Bool {
        switch test.phase {
        case .cancelling: true
        case .requested, .confirmed: buttonTestCancellationID != test.id
        default: false
        }
    }

    public func canTestButton(_ button: Int) -> Bool {
        canUseButtonTest && !hasPendingButtonTest
            && config.isSelectableMouse(selectedMouseKey, devices: status.devices)
            && BindingTest.assignment(in: config, mouse: selectedMouseKey, button: button) != nil
    }

    public init(config: KineticConfig, status: AgentStatus, history: HistoryControls = .init(), configAvailable: Bool = true) {
        self.config = config
        self.history = history
        self.configAvailable = configAvailable
        self.status = status
    }

    public var snapshot: ConfigSnapshot { ConfigSnapshot(config: config, history: history) }

    public func confirmedProfile(from status: AgentStatus) -> MouseProfileUse {
        agentRunning ? status.confirmedProfile(config: config) : .unavailable
    }

    public var mouse: MouseProfile {
        config.mouseProfile(for: selectedMouseKey == KineticConfig.allMiceKey ? nil : selectedMouseKey)
    }

    public var externalMice: [DeviceInfo] {
        status.devices.filter { $0.kind == .mouse && config.isEnabled($0) }
    }

    public var externalKeyboards: [DeviceInfo] {
        status.devices.filter { $0.kind == .keyboard && config.isEnabled($0) }
    }

    public var savedMouseKeys: [String] {
        let connected = status.devices.filter { $0.kind == .mouse }.map(\.key)
        return config.mice.keys
            .filter { $0 != KineticConfig.allMiceKey && !connected.contains($0) }
            .sorted()
    }

    public var buttonRows: [Int] {
        var rows = Set(MouseButtons.standard)
        rows.formUnion(mouse.buttons.keys.compactMap(Int.init))
        rows.formUnion(detectedButtons.filter { $0 > 1 })
        return rows.filter { $0 >= 2 && $0 < Int.max }.sorted()
    }

    public var accessibilityGranted: Bool {
        agentRunning && status.accessibilityGranted
    }

    /// A running tap proves the agent can see input, because macOS also allows that through Accessibility.
    public var inputMonitoringGranted: Bool {
        agentRunning && (status.inputMonitoringGranted || status.eventTapActive)
    }

    /// Setup asks for these in order, and only once the agent is running to receive the request.
    public var nextPermissionToRequest: Permission? {
        guard agentRunning else { return nil }
        if !accessibilityGranted { return .accessibility }
        return inputMonitoringGranted ? nil : .inputMonitoring
    }

    public var isListening: Bool {
        agentRunning && status.eventTapActive
    }

    public var isAgentEnabled: Bool {
        config.agentEnabled
    }

    public var allowsAutomaticAgentStart: Bool {
        configAvailable && config.agentEnabled && !recovery.wasQuitByUser
    }

    public var banner: SettingsBanner? {
        if !config.agentEnabled {
            return !agentRunning && registration == .notRegistered ? .turnedOff : .startupOff(registration)
        }
        if registration == .requiresApproval { return .needsLoginItemApproval }
        if !agentRunning { return .notRunning }
        if !isListening || !accessibilityGranted { return .needsPermissions }
        return nil
    }

    public var actionGuidance: String? {
        guard hasLiveStatusWriter, agentRunning, banner == nil, !config.paused else { return nil }
        return status.actionFailure?.guidance
    }

    public var health: AgentHealth {
        if !agentRunning { return .notRunning }
        if config.paused { return .paused }
        return status.eventTapActive ? .active : .needsPermission
    }
}

public enum SettingsIntent: Sendable {
    case started
    case edit(ConfigEdit)
    case configLoaded(KineticConfig, history: HistoryControls = .init())
    case configReadFailed(String?)
    case committed(ConfigSnapshot, change: ConfigChange)
    case statusLoaded(AgentStatus, live: Bool = false)
    case agentObserved(isRunning: Bool, registration: AgentRegistration, now: TimeInterval = ProcessInfo.processInfo.systemUptime)
    case agentQuitByUser
    case repairFinished(didRegister: Bool)

    case selectMouse(String, now: TimeInterval = ProcessInfo.processInfo.systemUptime)
    case selectSection(SettingsSection?, now: TimeInterval)
    case openProfile(now: TimeInterval = ProcessInfo.processInfo.systemUptime)
    case beginProfile(UUID, purpose: ProfilePurpose, deadline: TimeInterval)
    case expireProfile(UUID, now: TimeInterval = ProcessInfo.processInfo.systemUptime)
    case confirmProfile(UUID, AgentStatus, now: TimeInterval)
    case buttonsScreenAppeared
    case buttonsScreenDisappeared
    case buttonPressed(Int)
    case testButton(mouse: String, button: Int, expected: KineticAction, id: UUID, now: UInt64)
    case testChanged(BindingTest)
    case cancelButtonTest
    case testUnavailable(UUID, missingResult: Bool = true)
    case highlightExpired(generation: Int)

    case presentOnboarding
    case onboardingDismissed
    case finishOnboarding(OnboardingChoices)

    case setAgentEnabled(Bool)
    case restartAgent
    case openLoginItems
    case requestPermission(Permission)
    case askNextPermission
    case permissionsGranted
    case checkStatus
    case reapply

    case exportSettings
    case importSettings
    case imported(KineticConfig, expected: ConfigSnapshot)
    case resetToDefaults(expected: ConfigSnapshot)
    case restore(RecoveryAction)
    case failed(String)
    case registrationFailed(String)
    case alertDismissed
    case shortcutNamesLoaded([String])
}

public enum SettingsEffect: Equatable, Sendable {
    case requestProfile
    case discardProfile(TimeInterval)
    case startObserving
    case ensureAgentRunning
    case persist(ConfigEdit)
    case commit(ConfigChange)
    case setRegistered(Bool)
    case restartAgent
    case repairAgent(mayRelaunch: Bool, mayRegister: Bool)
    case openLoginItems
    case requestPermission(Permission)
    case bringAppForward
    case checkStatus
    case reapply
    case startLearning
    case beginButtonTest(BindingTest)
    case confirmButtonTest(UUID)
    case cancelButtonTest(UUID)
    case finishButtonTest(UUID)
    case stopLearning
    case clearHighlight(generation: Int)
    case exportSettings(KineticConfig)
    case importSettings
    case loadShortcutNames
}

public enum SettingsReducer: Reducer {
    public static func reduce(_ state: inout SettingsState, _ intent: SettingsIntent) -> [SettingsEffect] {
        let previousConfig = state.config
        let wasIdentifying = state.isIdentifyingButtons
        var effects = reduceIntent(&state, intent)
        if let test = state.buttonTest,
           !state.canUseButtonTest || state.status.writer != test.writer || state.selectedMouseKey != test.mouse
           || previousConfig != state.config || intentRestartsAgent(intent)
           || !test.isSelectable(in: state.config, devices: state.status.devices) {
            state.buttonTestAction = nil
            state.testResultMissing = false
            if test.phase.isSettled {
                state.trackedButtonTest = nil
            } else {
                effects.insert(.cancelButtonTest(test.id), at: 0)
            }
        }
        for effect in effects {
            if case let .cancelButtonTest(id) = effect, let test = state.trackedButtonTest,
               test.id == id, !test.phase.isSettled {
                state.buttonTestCancellationID = id
            }
        }
        if wasIdentifying != state.isIdentifyingButtons {
            let effect: SettingsEffect = state.isIdentifyingButtons ? .startLearning : .stopLearning
            if !effects.contains(effect) { effects.append(effect) }
        }
        return effects
    }

    private static func reduceIntent(_ state: inout SettingsState, _ intent: SettingsIntent) -> [SettingsEffect] {
        switch intent {
        case .started:
            state.isOnboardingPresented = !state.config.onboardingDone
            return [.startObserving, .loadShortcutNames] + (state.allowsAutomaticAgentStart ? [.ensureAgentRunning] : [])

        case let .edit(edit):
            return [.persist(edit)]

        case let .committed(snapshot, change):
            if case .replace = change { state.selectedMouseKey = KineticConfig.allMiceKey }
            // The login item handler owns registration, including rollback.
            if case .edit(.setAgentEnabled) = change { state.configAvailable = true }
            return reduceIntent(&state, .configLoaded(snapshot.config, history: snapshot.history))

        case let .configLoaded(config, history):
            let needsEnsure = !state.configAvailable && !state.agentRunning && state.registration != .enabled
            state.reportedConfigReadFailure = false
            state.configAvailable = true
            state.history = history
            if config != state.config {
                state.config = config
                invalidateProfileIfChanged(&state)
                reconcileSelection(&state)
            }
            return needsEnsure && state.allowsAutomaticAgentStart ? [.ensureAgentRunning] : []

        case let .configReadFailed(message):
            state.configAvailable = false
            state.recovery.downPolls = 0
            guard let message, !state.reportedConfigReadFailure, state.alertMessage == nil else { return [] }
            state.reportedConfigReadFailure = true
            state.alertMessage = message
            return []

        case let .statusLoaded(status, live):
            state.status = status
            state.hasLiveStatusWriter = live && state.agentRunning
            state.liveProfile = state.hasLiveStatusWriter ? state.confirmedProfile(from: status) : .unavailable
            reconcileSelection(&state)
            return []

        case let .agentObserved(isRunning, registration, now):
            if !isRunning && state.agentRunning {
                state.pendingProfile = nil
                state.profileClickCutoff = max(state.profileClickCutoff, now)
                state.hasLiveStatusWriter = false
                state.liveProfile = .unavailable
            }
            state.agentRunning = isRunning
            state.registration = registration
            return recover(&state)

        case .agentQuitByUser:
            state.recovery.wasQuitByUser = true
            state.agentRunning = false
            state.pendingProfile = nil
            state.hasLiveStatusWriter = false
            state.liveProfile = .unavailable
            return []

        case let .repairFinished(didRegister):
            state.recovery.isRepairing = false
            state.recovery.downPolls = 0
            if didRegister {
                state.recovery.registrations += 1
            }
            return []

        case let .selectMouse(key, now):
            state.selectedMouseKey = key
            return discardNavigation(&state, now: now)

        case let .selectSection(section, now):
            guard section != state.section else { return [] }
            state.section = section
            return discardNavigation(&state, now: now)

        case let .openProfile(now):
            return discardNavigation(&state, now: now) + [.requestProfile]

        case let .beginProfile(id, purpose, deadline):
            guard state.agentRunning else { return [] }
            if purpose == .refresh, let pending = state.pendingProfile, pending.purpose != .refresh { return [] }
            if case let .menu(request) = purpose {
                guard request.clickedAt > state.profileClickCutoff else { return [] }
                if case let .menu(previous) = state.pendingProfile?.purpose,
                   request.id == previous.id || request.clickedAt < previous.clickedAt { return [] }
            }
            state.pendingProfile = PendingProfile(id: id, purpose: purpose, deadline: deadline)
            return []

        case let .expireProfile(id, _):
            guard let pending = state.pendingProfile, pending.id == id else { return [] }
            finishProfile(&state, pending: pending)
            state.hasLiveStatusWriter = false
            state.liveProfile = .unavailable
            return []

        case let .confirmProfile(id, status, now):
            guard state.agentRunning, let pending = state.pendingProfile, pending.id == id else { return [] }
            guard now < pending.deadline else { return reduceIntent(&state, .expireProfile(id, now: now)) }
            finishProfile(&state, pending: pending)
            _ = reduceIntent(&state, .statusLoaded(status, live: true))
            guard pending.purpose != .refresh, !state.isOnboardingPresented, let key = state.liveProfile.key else { return [] }
            state.selectedMouseKey = key
            if case .menu = pending.purpose { state.section = .scrolling }
            return []

        case .buttonsScreenAppeared:
            state.buttonsVisible = true
            return []

        case .buttonsScreenDisappeared:
            state.buttonsVisible = false
            return []

        case let .testButton(mouse, button, expected, id, now):
            guard state.selectedMouseKey == mouse, state.canTestButton(button), let writer = state.status.writer else { return [] }
            let test = BindingTest(id: id, writer: writer, mouse: mouse, button: button, issued: now)
            guard test.assignment(in: state.config) == expected else { return [] }
            state.trackedButtonTest = test
            state.buttonTestAction = expected
            state.testResultMissing = false
            return [.beginButtonTest(test)]

        case let .testChanged(test):
            guard state.acceptsButtonTestUpdate(test) else { return [] }
            state.trackedButtonTest = test
            if test.phase == .ready, state.buttonTestCancellationID != test.id {
                return [.confirmButtonTest(test.id)]
            }
            guard test.phase.isSettled else { return [] }
            state.buttonTestCancellationID = nil
            if state.buttonTestAction == nil { state.trackedButtonTest = nil }
            return [.finishButtonTest(test.id)]

        case .cancelButtonTest:
            guard let test = state.buttonTest, test.phase.canCancel else { return [] }
            return [.cancelButtonTest(test.id)]

        case let .testUnavailable(id, missingResult):
            guard var test = state.trackedButtonTest, test.id == id, !test.phase.isSettled,
                  missingResult || state.buttonTest != nil else { return [] }
            test.phase = .unavailable
            state.buttonTestCancellationID = nil
            state.trackedButtonTest = state.buttonTestAction == nil ? nil : test
            state.testResultMissing = missingResult && state.buttonTestAction != nil
            return missingResult ? [.cancelButtonTest(id), .finishButtonTest(id)] : [.finishButtonTest(id)]

        case let .buttonPressed(button):
            state.detectedButtons.insert(button)
            state.highlightedButton = button
            state.highlightGeneration += 1
            return [.clearHighlight(generation: state.highlightGeneration)]

        case let .highlightExpired(generation):
            if generation == state.highlightGeneration {
                state.highlightedButton = nil
            }
            return []

        case .presentOnboarding:
            state.isOnboardingPresented = true
            return []

        case .onboardingDismissed:
            state.isOnboardingPresented = false
            state.askedPermissions = []
            return []

        case let .finishOnboarding(choices):
            state.isOnboardingPresented = false
            state.askedPermissions = []
            // Choices only count on first run, so "Show setup again" can't overwrite later changes.
            return [.persist(.completeOnboarding(state.config.onboardingDone ? nil : choices))]

        case let .setAgentEnabled(isEnabled):
            state.recovery.wasQuitByUser = false
            return [.setRegistered(isEnabled)]

        case .restartAgent:
            guard state.registration == .enabled else {
                return reduceIntent(&state, .setAgentEnabled(true))
            }
            state.recovery.wasQuitByUser = false
            return [.restartAgent]

        case .openLoginItems:
            return [.openLoginItems]

        case let .requestPermission(permission):
            return [.requestPermission(permission)]

        case .askNextPermission:
            guard let next = state.nextPermissionToRequest, state.askedPermissions.insert(next).inserted else {
                return []
            }
            return [.requestPermission(next)]

        case .permissionsGranted:
            return state.askedPermissions.isEmpty ? [] : [.bringAppForward]

        case .checkStatus:
            return [.checkStatus]

        case .reapply:
            return [.reapply]

        case .exportSettings:
            return [.exportSettings(state.config)]

        case .importSettings:
            return [.importSettings]

        case let .imported(config, expected):
            return [.commit(.replace(config, kind: .importSettings, expected: expected))]

        case let .resetToDefaults(expected):
            return [.commit(.replace(KineticConfig(), kind: .reset, expected: expected))]

        case let .restore(action):
            return [.commit(.restore(action))]

        case let .failed(message):
            state.alertMessage = message
            return []

        case let .registrationFailed(message):
            state.alertMessage = message
            // The switch follows the login item the handler just read without attempting registration again.
            let isRegistered = state.registration == .enabled || state.registration == .requiresApproval
            guard isRegistered != state.config.agentEnabled else { return [] }
            return [.persist(.setAgentEnabled(isRegistered))]

        case .alertDismissed:
            state.alertMessage = nil
            return []

        case let .shortcutNamesLoaded(names):
            state.shortcutNames = names
            return []
        }
    }

    private static func intentRestartsAgent(_ intent: SettingsIntent) -> Bool {
        if case .restartAgent = intent { return true }
        return false
    }

    private static func discardNavigation(_ state: inout SettingsState, now: TimeInterval) -> [SettingsEffect] {
        if state.pendingProfile?.purpose != .refresh { state.pendingProfile = nil }
        state.profileClickCutoff = max(state.profileClickCutoff, now)
        return [.discardProfile(state.profileClickCutoff)]
    }

    private static func finishProfile(_ state: inout SettingsState, pending: PendingProfile) {
        state.pendingProfile = nil
        if case let .menu(request) = pending.purpose {
            state.profileClickCutoff = max(state.profileClickCutoff, request.clickedAt)
        }
    }

    private static func invalidateProfileIfChanged(_ state: inout SettingsState) {
        if state.liveProfile != state.confirmedProfile(from: state.status) { state.liveProfile = .unavailable }
    }

    private static func reconcileSelection(_ state: inout SettingsState) {
        let key = state.selectedMouseKey
        guard key != KineticConfig.allMiceKey else { return }
        let isSelectable = state.externalMice.contains { $0.key == key } || state.config.mice[key] != nil
        let isHidden = state.config.hiddenDevices.contains(key)
        if !isSelectable || isHidden {
            state.selectedMouseKey = KineticConfig.allMiceKey
        }
    }

    private static func recover(_ state: inout SettingsState) -> [SettingsEffect] {
        if state.agentRunning {
            state.recovery = AgentRecovery()
            return []
        }
        guard state.allowsAutomaticAgentStart, state.registration == .enabled else {
            state.recovery.downPolls = 0
            return []
        }

        state.recovery.downPolls += 1
        guard state.recovery.downPolls >= AgentRecovery.pollsBeforeRepair, !state.recovery.isRepairing else {
            return []
        }
        state.recovery.isRepairing = true
        return [
            .repairAgent(
                mayRelaunch: state.recovery.registrations >= 1,
                mayRegister: state.recovery.registrations < AgentRecovery.maxRegistrations
            ),
        ]
    }
}
