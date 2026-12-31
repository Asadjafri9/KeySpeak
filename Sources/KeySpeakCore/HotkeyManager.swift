import ApplicationServices
import Cocoa
import Foundation

public final class HotkeyManager {
    private let stateLock = NSLock()
    private var _binding: HotkeyBinding
    private var _mode: HotkeyMode
    private var _holdLockDuration: TimeInterval

    public var binding: HotkeyBinding {
        get { stateLock.withLock { _binding } }
        set {
            let needsRestart: Bool = stateLock.withLock {
                _binding = newValue
                resetHeldStateLocked()
                let shouldBeListenOnly = (captureCompletion == nil && newValue.isModifierOnly)
                return isTapRunning && (currentTapIsListenOnly != shouldBeListenOnly)
            }
            if needsRestart {
                _ = start()
            }
        }
    }

    public var mode: HotkeyMode {
        get { stateLock.withLock { _mode } }
        set {
            stateLock.withLock {
                _mode = newValue
                resetHeldStateLocked()
            }
        }
    }

    public var holdLockDuration: TimeInterval {
        get { stateLock.withLock { _holdLockDuration } }
        set { stateLock.withLock { _holdLockDuration = newValue } }
    }

    public var onPressStart: (() -> Void)?
    public var onReleaseStop: (() -> Void)?
    public var onHoldLocked: (() -> Void)?
    public var onToggle: (() -> Void)?
    public var isSessionActive: (() -> Bool)?
    public var onAccessibilityStatusChanged: ((Bool) -> Void)?
    public var onCaptureCancelled: (() -> Void)?

    private final class TapResources {
        let tap: CFMachPort
        let source: CFRunLoopSource?
        let runLoop: CFRunLoop

        init(tap: CFMachPort, source: CFRunLoopSource?, runLoop: CFRunLoop) {
            self.tap = tap
            self.source = source
            self.runLoop = runLoop
        }
    }

    private var eventTap: CFMachPort?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapStoppedSemaphore: DispatchSemaphore?
    private var watchdogTimer: CFRunLoopTimer?
    private var isTapRunning = false
    private var currentTapIsListenOnly = false

    private var isModifierKeyHeld = false
    private var isRegularKeyHeld = false
    private var observedKeyStateDownOnPress = false
    private var isHandsFreeLocked = false
    private var suppressNextReleaseStop = false
    private var pendingHoldWorkItem: DispatchWorkItem?
    private var longPressGeneration: UInt64 = 0

    private var captureCompletion: ((HotkeyBinding) -> Void)?
    private var pendingCaptureModifierKeyCode: UInt16?
    private var captureUsedOtherKey = false

