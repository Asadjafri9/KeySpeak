import Cocoa
import Foundation
import KeySpeakCore

@MainActor
public final class AppCoordinator: ObservableObject {
    @Published public var settings: AppSettings
    @Published public var history: [TranscriptEntry]

    @Published public var isRecording = false
    @Published public var isTranscribing = false
    @Published public var isCapturingHotkey = false

    @Published public var microphoneGranted = false
    @Published public var accessibilityGranted = false
    @Published public var speechRecognitionGranted = false
    @Published public var whisperBinaryAvailable = false
    @Published public var detectedWhisperBinaryPath = ""

    @Published public var downloadingModelId: String?
    @Published public var downloadProgress: Double = 0
    @Published public var downloadErrorMessage: String?

    private let store = SettingsStore()
    private let recorder = AudioRecorder()
    private let whisperEngine = WhisperLocalEngine()
    private let appleSpeechEngine = AppleSpeechEngine()
    private let downloader = ModelDownloader()
    private let hud = FloatingHUDController()
    private let settingsWindow = SettingsWindowController()
    private var hotkeyManager: HotkeyManager!
    private var permissionPollTimer: Timer?

    public init() {
        let loadedSettings = store.loadSettings()
        self.settings = loadedSettings
        self.history = store.loadHistory()

        self.hotkeyManager = HotkeyManager(
            binding: loadedSettings.hotkey,
            mode: loadedSettings.hotkeyMode,
            holdLockDuration: loadedSettings.holdLockDuration
        )

        setupCallbacks()
        refreshPermissionsAndBinaries()
        _ = hotkeyManager.start()
        startPermissionWatcherIfNeeded()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdown()
            }
        }

        NotificationCenter.default.addObserver(
            forName: Notification.Name("KeySpeakShowSettings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openSettingsWindow()
            }
        }

        if !accessibilityGranted || !microphoneGranted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.openSettingsWindow()
            }
        }
    }

    public func openSettingsWindow() {
        settingsWindow.show(coordinator: self)
    }

    public func shutdown() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
        hotkeyManager.stop()
        whisperEngine.stopServer()
    }

    public var menuBarIconName: String {
        if isRecording { return "mic.circle.fill" }
        if isTranscribing { return "waveform.circle.fill" }
        return "waveform"
    }

    public var statusBadge: String {
        if isRecording { return "Listening..." }
        if isTranscribing { return "Transcribing..." }
        return "Ready"
    }

    public func isModelDownloaded(_ preset: WhisperModelPreset) -> Bool {
        store.isModelDownloaded(preset)
    }

    public func refreshPermissionsAndBinaries() {
        microphoneGranted = AudioRecorder.authorizationStatus() == .authorized
        accessibilityGranted = HotkeyManager.isAccessibilityTrusted(prompt: false)
        speechRecognitionGranted = AppleSpeechEngine.authorizationStatus() == .authorized

        if let server = WhisperLocalEngine.resolveServerBinary() {
            whisperBinaryAvailable = true
            detectedWhisperBinaryPath = server
        } else if let cli = WhisperLocalEngine.resolveCliBinary(customPath: settings.customWhisperBinaryPath) {
            whisperBinaryAvailable = true
            detectedWhisperBinaryPath = cli
        } else {
            whisperBinaryAvailable = false
            detectedWhisperBinaryPath = ""
        }
    }

    public func requestMicrophonePermission() {
        Task {
            let granted = await AudioRecorder.requestPermission()
            await MainActor.run {
                self.microphoneGranted = granted
                if !granted {
                    self.openPrivacySettings(anchor: "Privacy_Microphone")
                }
            }
        }
    }

    public func requestAccessibilityPermission() {
        let trusted = HotkeyManager.isAccessibilityTrusted(prompt: true)
        accessibilityGranted = trusted
        if trusted {
            _ = hotkeyManager.start()
        } else {
            openPrivacySettings(anchor: "Privacy_Accessibility")
            startPermissionWatcherIfNeeded()
        }
    }

    public func requestSpeechPermission() {
        Task {
            let granted = await AppleSpeechEngine.requestPermission()
            await MainActor.run {
                self.speechRecognitionGranted = granted
                if !granted {
                    self.openPrivacySettings(anchor: "Privacy_SpeechRecognition")
                }
            }
        }
    }

    private func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startPermissionWatcherIfNeeded() {
        permissionPollTimer?.invalidate()
        guard !accessibilityGranted else { return }

        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                let trusted = HotkeyManager.isAccessibilityTrusted(prompt: false)
                if trusted {
                    self.accessibilityGranted = true
                    _ = self.hotkeyManager.start()
                    timer.invalidate()
                    self.permissionPollTimer = nil
                }
            }
        }
    }

    private func setupCallbacks() {
        recorder.onAudioLevel = { [weak self] level in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.hud.updateAudioLevel(level)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.hud.updateAudioLevel(level)
                }
            }
        }

        hotkeyManager.onPressStart = { [weak self] in
            self?.startRecording()
        }
        hotkeyManager.onReleaseStop = { [weak self] in
            self?.stopRecordingAndTranscribe()
        }
        hotkeyManager.onHoldLocked = { [weak self] in
            self?.markHandsFreeLocked()
        }
        hotkeyManager.onToggle = { [weak self] in
            self?.toggleManualRecording()
        }
        hotkeyManager.isSessionActive = { [weak self] in
            self?.isRecording ?? false
        }
        hotkeyManager.onAccessibilityStatusChanged = { [weak self] trusted in
            Task { @MainActor [weak self] in
                self?.accessibilityGranted = trusted
            }
        }
        hotkeyManager.onCaptureCancelled = { [weak self] in
            self?.isCapturingHotkey = false
        }
    }

    // MARK: - Recording & Transcription Flow

    public func toggleManualRecording() {
        if isRecording {
            stopRecordingAndTranscribe()
        } else if !isTranscribing {
            startRecording()
        }
    }

    public func startRecording() {
        guard !isRecording, !isTranscribing, !isCapturingHotkey else { return }

        if AudioRecorder.authorizationStatus() == .notDetermined {
            Task {
                let granted = await AudioRecorder.requestPermission()
                await MainActor.run {
                    self.microphoneGranted = granted
                    if !granted {
                        self.hud.update(state: .error(AudioRecorderError.permissionDenied.localizedDescription))
                    }
                }
            }
            return
        }

        do {
            _ = try recorder.startRecording()
            isRecording = true
            playCueSound("Tink")
            let hint: String
            switch settings.hotkeyMode {
            case .longPressToToggle:
                let secs = String(format: "%.1f", settings.holdLockDuration).replacingOccurrences(of: ".0", with: "")
                hint = "Release to transcribe, or hold \(secs)s to lock hands-free"
            case .holdToTalk:
                hint = "Release \(settings.hotkey.displayName) to transcribe"
            case .toggleToTalk:
                hint = "Press \(settings.hotkey.displayName) to stop"
            }
            hud.update(state: .recording, hint: hint)
        } catch {
            isRecording = false
            hud.update(state: .error(error.localizedDescription))
        }
    }

    public func markHandsFreeLocked() {
        guard isRecording else { return }
        playCueSound("Ping")
        hud.update(
            state: .recording,
            hint: "Hands-free locked — release key & speak, press \(settings.hotkey.displayName) to stop"
        )
    }

    public func stopRecordingAndTranscribe() {
        guard isRecording else { return }
        isRecording = false

        let captured: (url: URL, duration: TimeInterval, metrics: AudioSignalMetrics?)
        do {
            captured = try recorder.stopRecordingWithMetrics()
        } catch {
            if case AudioRecorderError.permissionDenied = error {
                microphoneGranted = false
            }
            hud.update(state: .error(error.localizedDescription))
            return
        }

        playCueSound("Pop")
        isTranscribing = true
        hud.update(state: .transcribing)

        let activeSettings = settings
        let preset = WhisperModelPreset.preset(for: activeSettings.selectedModelId)
        let modelURL = store.modelFileURL(for: preset)
        let isLowSpeechEnergy = captured.metrics?.isLowSpeechEnergy ?? false

        Task {
            defer {
                try? FileManager.default.removeItem(at: captured.url)
            }

            do {
                let rawText: String
                let engineLabel: String

                switch activeSettings.engine {
                case .whisperLocal:
                    let prompt = TextPostProcessor.buildWhisperPrompt(from: activeSettings.customVocabulary)
                    rawText = try await whisperEngine.transcribe(
                        audioURL: captured.url,
                        modelURL: modelURL,
                        modelDisplayName: preset.displayName,
                        languageCode: activeSettings.languageCode,
                        prompt: prompt,
                        customBinaryPath: activeSettings.customWhisperBinaryPath
                    )
                    engineLabel = "Whisper (\(preset.id))"

                case .appleSpeech:
                    let vocabList = activeSettings.customVocabulary
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    rawText = try await appleSpeechEngine.transcribe(
                        audioURL: captured.url,
                        languageCode: activeSettings.languageCode,
                        contextualVocabulary: vocabList
                    )
                    engineLabel = "Apple Speech"
                }

                let cleaned = TextPostProcessor.clean(
                    rawText,
                    replacementRules: activeSettings.replacementRules
                )

                await MainActor.run {
                    self.isTranscribing = false
                    if cleaned.isEmpty || (isLowSpeechEnergy && TextPostProcessor.isLikelySilenceHallucination(cleaned)) {
                        self.hud.update(state: .error("Didn't catch any words. Try speaking closer to the mic."))
                        return
                    }

                    let pasteResult = PasteService.deliverText(
                        cleaned,
                        autoPaste: activeSettings.autoPaste,
                        restorePreviousClipboard: activeSettings.restoreClipboardAfterPaste
                    )

                    let entry = TranscriptEntry(
                        text: cleaned,
                        engineName: engineLabel,
                        durationSeconds: captured.duration
                    )
                    self.history.insert(entry, at: 0)
                    self.history = Array(self.history.prefix(50))
                    self.store.saveHistory(self.history)

                    switch pasteResult {
                    case .pastedAndCopied:
                        self.hud.update(state: .done(cleaned))
                    case .copiedOnlyNeedsAccessibility:
                        self.hud.update(state: .done("Copied (enable Accessibility to auto-paste): \(cleaned)"))
                    case .copiedOnly:
                        self.hud.update(state: .done("Copied: \(cleaned)"))
                    }
                }
            } catch {
                await MainActor.run {
                    self.isTranscribing = false
                    self.hud.update(state: .error(error.localizedDescription))
                }
            }
        }
    }

    public func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - Hotkey Capture

    public func startHotkeyCapture() {
        if !hotkeyManager.start() {
            requestAccessibilityPermission()
            return
        }
        isCapturingHotkey = true
        hotkeyManager.startCapturingHotkey { [weak self] newBinding in
            guard let self else { return }
            self.isCapturingHotkey = false
            self.updateHotkey(newBinding)
        }
    }

    public func cancelHotkeyCapture() {
        isCapturingHotkey = false
        hotkeyManager.cancelCapturingHotkey()
    }

    // MARK: - Settings Updates

    public func updateHotkey(_ binding: HotkeyBinding) {
        settings.hotkey = binding
        hotkeyManager.binding = binding
        store.saveSettings(settings)
    }

    public func updateHotkeyMode(_ mode: HotkeyMode) {
        settings.hotkeyMode = mode
        hotkeyManager.mode = mode
        store.saveSettings(settings)
    }

    public func updateHoldLockDuration(_ duration: TimeInterval) {
        settings.holdLockDuration = duration
        hotkeyManager.holdLockDuration = duration
        store.saveSettings(settings)
    }

    public func updateEngine(_ engine: STTEngineKind) {
        settings.engine = engine
        store.saveSettings(settings)
        refreshPermissionsAndBinaries()
    }

    public func updateLanguage(_ code: String) {
        settings.languageCode = code
        store.saveSettings(settings)
    }

    public func updateAutoPaste(_ enabled: Bool) {
        settings.autoPaste = enabled
        store.saveSettings(settings)
    }

    public func updateRestoreClipboard(_ enabled: Bool) {
        settings.restoreClipboardAfterPaste = enabled
        store.saveSettings(settings)
    }

    public func updateSoundEffects(_ enabled: Bool) {
        settings.playSoundEffects = enabled
        store.saveSettings(settings)
    }

    public func updateCustomVocabulary(_ text: String) {
        settings.customVocabulary = text
        store.saveSettings(settings)
    }

    public func addReplacementRule(find: String, replaceWith: String) {
        let cleanFind = find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanFind.isEmpty else { return }
        settings.replacementRules.append(ReplacementRule(find: cleanFind, replaceWith: replaceWith))
        store.saveSettings(settings)
    }

    public func removeReplacementRule(id: UUID) {
        settings.replacementRules.removeAll { $0.id == id }
        store.saveSettings(settings)
    }

    public func selectModel(_ modelId: String) {
        settings.selectedModelId = modelId
        store.saveSettings(settings)
    }

    public func downloadModel(_ preset: WhisperModelPreset) {
        downloadErrorMessage = nil
        downloadingModelId = preset.id
        downloadProgress = 0

        let dest = store.modelFileURL(for: preset)
        downloader.download(
            preset: preset,
            to: dest,
            onProgress: { [weak self] progress in
                self?.downloadProgress = progress
            },
            completion: { [weak self] result in
                guard let self else { return }
                self.downloadingModelId = nil
                switch result {
                case .success:
                    self.settings.selectedModelId = preset.id
                    self.store.saveSettings(self.settings)
                case .failure(let error):
                    self.downloadErrorMessage = error.localizedDescription
                }
            }
        )
    }

    private func playCueSound(_ name: String) {
        guard settings.playSoundEffects else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}
