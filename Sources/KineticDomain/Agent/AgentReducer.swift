public struct AgentState: Equatable, Sendable {
    public var config: KineticConfig
    public var history: HistoryControls
    public var menuError: String?
    var configReadError: String?
    public var devices: [DeviceInfo] = []
    public var accessibilityGranted = false
    public var inputMonitoringGranted = false
    public var tapActive = false
    public var fnLocked = false
    public var secureInputOn = false
    public var publishedStatus: AgentStatus?
    public var actionFailure: ActionFailure?

    public init(config: KineticConfig, history: HistoryControls = .init()) {
        self.config = config
        self.history = history
    }

    public var status: AgentStatus {
        var status = AgentStatus(
            eventTapActive: tapActive,
            accessibilityGranted: accessibilityGranted,
            inputMonitoringGranted: inputMonitoringGranted,
            devices: devices,
            fnLocked: fnLocked,
            secureInputOn: secureInputOn
        )
        status.profile = profile
        status.actionFailure = actionFailure
        return status
    }

    public var profile: MouseProfileUse {
        guard tapActive else { return .unavailable }
        return config.paused ? .paused : config.mouseProfileUse(devices: devices)
    }

    public var inputRules: InputRules {
        InputRules(config: config, devices: devices)
    }

    public var activeMouseKey: String {
        config.activeMouseProfileKey(devices: devices)
    }

    /// Pointer settings apply per mouse, so with several mice a menu change also reaches each connected one with its own profile.
    public var pointerMouseKeys: [String] {
        guard activeMouseKey == KineticConfig.allMiceKey else { return [activeMouseKey] }
        let profiled = devices.filter { $0.kind == .mouse && config.isEnabled($0) && config.mice[$0.key] != nil }
        return [KineticConfig.allMiceKey] + profiled.map(\.key)
    }
}

public enum AgentIntent: Sendable {
    case started
    case configLoaded(KineticConfig, history: HistoryControls = .init())
    case configReadFailed(String)
    case menuFinished(ConfigSnapshot?, error: String? = nil)
    case relaunchDeferred
    case devicesChanged([DeviceInfo])
    case reapplyRequested
    case statusObserved(accessibility: Bool, inputMonitoring: Bool, tapActive: Bool, fnLocked: Bool, secureInputOn: Bool)
    case actionFailureChanged(ActionFailure?)
    case permissionRequested(Permission)
    case appRemoved
    case menu(MenuBarCommand)
}

public enum AgentEffect: Equatable, Sendable {
    case applySettings(KineticConfig, keyboards: [KeyboardMapping], rules: InputRules, force: Bool)
    case scheduleReapply
    case publish(AgentStatus)
    case persist(ConfigChange)
    case renderMenu
    case requestPermission(Permission)
    case openSettings
    case openProfile
    case relaunch
    case stop
    case quit
}

public enum AgentReducer: Reducer {
    public static func reduce(_ state: inout AgentState, _ intent: AgentIntent) -> [AgentEffect] {
        switch intent {
        case .started:
            return [apply(state, force: true), .renderMenu]

        case let .configLoaded(config, history):
            let clearedVisibleError = state.configReadError != nil && state.menuError == nil
            state.configReadError = nil
            if config == state.config {
                guard history != state.history || clearedVisibleError else { return [] }
                state.history = history
                return [.renderMenu]
            }
            return reconcile(config, history: history, state: &state)

        case let .configReadFailed(message):
            guard state.configReadError != message else { return [] }
            state.configReadError = message
            return state.menuError == nil ? [.renderMenu] : []

        case let .menuFinished(snapshot, error):
            state.menuError = error
            guard let snapshot else { return reduce(&state, .relaunchDeferred) }
            state.configReadError = nil
            if error == nil, snapshot.config == state.config {
                state.history = snapshot.history
                return [.renderMenu]
            }
            return reconcile(snapshot.config, history: snapshot.history, state: &state)

        case .relaunchDeferred:
            return [apply(state, force: false), .renderMenu] + publishIfChanged(&state)

        case let .devicesChanged(devices):
            guard devices != state.devices else { return [] }
            state.devices = devices
            return [apply(state, force: false), .scheduleReapply, .renderMenu] + publishIfChanged(&state)

        case .reapplyRequested:
            return [apply(state, force: true)]

        case let .statusObserved(accessibility, inputMonitoring, tapActive, fnLocked, secureInputOn):
            state.accessibilityGranted = accessibility
            state.inputMonitoringGranted = inputMonitoring
            let lockChanged = state.fnLocked != fnLocked
            let menuChanged = state.tapActive != tapActive || lockChanged || state.secureInputOn != secureInputOn
            state.tapActive = tapActive
            state.fnLocked = fnLocked
            state.secureInputOn = secureInputOn
            // The F-key remap lives in the keyboard's HID mapping, so flipping the mode has to rewrite it.
            return (lockChanged ? [apply(state, force: false)] : [])
                + (menuChanged ? [.renderMenu] : [])
                + publishIfChanged(&state)

        case let .actionFailureChanged(failure):
            guard state.actionFailure != failure else { return [] }
            state.actionFailure = failure
            return publishIfChanged(&state)

        case let .permissionRequested(permission):
            return [.requestPermission(permission)]

        case .appRemoved:
            return [.stop]

        case let .menu(command):
            return handleMenu(command, state: state)
        }
    }

