import Foundation
import Testing
@testable import KineticDomain

@Suite struct SymbolicHotkeyBindingTests {
    @Test func enabledShortcutIsRead() {
        let entry: [String: Any] = ["enabled": true, "value": ["parameters": [65535, 123, 262144], "type": "standard"]]
        #expect(SymbolicHotkeyBinding(plistEntry: entry) == .combo(KeyCombo(keyCode: 123, modifiers: KeyCombo.control)))
    }

    @Test func modifierDoubleTapIsRead() {
        let entry: [String: Any] = ["enabled": 1, "value": ["parameters": [262144], "type": "modifier"]]
        #expect(SymbolicHotkeyBinding(plistEntry: entry) == .doubleTap(keyCode: 59, mask: KeyCombo.control))
    }

    @Test func turnedOffEntryIsDisabled() {
        let value: [String: Any] = ["parameters": [65535, 123, 262144], "type": "standard"]
        let offAsBool: [String: Any] = ["enabled": false, "value": value]
        let offAsInt: [String: Any] = ["enabled": 0, "value": value]
        #expect(SymbolicHotkeyBinding(plistEntry: offAsBool) == .disabled)
        #expect(SymbolicHotkeyBinding(plistEntry: offAsInt) == .disabled)
    }

    @Test func flagOnlyTurnedOffEntryIsDisabled() {
        let entry: [String: Any] = ["enabled": false]
        #expect(SymbolicHotkeyBinding(plistEntry: entry) == .disabled)
    }

    @Test func unreadableEntryIsNil() {
        let noFlag: [String: Any] = ["value": ["parameters": [65535, 123, 262144], "type": "standard"]]
        #expect(SymbolicHotkeyBinding(plistEntry: noFlag) == nil)
        #expect(SymbolicHotkeyBinding(plistEntry: "junk") == nil)
    }
}

extension SymbolicHotkeyBindingTests {
    @Test func strictHotkeyFlags() throws {
        func parse(_ entry: [String: Any]) throws -> SymbolicHotkeyBinding? {
            let data = try PropertyListSerialization.data(fromPropertyList: entry, format: .xml, options: 0)
            return SymbolicHotkeyBinding(plistEntry: try PropertyListSerialization.propertyList(from: data, format: nil))
        }

        let standard = ["parameters": [65535, 19, 2359296]]
        for flag: Any in [false, 0] {
            #expect(try parse(["enabled": flag]) == .disabled)
        }
        for flag: Any in [true, 1] {
            #expect(try parse(["enabled": flag, "value": standard]) == .combo(KeyCombo(keyCode: 19, modifiers: KeyCombo.control)))
        }
        for flag: Any in ["0", "1", -1, 2, 0.0, 1.0] {
            #expect(try parse(["enabled": flag, "value": standard]) == nil)
        }
        #expect(try parse(["value": standard]) == nil)

        for type: Any in [false, 0, "", "unknown"] {
            let value: [String: Any] = ["type": type, "parameters": [65535, 19, 2359296]]
            #expect(try parse(["enabled": true, "value": value]) == nil)
        }

        for parameters: [Any] in [[true, 19, 0], [65535, 19.0, 0], [65535, false, 0],
                                  [65535, 19, 0.0], [65535, 19, -1], [65535, 19], [65535, 65535, 0]] {
            #expect(try parse(["enabled": true, "value": ["parameters": parameters]]) == nil)
        }

        let taps: [(UInt64, UInt16)] = [(KeyCombo.shift, 56), (KeyCombo.control, 59),
            (KeyCombo.option, 58), (KeyCombo.command, 55), (KeyCombo.fn, 63)]
        for (mask, key) in taps {
            #expect(try parse(["enabled": true, "value": ["type": "modifier", "parameters": [Int(mask)]]])
                == .doubleTap(keyCode: key, mask: mask))
        }

        for mask in [-1, 0, 0x200000, Int(KeyCombo.control | KeyCombo.shift), Int(KeyCombo.control) | 0x200000] {
            #expect(try parse(["enabled": true, "value": ["type": "modifier", "parameters": [mask, 19, 0]]]) == nil)
        }
        for subset in 0..<32 {
            let mask = taps.enumerated().reduce(UInt64(0)) { mask, tap in
                subset & (1 << tap.offset) == 0 ? mask : mask | tap.element.0
            }
            for extra in [0, 0x200000] {
                let parameters = [65535, 19, Int(mask) | extra]
                let binding = SymbolicHotkeyBinding.combo(KeyCombo(keyCode: 19, modifiers: mask))
                #expect(try parse(["enabled": true, "value": ["parameters": parameters]]) == binding)
                #expect(try parse(["enabled": true, "value": ["type": "standard", "parameters": parameters]]) == binding)
            }
        }
    }
}
