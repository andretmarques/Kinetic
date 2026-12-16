import CoreFoundation
import Foundation

/// One entry of System Settings' keyboard shortcuts, read from the `com.apple.symbolichotkeys` plist.
public enum SymbolicHotkeyBinding: Equatable, Sendable {
    case combo(KeyCombo)
    case doubleTap(keyCode: UInt16, mask: UInt64)
    /// Turned off in System Settings. Suppresses the default key combo.
    case disabled

    private static let modifierMask = KeyCombo.shift | KeyCombo.control | KeyCombo.option | KeyCombo.command | KeyCombo.fn

    /// Nil when the entry can't be read, so the caller keeps its fallback.
    public init?(plistEntry: Any) {
        guard
            let entry = plistEntry as? [String: Any],
            let isEnabled = Self.enabled(entry["enabled"])
        else {
            return nil
        }
        guard isEnabled else {
            self = .disabled
            return
        }
        guard
            let value = entry["value"] as? [String: Any],
            let rawParameters = value["parameters"] as? [Any]
        else {
            return nil
        }

        let parameters = rawParameters.compactMap(Self.integer)
        guard parameters.count == rawParameters.count else { return nil }

        let type = value["type"]
        if type as? String == "modifier" {
            guard let mask = parameters.first, mask >= 0,
                  let keyCode = Self.modifierKeyCode(mask: mask) else { return nil }
            self = .doubleTap(keyCode: keyCode, mask: UInt64(mask))
            return
        }
        guard type == nil || type as? String == "standard" else { return nil }
        guard parameters.count >= 3, (0..<0xFFFF).contains(parameters[1]), parameters[2] >= 0 else {
            return nil
        }
        self = .combo(KeyCombo(keyCode: UInt16(parameters[1]), modifiers: UInt64(parameters[2]) & Self.modifierMask))
    }

    private static func enabled(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        switch integer(number) {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    private static func integer(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(unsafeBitCast(number, to: CFNumber.self)) else { return nil }
        return Int(number.stringValue)
    }

    private static func modifierKeyCode(mask: Int) -> UInt16? {
        switch UInt64(mask) {
        case KeyCombo.shift: 56
        case KeyCombo.control: 59
        case KeyCombo.option: 58
        case KeyCombo.command: 55
        case KeyCombo.fn: 63
        default: nil
        }
    }
}