    public init(binding: HotkeyBinding, mode: HotkeyMode, holdLockDuration: TimeInterval = 1.5) {
        self._binding = binding
        self._mode = mode
        self._holdLockDuration = holdLockDuration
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

        let listenOnly = stateLock.withLock {
            captureCompletion == nil && _binding.isModifierOnly
        }

        let startedSemaphore = DispatchSemaphore(value: 0)
        let stoppedSemaphore = DispatchSemaphore(value: 0)
        var didStart = false

        let thread = Thread { [weak self] in
            let mask: CGEventMask =
                (1 << CGEventType.keyDown.rawValue) |
                (1 << CGEventType.keyUp.rawValue) |
                (1 << CGEventType.flagsChanged.rawValue)

            let resources: TapResources? = {
                guard let self else { return nil }
                let selfPtr = Unmanaged.passUnretained(self).toOpaque()
                let options: CGEventTapOptions = listenOnly ? .listenOnly : .defaultTap

                guard let tap = CGEvent.tapCreate(
                    tap: .cgSessionEventTap,
                    place: .headInsertEventTap,
                    options: options,
                    eventsOfInterest: mask,
                    callback: { proxy, type, event, refcon in
                        guard let refcon else { return Unmanaged.passUnretained(event) }
                        let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
                        return manager.handleEvent(proxy: proxy, type: type, event: event)
                    },
                    userInfo: selfPtr
                ) else {
                    self.stateLock.withLock {
                        self.isTapRunning = false
                        self.tapThread = nil
                        self.tapRunLoop = nil
                        self.tapStoppedSemaphore = nil
                    }
                    return nil
                }

                guard let rl = CFRunLoopGetCurrent() else {
                    self.stateLock.withLock {
                        self.isTapRunning = false
                        self.tapThread = nil
                        self.tapRunLoop = nil
                        self.tapStoppedSemaphore = nil
                    }
                    return nil
                }
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(rl, source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)

                self.stateLock.withLock {
                    self.eventTap = tap
                    self.tapRunLoop = rl
                    self.isTapRunning = true
                    self.currentTapIsListenOnly = listenOnly
                }
                return TapResources(tap: tap, source: source, runLoop: rl)
            }()

            guard let resources else {
                didStart = false
                startedSemaphore.signal()
                stoppedSemaphore.signal()
                DispatchQueue.main.async { [weak self] in
                    self?.onAccessibilityStatusChanged?(false)
                }
                return
            }

            didStart = true
            startedSemaphore.signal()
            DispatchQueue.main.async { [weak self] in
                self?.onAccessibilityStatusChanged?(true)
            }

            CFRunLoopRun()

            // Clean up local tap resources without requiring a strong self reference
            // (deinit -> stop() holds until stoppedSemaphore is signaled).
            self?.stateLock.withLock {
                self?.invalidateWatchdogTimerLocked()
                self?.eventTap = nil
                self?.tapRunLoop = nil
                self?.tapThread = nil
                self?.isTapRunning = false
            }
            CGEvent.tapEnable(tap: resources.tap, enable: false)
            CFMachPortInvalidate(resources.tap)
            if let source = resources.source {
                CFRunLoopRemoveSource(resources.runLoop, source, .commonModes)
            }

            stoppedSemaphore.signal()
        }

        thread.name = "com.keyspeak.hotkey-tap"
        thread.qualityOfService = QualityOfService.userInteractive

        stateLock.withLock {
            self.tapThread = thread
            self.tapStoppedSemaphore = stoppedSemaphore
        }

        thread.start()
        startedSemaphore.wait()

        if !didStart {
            stateLock.withLock {
                self.tapThread = nil
                self.tapStoppedSemaphore = nil
            }
        }
        return didStart
    }

    public func stop() {
        let (rl, runningThread, sem): (CFRunLoop?, Thread?, DispatchSemaphore?) = stateLock.withLock {
            resetHeldStateLocked()
            invalidateWatchdogTimerLocked()
            let rl = tapRunLoop
            let thread = tapThread
            let sem = tapStoppedSemaphore
            tapRunLoop = nil
            tapThread = nil
            tapStoppedSemaphore = nil
            isTapRunning = false
            return (rl, thread, sem)
        }

        if let rl {
            CFRunLoopStop(rl)
            CFRunLoopWakeUp(rl)
        }

        if let runningThread, runningThread !== Thread.current, let sem {
            _ = sem.wait(timeout: .now() + 1.0)
        }
    }

    public func startCapturingHotkey(completion: @escaping (HotkeyBinding) -> Void) {
        let needsRestartToActiveTap: Bool = stateLock.withLock {
            resetHeldStateLocked()
            captureCompletion = completion
            pendingCaptureModifierKeyCode = nil
            captureUsedOtherKey = false
            return isTapRunning && currentTapIsListenOnly
        }
        if needsRestartToActiveTap {
            _ = start()
        }
    }

    public func cancelCapturingHotkey() {
        let needsRestartToListenOnly: Bool = stateLock.withLock {
            captureCompletion = nil
            pendingCaptureModifierKeyCode = nil
            captureUsedOtherKey = false
            return isTapRunning && !currentTapIsListenOnly && _binding.isModifierOnly
        }
        if needsRestartToListenOnly {
            DispatchQueue.main.async { [weak self] in
                _ = self?.start()
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.onCaptureCancelled?()
        }
    }

    // MARK: - Event Tap Handling (runs on dedicated tap thread)

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let tapToEnable = stateLock.withLock { eventTap }
            if let tapToEnable {
                CGEvent.tapEnable(tap: tapToEnable, enable: true)
            }
            verifyHeldKeyStillDown()
            return Unmanaged.passUnretained(event)
        }