    private static func handleMenu(_ command: MenuBarCommand, state: AgentState) -> [AgentEffect] {
        let mouse = state.activeMouseKey
        let profile = state.config.mouseProfile(for: mouse)

        switch command {
        case .togglePause:
            return edit([.setPaused(!state.config.paused)])
        case .toggleReverseScroll:
            return edit([.setReverseVertical(mouse: mouse, !profile.scroll.reverseVertical)])
        case .toggleAcceleration:
            let turnsOn = profile.pointer.acceleration == .off
            return edit(state.pointerMouseKeys.map { key in
                .setAcceleration(mouse: key, turnsOn ? onMode(state.config.mouseProfile(for: key).pointer) : .off)
            })
        case .toggleFunctionKeys:
            let mode: FKeyMode = state.config.keyboard.fKeyMode == .mac ? .standard : .mac
            return edit([.setFKeyMode(mode)])
        case let .setPointerSpeed(speed):
            return edit(state.pointerMouseKeys.map { .setPointerSpeed(mouse: $0, speed) })
        case let .restore(action):
            return [.persist(.restore(action))]
        case .openSettings:
            return [.openSettings]
        case .openProfile:
            return state.profile.key == nil ? [] : [.openProfile]
        case .quit:
            return [.quit]
        }
    }

    private static func edit(_ edits: [ConfigEdit]) -> [AgentEffect] {
        [.persist(.menu(edits))]
    }

    private static func reconcile(_ config: KineticConfig, history: HistoryControls, state: inout AgentState) -> [AgentEffect] {
        let iconChanged = config.showMenuBarIcon != state.config.showMenuBarIcon
        state.config = config
        state.history = history
        return iconChanged ? [.relaunch] : reduce(&state, .relaunchDeferred)
    }

    /// The config doesn't keep the mode from before "off", but the curve only moves in Custom mode.
    // shortcut: a macOS-mode profile whose curve was moved comes back as Custom, and a Custom profile at the default curve comes back as macOS; store the last mode if users notice.
    private static func onMode(_ pointer: PointerSettings) -> AccelerationMode {
        guard pointer.acceleration == .off else { return pointer.acceleration }
        return pointer.curve == PointerSettings().curve ? .system : .custom
    }

    private static func apply(_ state: AgentState, force: Bool) -> AgentEffect {
        let keyboards = state.devices
            .filter { $0.kind == .keyboard && state.config.isEnabled($0) }
            .map { KeyboardMapping(device: $0, config: state.config, fnLocked: state.fnLocked) }
        return .applySettings(state.config, keyboards: keyboards, rules: state.inputRules, force: force)
    }

    private static func publishIfChanged(_ state: inout AgentState) -> [AgentEffect] {
        let status = state.status
        guard status != state.publishedStatus else { return [] }
        state.publishedStatus = status
        return [.publish(status)]
    }
}
