import Foundation
import Testing
@testable import KineticDomain

@Suite struct KineticConfigDecodingTests {
    private func decode(_ json: String) throws -> KineticConfig {
        try JSONDecoder().decode(KineticConfig.self, from: Data(json.utf8))
    }

    @Test func rememberedModeSurvivesSaving() throws {
        var config = KineticConfig()
        config.mice["*"]?.pointer.acceleration = .custom
        config.mice["*"]?.pointer.acceleration = .off
        let data = try JSONEncoder().encode(config)
        #expect(String(decoding: data, as: UTF8.self).contains(#""enabledMode":"custom""#))
        let loaded = try JSONDecoder().decode(KineticConfig.self, from: data)
        #expect(loaded == config)
        #expect(loaded.mice["*"]?.pointer.enabledMode == .custom)
    }

    @Test func olderPointerSettingsRememberAGuessedMode() throws {
        func remembered(_ pointer: String) throws -> AccelerationMode? {
            try decode(#"{"mice":{"*":{"pointer":"# + pointer + "}}}").mice["*"]?.pointer.enabledMode
        }
        #expect(try remembered(#"{"acceleration":"custom"}"#) == .custom)
        #expect(try remembered(#"{"acceleration":"off"}"#) == .system)
        #expect(try remembered(#"{"acceleration":"off","curve":1.0}"#) == .custom)
        #expect(try remembered(#"{"acceleration":"off","curve":1.0,"enabledMode":"off"}"#) == .custom)
        #expect(try remembered(#"{"acceleration":"off","enabledMode":"bogus"}"#) == .system)
        #expect(try remembered(#"{"acceleration":"off","curve":1.0,"enabledMode":"system"}"#) == .system)
        #expect(try remembered(#"{"acceleration":"custom","enabledMode":"system"}"#) == .custom)
    }

    @Test func unknownActionLosesOnlyThatMapping() throws {
        let config = try decode(#"{"mice":{"*":{"buttons":{"3":{"desktopNext":{}},"4":{"bogus":{}}}}}}"#)
        #expect(config.mice["*"]?.buttons == ["3": .desktopNext])
    }

    @Test func outOfRangeValuesAreClamped() throws {
        let config = try decode(#"{"mice":{"*":{"pointer":{"speed":99999,"curve":-4},"scroll":{"linesPerNotch":100000}}}}"#)
        #expect(config.mice["*"]?.pointer.speed == 20)
        #expect(config.mice["*"]?.pointer.curve == 0)
        #expect(config.mice["*"]?.scroll.linesPerNotch == 10)
    }

    @Test func allMiceProfileAlwaysExists() throws {
        #expect(try decode(#"{"mice":{}}"#).mice["*"] != nil)
    }

    @Test func badMouseEntryDropsOnlyThatEntry() throws {
        let kept = ["*": MouseProfile(pointer: PointerSettings(speed: 5))]
        #expect(try decode(#"{"mice":{"*":{"pointer":{"speed":5}},"x":null}}"#).mice == kept)
        #expect(try decode(#"{"mice":{"*":{"pointer":{"speed":5}},"x":3}}"#).mice == kept)
    }

    @Test func badKeyboardEntryDropsOnlyThatEntry() throws {
        let kept = ["k": KeyboardDeviceSettings(swapAltWin: true)]
        #expect(try decode(#"{"keyboards":{"k":{"swapAltWin":true},"x":null}}"#).keyboards == kept)
        #expect(try decode(#"{"keyboards":{"k":{"swapAltWin":true},"x":3}}"#).keyboards == kept)
    }

    @Test func miceThatIsNotADictionaryGivesDefaults() throws {
        let config = try decode(#"{"mice":3,"keyboards":3}"#)
        #expect(config.mice == KineticConfig().mice)
        #expect(config.keyboards.isEmpty)
    }

    @Test func missingMiceGivesTheAllMiceProfile() throws {
        #expect(try decode("{}").mice == KineticConfig().mice)
    }

    @Test func unknownFunctionKeyActionLosesOnlyThatMapping() throws {
        let config = try decode(#"{"keyboard":{"fKeyOverrides":{"1":{"mute":{}},"2":{"bogus":{}}}}}"#)
        #expect(config.keyboard.fKeyOverrides == ["1": .mute])
    }

    @Test func severalProfilesSurviveARoundTrip() throws {
        var config = KineticConfig()
        config.mice["mouse:1"] = MouseProfile(pointer: PointerSettings(speed: 3, acceleration: .off), buttons: ["3": .desktopNext])
        config.mice["mouse:2"] = MouseProfile(scroll: ScrollSettings(reverseVertical: true, linesPerNotch: 4))
        config.keyboards = ["keyboard:1": KeyboardDeviceSettings(swapAltWin: true), "keyboard:2": KeyboardDeviceSettings(macFunctionKeys: true)]
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(KineticConfig.self, from: data) == config)
    }

    @Test func agentStaysOnUnlessTurnedOff() throws {
        #expect(try decode("{}").agentEnabled)
        #expect(try !decode(#"{"agentEnabled":false}"#).agentEnabled)
    }

    @Test func noDefaultFunctionKeyDependsOnAUserShortcut() {
        for key in 1...12 {
            if case .runShortcut = KeyboardSettings.defaultMacAction(for: key) {
                Issue.record("F\(key) depends on a shortcut")
            }
        }
    }

    @Test func f6StaysAFunctionKeyByDefault() {
        #expect(InputRules(config: KineticConfig(), devices: []).functionKeyActions[6] == .passThrough)
    }
}

@Suite struct ConfigEditTests {
    private let mouse = "mouse:046d:0001"

    private func applying(_ edit: ConfigEdit, to config: KineticConfig = KineticConfig()) -> KineticConfig {
        var result = config
        edit.apply(to: &result)
        return result
    }

    @Test func accelerationEditsKeepTheEnabledMode() {
        var config = applying(.setAcceleration(mouse: mouse, .custom))
        config = applying(.setAcceleration(mouse: mouse, .off), to: config)
        #expect(config.mice[mouse]?.pointer.enabledMode == .custom)
        config = applying(.resetPointer(mouse: mouse), to: config)
        #expect(config.mice[mouse]?.pointer.enabledMode == .system)
    }

    @Test func firstEditOfAMouseStartsFromAllMice() {
        var base = KineticConfig()
        base.mice["*"]?.scroll.reverseVertical = true
        let config = applying(.setPointerSpeed(mouse: mouse, 3), to: base)
        #expect(config.mice[mouse]?.pointer.speed == 3)
        #expect(config.mice[mouse]?.scroll.reverseVertical == true)
        #expect(config.mice["*"]?.pointer.speed == 10)
    }

    @Test func clearingAButtonRemovesTheMapping() {
        let mapped = applying(.setButtonAction(mouse: "*", button: 3, .mute))
        #expect(mapped.mice["*"]?.buttons["3"] == .mute)
        let cleared = applying(.setButtonAction(mouse: "*", button: 3, nil), to: mapped)
        #expect(cleared.mice["*"]?.buttons["3"] == nil)
    }

    @Test func hidingADeviceCanBeUndone() {
        let hidden = applying(.setDeviceHidden(key: mouse, true))
        #expect(hidden.hiddenDevices == [mouse])
        #expect(applying(.setDeviceHidden(key: mouse, false), to: hidden).hiddenDevices.isEmpty)
    }

    @Test func editsToDifferentFieldsBothSurvive() {
        let first = applying(.setPaused(true))
        let both = applying(.setFKeyMode(.standard), to: first)
        #expect(both.paused)
        #expect(both.keyboard.fKeyMode == .standard)
    }

    @Test func onboardingAppliesChoices() {
        let choices = OnboardingChoices(accelerationOff: true, reverseScroll: true, desktopButtons: true, keyboards: ["keyboard:1"])
        let config = applying(.completeOnboarding(choices))
        #expect(config.onboardingDone)
        #expect(config.mice["*"]?.pointer.acceleration == .off)
        #expect(config.mice["*"]?.buttons["3"] == .desktopPrevious)
        #expect(config.keyboards["keyboard:1"]?.swapAltWin == true)
    }
}
