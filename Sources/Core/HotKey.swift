import Carbon.HIToolbox
import Foundation

enum HotKeyPreset: String, CaseIterable, Identifiable {
    case optionSpace
    case controlOptionSpace
    case shiftCommandSpace
    case controlSpace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .controlOptionSpace: return "⌃⌥ Space"
        case .shiftCommandSpace: return "⇧⌘ Space"
        case .controlSpace: return "⌃ Space"
        }
    }

    var keyLabels: [String] {
        switch self {
        case .optionSpace: return ["⌥", "Space"]
        case .controlOptionSpace: return ["⌃", "⌥", "Space"]
        case .shiftCommandSpace: return ["⇧", "⌘", "Space"]
        case .controlSpace: return ["⌃", "Space"]
        }
    }

    var keyCode: UInt32 { UInt32(kVK_Space) }

    var carbonModifiers: UInt32 {
        switch self {
        case .optionSpace: return UInt32(optionKey)
        case .controlOptionSpace: return UInt32(controlKey | optionKey)
        case .shiftCommandSpace: return UInt32(shiftKey | cmdKey)
        case .controlSpace: return UInt32(controlKey)
        }
    }
}

/// System-wide shortcut via Carbon's RegisterEventHotKey. Needs no
/// Accessibility permission, and only fires for the exact combination.
final class HotKey {
    nonisolated(unsafe) private static var handlerInstalled = false
    nonisolated(unsafe) static var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?

    /// Returns false if macOS or another app already owns the combination.
    @discardableResult
    func register(_ preset: HotKeyPreset) -> Bool {
        unregister()
        if !Self.handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.onPress?() }
                return noErr
            }, 1, &spec, nil, nil)
            Self.handlerInstalled = true
        }
        let id = EventHotKeyID(signature: OSType(0x5450_4945), id: 1) // "TPIE"
        let status = RegisterEventHotKey(preset.keyCode, preset.carbonModifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