        let isCapturing = stateLock.withLock { captureCompletion != nil }
        if isCapturing {
            return handleCaptureEvent(type: type, event: event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        enum Action {
            case none
            case pressed
            case released
            case swallow
            case pressedAndSwallow
            case releasedAndSwallow
        }

        let action: Action = stateLock.withLock {
            if _binding.isModifierOnly {
                if type == .keyDown && isModifierKeyHeld {
                    // Cancel lock timer if user is typing a modifier+key shortcut
                    cancelPendingLongPressLocked()
                    return .none
                }
                guard type == .flagsChanged else {
                    return .none
                }
                if keyCode == _binding.keyCode {
                    let pressed = Self.isModifierKeyDown(keyCode: keyCode, flags: flags)
                    if pressed && !isModifierKeyHeld {
                        isModifierKeyHeld = true
                        observedKeyStateDownOnPress = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
                        startWatchdogTimerLocked()
                        return .pressed
                    } else if !pressed && isModifierKeyHeld {
                        isModifierKeyHeld = false
                        observedKeyStateDownOnPress = false
                        invalidateWatchdogTimerLocked()
                        return .released
                    }
                } else if isModifierKeyHeld && !Self.isModifierKeyDown(keyCode: _binding.keyCode, flags: flags) {
                    // Catch release if a combined flagsChanged event clears our modifier under another keyCode
                    isModifierKeyHeld = false
                    observedKeyStateDownOnPress = false
                    invalidateWatchdogTimerLocked()
                    return .released
                }
                return .none
            }

            // Non-modifier key (with optional modifiers)
            let relevantModifiers = Self.relevantModifierMask(flags)
            if type == .keyDown {
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                if keyCode == _binding.keyCode && relevantModifiers == _binding.modifierFlags {
                    if !isRepeat && !isRegularKeyHeld {
                        isRegularKeyHeld = true
                        startWatchdogTimerLocked()
                        return .pressedAndSwallow
                    }
                    return .swallow
                }
            } else if type == .keyUp {
                if keyCode == _binding.keyCode && isRegularKeyHeld {
                    isRegularKeyHeld = false
                    invalidateWatchdogTimerLocked()
                    return .releasedAndSwallow
                }
            }
            return .none
        }

        switch action {
        case .none:
            return Unmanaged.passUnretained(event)
        case .swallow:
            return nil
        case .pressed:
            handleHotkeyPressed()
            return Unmanaged.passUnretained(event)
        case .released:
            handleHotkeyReleased()
            return Unmanaged.passUnretained(event)
        case .pressedAndSwallow:
            handleHotkeyPressed()
            return nil
        case .releasedAndSwallow:
            handleHotkeyReleased()
            return nil
        }
    }

    private func handleCaptureEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if type == .keyDown {
            // Escape cancels capture
            if keyCode == 53 && Self.relevantModifierMask(event.flags) == 0 {
                cancelCapturingHotkey()
                return nil
            }

            let newBinding = HotkeyBinding(
                keyCode: keyCode,
                modifierFlags: Self.relevantModifierMask(event.flags),
                isModifierOnly: false,
                displayName: Self.describeShortcut(
                    keyCode: keyCode,
                    modifierFlags: Self.relevantModifierMask(event.flags),
                    isModifierOnly: false
                )
            )
            let completion: ((HotkeyBinding) -> Void)? = stateLock.withLock {
                captureUsedOtherKey = true
                pendingCaptureModifierKeyCode = nil
                let c = captureCompletion
                captureCompletion = nil
                return c
            }
            DispatchQueue.main.async {
                completion?(newBinding)
            }
            return nil
        }

        if type == .flagsChanged {
            let isDown = Self.isModifierKeyDown(keyCode: keyCode, flags: event.flags)
            let captured: (HotkeyBinding, ((HotkeyBinding) -> Void)?)? = stateLock.withLock {
                if isDown {
                    pendingCaptureModifierKeyCode = keyCode
                    captureUsedOtherKey = false
                    return nil
                } else if let pending = pendingCaptureModifierKeyCode, pending == keyCode, !captureUsedOtherKey {
                    let name = Self.describeShortcut(keyCode: keyCode, modifierFlags: 0, isModifierOnly: true)
                    let newBinding = HotkeyBinding(
                        keyCode: keyCode,
                        modifierFlags: 0,
                        isModifierOnly: true,
                        displayName: name
                    )
                    let c = captureCompletion
                    captureCompletion = nil
                    pendingCaptureModifierKeyCode = nil
                    return (newBinding, c)
                }
                return nil
            }

            if let (newBinding, completion) = captured {
                DispatchQueue.main.async { [weak self] in
                    completion?(newBinding)
                    guard let self else { return }
                    let needsRestart = self.stateLock.withLock {
                        let shouldBeListenOnly = (self.captureCompletion == nil && self._binding.isModifierOnly)
                        return self.isTapRunning && (self.currentTapIsListenOnly != shouldBeListenOnly)
                    }
                    if needsRestart {
                        _ = self.start()
                    }
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleHotkeyPressed() {
        let (currentMode, delay) = stateLock.withLock {
            (_mode, max(0.2, _holdLockDuration))
        }

        switch currentMode {
        case .holdToTalk:
            DispatchQueue.main.async { [weak self] in
                self?.onPressStart?()
            }
        case .toggleToTalk:
            DispatchQueue.main.async { [weak self] in
                self?.onToggle?()
            }
        case .longPressToToggle:
            let targetGen: UInt64 = stateLock.withLock {
                cancelPendingLongPressLocked()
                return longPressGeneration
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.isSessionActive?() == true {
                    self.stateLock.withLock {
                        self.cancelPendingLongPressLocked()
                        self.isHandsFreeLocked = false
                        self.suppressNextReleaseStop = true
                    }
                    self.onReleaseStop?()
                    return
                }

                // Start listening immediately on key press; if still held after holdLockDuration,
                // lock into hands-free listening so releasing the key continues listening until pressed again.
                self.stateLock.withLock {
                    self.isHandsFreeLocked = false
                    self.suppressNextReleaseStop = false
                }
                self.onPressStart?()

                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    guard self.isSessionActive?() == true else { return }
                    let locked = self.stateLock.withLock { () -> Bool in
                        guard self._mode == .longPressToToggle,
                              self.longPressGeneration == targetGen,
                              (self.isModifierKeyHeld || self.isRegularKeyHeld) else {
                            return false
                        }
                        self.isHandsFreeLocked = true
                        return true
                    }
                    if locked {
                        self.onHoldLocked?()
                    }
                }

                self.stateLock.withLock {
                    guard self._mode == .longPressToToggle,
                          self.longPressGeneration == targetGen,
                          self.isModifierKeyHeld || self.isRegularKeyHeld else {
                        return
                    }
                    self.pendingHoldWorkItem?.cancel()
                    self.pendingHoldWorkItem = workItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
                }
            }
        }
    }

    private func handleHotkeyReleased() {
        let shouldStop: Bool = stateLock.withLock {
            cancelPendingLongPressLocked()
            if suppressNextReleaseStop {
                suppressNextReleaseStop = false
                return false
            }
            switch _mode {
            case .holdToTalk:
                return true
            case .longPressToToggle:
                return !isHandsFreeLocked
            case .toggleToTalk:
                return false
            }
        }
        guard shouldStop else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onReleaseStop?()
        }
    }

    private func verifyHeldKeyStillDown() {
        let released: Bool = stateLock.withLock {
            if isModifierKeyHeld && _binding.isModifierOnly {
                let flags = CGEventSource.flagsState(.combinedSessionState)
                let flagStillDown = Self.isModifierKeyDown(keyCode: _binding.keyCode, flags: flags)
                if !flagStillDown {
                    isModifierKeyHeld = false
                    observedKeyStateDownOnPress = false
                    invalidateWatchdogTimerLocked()
                    return true
                }
                // For physical left/right modifier keys that registered keyState on press, also verify exact keyState
                if observedKeyStateDownOnPress &&
                    _binding.keyCode != 63 &&
                    !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(_binding.keyCode)) {
                    isModifierKeyHeld = false
                    observedKeyStateDownOnPress = false
                    invalidateWatchdogTimerLocked()
                    return true
                }
            } else if isRegularKeyHeld && !_binding.isModifierOnly {
                if !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(_binding.keyCode)) {
                    isRegularKeyHeld = false
                    invalidateWatchdogTimerLocked()
                    return true
                }
            } else {
                invalidateWatchdogTimerLocked()
            }
            return false
        }

        if released {
            handleHotkeyReleased()
        }
    }

