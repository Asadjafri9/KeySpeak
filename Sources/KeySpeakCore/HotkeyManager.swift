import ApplicationServices
import Cocoa
import Foundation

public final class HotkeyManager {
    public var binding: HotkeyBinding
    public var mode: HotkeyMode

    public var onPressStart: (() -> Void)?
    public var onReleaseStop: (() -> Void)?
    public var onToggle: (() -> Void)?
    public var onAccessibilityStatusChanged: ((Bool) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isModifierKeyHeld = false
    private var isRegularKeyHeld = false

    private var captureCompletion: ((HotkeyBinding) -> Void)?
    private var pendingCaptureModifierKeyCode: UInt16?
    private var captureUsedOtherKey = false

    public init(binding: HotkeyBinding, mode: HotkeyMode) {
        self.binding = binding
        self.mode = mode
    }

    deinit {
        stop()
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public func start() -> Bool {
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
                return manager.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            onAccessibilityStatusChanged?(false)
            return false
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        onAccessibilityStatusChanged?(true)
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        isModifierKeyHeld = false
        isRegularKeyHeld = false
    }

    public func startCapturingHotkey(completion: @escaping (HotkeyBinding) -> Void) {
        captureCompletion = completion
        pendingCaptureModifierKeyCode = nil
        captureUsedOtherKey = false
    }

    public func cancelCapturingHotkey() {
        captureCompletion = nil
        pendingCaptureModifierKeyCode = nil
        captureUsedOtherKey = false
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if captureCompletion != nil {
            return handleCaptureEvent(type: type, event: event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if binding.isModifierOnly {
            guard type == .flagsChanged, keyCode == binding.keyCode else {
                return Unmanaged.passUnretained(event)
            }
            let pressed = Self.isModifierKeyDown(keyCode: keyCode, flags: event.flags)
            if pressed && !isModifierKeyHeld {
                isModifierKeyHeld = true
                triggerStartOrToggle()
            } else if !pressed && isModifierKeyHeld {
                isModifierKeyHeld = false
                triggerReleaseIfHold()
            }
            return Unmanaged.passUnretained(event)
        }

        // Non-modifier key (with optional modifiers)
        let relevantModifiers = Self.relevantModifierMask(event.flags)

        if type == .keyDown {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if keyCode == binding.keyCode && relevantModifiers == binding.modifierFlags {
                if !isRepeat && !isRegularKeyHeld {
                    isRegularKeyHeld = true
                    triggerStartOrToggle()
                }
                return nil // Swallow keyDown so it doesn't type into active app
            }
        } else if type == .keyUp {
            if keyCode == binding.keyCode && isRegularKeyHeld {
                isRegularKeyHeld = false
                triggerReleaseIfHold()
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleCaptureEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if type == .keyDown {
            // Escape cancels capture
            if keyCode == 53 && Self.relevantModifierMask(event.flags) == 0 {
                cancelCapturingHotkey()
                return nil
            }

            captureUsedOtherKey = true
            pendingCaptureModifierKeyCode = nil

            let mods = Self.relevantModifierMask(event.flags)
            let name = Self.describeShortcut(keyCode: keyCode, modifierFlags: mods, isModifierOnly: false)
            let newBinding = HotkeyBinding(
                keyCode: keyCode,
                modifierFlags: mods,
                isModifierOnly: false,
                displayName: name
            )
            let completion = captureCompletion
            captureCompletion = nil
            DispatchQueue.main.async {
                completion?(newBinding)
            }
            return nil
        }

        if type == .flagsChanged {
            let isDown = Self.isModifierKeyDown(keyCode: keyCode, flags: event.flags)
            if isDown {
                pendingCaptureModifierKeyCode = keyCode
                captureUsedOtherKey = false
            } else if let pending = pendingCaptureModifierKeyCode, pending == keyCode, !captureUsedOtherKey {
                let name = Self.describeShortcut(keyCode: keyCode, modifierFlags: 0, isModifierOnly: true)
                let newBinding = HotkeyBinding(
                    keyCode: keyCode,
                    modifierFlags: 0,
                    isModifierOnly: true,
                    displayName: name
                )
                let completion = captureCompletion
                captureCompletion = nil
                pendingCaptureModifierKeyCode = nil
                DispatchQueue.main.async {
                    completion?(newBinding)
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func triggerStartOrToggle() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch self.mode {
            case .holdToTalk:
                self.onPressStart?()
            case .toggleToTalk:
                self.onToggle?()
            }
        }
    }

    private func triggerReleaseIfHold() {
        guard mode == .holdToTalk else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onReleaseStop?()
        }
    }

    // MARK: - Modifier & KeyCode helpers

    public static func relevantModifierMask(_ flags: CGEventFlags) -> UInt64 {
        let allowed: UInt64 =
            CGEventFlags.maskShift.rawValue |
            CGEventFlags.maskControl.rawValue |
            CGEventFlags.maskAlternate.rawValue |
            CGEventFlags.maskCommand.rawValue |
            CGEventFlags.maskSecondaryFn.rawValue
        return flags.rawValue & allowed
    }

    public static func isModifierKeyDown(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch keyCode {
        case 56: // Left Shift
            return (raw & 0x0000_0002) != 0 || (raw & CGEventFlags.maskShift.rawValue) != 0
        case 60: // Right Shift
            return (raw & 0x0000_0004) != 0 || (raw & CGEventFlags.maskShift.rawValue) != 0
        case 59: // Left Control
            return (raw & 0x0000_0001) != 0 || (raw & CGEventFlags.maskControl.rawValue) != 0
        case 62: // Right Control
            return (raw & 0x0000_2000) != 0 || (raw & CGEventFlags.maskControl.rawValue) != 0
        case 58: // Left Option
            return (raw & 0x0000_0020) != 0 || (raw & CGEventFlags.maskAlternate.rawValue) != 0
        case 61: // Right Option
            return (raw & 0x0000_0040) != 0 || (raw & CGEventFlags.maskAlternate.rawValue) != 0
        case 55: // Left Command
            return (raw & 0x0000_0008) != 0 || (raw & CGEventFlags.maskCommand.rawValue) != 0
        case 54: // Right Command
            return (raw & 0x0000_0010) != 0 || (raw & CGEventFlags.maskCommand.rawValue) != 0
        case 63: // Fn / Globe
            return (raw & CGEventFlags.maskSecondaryFn.rawValue) != 0
        default:
            return false
        }
    }

    public static func describeShortcut(keyCode: UInt16, modifierFlags: UInt64, isModifierOnly: Bool) -> String {
        if isModifierOnly {
            switch keyCode {
            case 61: return "Right Option (⌥)"
            case 58: return "Left Option (⌥)"
            case 54: return "Right Command (⌘)"
            case 55: return "Left Command (⌘)"
            case 62: return "Right Control (⌃)"
            case 59: return "Left Control (⌃)"
            case 60: return "Right Shift (⇧)"
            case 56: return "Left Shift (⇧)"
            case 63: return "Fn / Globe"
            default: return "Modifier (\(keyCode))"
            }
        }

        var parts: [String] = []
        if (modifierFlags & CGEventFlags.maskControl.rawValue) != 0 { parts.append("Control") }
        if (modifierFlags & CGEventFlags.maskAlternate.rawValue) != 0 { parts.append("Option") }
        if (modifierFlags & CGEventFlags.maskShift.rawValue) != 0 { parts.append("Shift") }
        if (modifierFlags & CGEventFlags.maskCommand.rawValue) != 0 { parts.append("Command") }
        if (modifierFlags & CGEventFlags.maskSecondaryFn.rawValue) != 0 { parts.append("Fn") }
        parts.append(keyName(for: keyCode))
        return parts.joined(separator: " + ")
    }

    public static func keyName(for keyCode: UInt16) -> String {
        let map: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`",
            51: "Delete", 53: "Escape",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 105: "F13", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
            118: "F4", 120: "F2", 122: "F1",
            123: "Left", 124: "Right", 125: "Down", 126: "Up"
        ]
        return map[keyCode] ?? "Key \(keyCode)"
    }
}