    private func startWatchdogTimerLocked() {
        guard watchdogTimer == nil, let rl = tapRunLoop else { return }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var context = CFRunLoopTimerContext(
            version: 0,
            info: selfPtr,
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let timer = CFRunLoopTimerCreate(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + 0.1,
            0.1,
            0,
            0,
            { _, info in
                guard let info else { return }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(info).takeUnretainedValue()
                manager.verifyHeldKeyStillDown()
            },
            &context
        )
        if let timer {
            watchdogTimer = timer
            CFRunLoopAddTimer(rl, timer, .commonModes)
        }
    }

    private func invalidateWatchdogTimerLocked() {
        if let timer = watchdogTimer {
            CFRunLoopTimerInvalidate(timer)
            watchdogTimer = nil
        }
    }

    private func resetHeldStateLocked() {
        cancelPendingLongPressLocked()
        isModifierKeyHeld = false
        isRegularKeyHeld = false
        observedKeyStateDownOnPress = false
        isHandsFreeLocked = false
        suppressNextReleaseStop = false
        invalidateWatchdogTimerLocked()
    }

    private func cancelPendingLongPressLocked() {
        longPressGeneration &+= 1
        pendingHoldWorkItem?.cancel()
        pendingHoldWorkItem = nil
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
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0002,
                pairMask: 0x0000_0002 | 0x0000_0004,
                genericMask: CGEventFlags.maskShift.rawValue
            )
        case 60: // Right Shift
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0004,
                pairMask: 0x0000_0002 | 0x0000_0004,
                genericMask: CGEventFlags.maskShift.rawValue
            )
        case 59: // Left Control
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0001,
                pairMask: 0x0000_0001 | 0x0000_2000,
                genericMask: CGEventFlags.maskControl.rawValue
            )
        case 62: // Right Control
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_2000,
                pairMask: 0x0000_0001 | 0x0000_2000,
                genericMask: CGEventFlags.maskControl.rawValue
            )
        case 58: // Left Option
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0020,
                pairMask: 0x0000_0020 | 0x0000_0040,
                genericMask: CGEventFlags.maskAlternate.rawValue
            )
        case 61: // Right Option
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0040,
                pairMask: 0x0000_0020 | 0x0000_0040,
                genericMask: CGEventFlags.maskAlternate.rawValue
            )
        case 55: // Left Command
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0008,
                pairMask: 0x0000_0008 | 0x0000_0010,
                genericMask: CGEventFlags.maskCommand.rawValue
            )
        case 54: // Right Command
            return isSideModifierDown(
                raw: raw,
                targetMask: 0x0000_0010,
                pairMask: 0x0000_0008 | 0x0000_0010,
                genericMask: CGEventFlags.maskCommand.rawValue
            )
        case 63: // Fn / Globe
            return (raw & CGEventFlags.maskSecondaryFn.rawValue) != 0
        default:
            return false
        }
    }

    private static func isSideModifierDown(
        raw: UInt64,
        targetMask: UInt64,
        pairMask: UInt64,
        genericMask: UInt64
    ) -> Bool {
        if (raw & pairMask) != 0 {
            return (raw & targetMask) != 0
        }
        return (raw & genericMask) != 0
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
