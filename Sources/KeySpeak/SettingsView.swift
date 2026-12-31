import KeySpeakCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: AppCoordinator
    @State private var newRuleFind = ""
    @State private var newRuleReplace = ""

    private let languages: [(code: String, name: String)] = [
        ("en", "English"),
        ("auto", "Auto-Detect Language"),
        ("ur", "Urdu"),
        ("hi", "Hindi"),
        ("ar", "Arabic"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("de", "German"),
        ("zh", "Chinese"),
        ("ja", "Japanese")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                permissionsSection
                hotkeySection
                engineSection
                dictionarySection
                historySection
            }
            .padding(20)
        }
        .frame(minWidth: 560, minHeight: 620)
        .onAppear {
            coordinator.refreshPermissionsAndBinaries()
        }
    }

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("KeySpeak")
                    .font(.title.bold())
                Text("100% Free Local Voice-to-Text on Your Mac")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                coordinator.toggleManualRecording()
            } label: {
                Label(
                    coordinator.isRecording ? "Stop Recording" : "Test Microphone",
                    systemImage: coordinator.isRecording ? "stop.fill" : "mic.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(coordinator.isRecording ? .red : .accentColor)
        }
    }

    private var permissionsSection: some View {
        GroupBox("Permissions & Local Setup") {
            VStack(alignment: .leading, spacing: 10) {
                permissionRow(
                    title: "Microphone",
                    granted: coordinator.microphoneGranted,
                    actionTitle: "Grant Access",
                    action: { coordinator.requestMicrophonePermission() }
                )
                permissionRow(
                    title: "Accessibility (Global Hotkey & Auto-Paste)",
                    granted: coordinator.accessibilityGranted,
                    actionTitle: "Enable in System Settings",
                    action: { coordinator.requestAccessibilityPermission() }
                )
                if coordinator.settings.engine == .appleSpeech {
                    permissionRow(
                        title: "Speech Recognition (Apple Built-in)",
                        granted: coordinator.speechRecognitionGranted,
                        actionTitle: "Grant Access",
                        action: { coordinator.requestSpeechPermission() }
                    )
                }
                if coordinator.settings.engine == .whisperLocal {
                    HStack {
                        Image(systemName: coordinator.whisperBinaryAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(coordinator.whisperBinaryAvailable ? .green : .red)
                        Text(coordinator.whisperBinaryAvailable
                             ? "whisper.cpp detected (\(coordinator.detectedWhisperBinaryPath))"
                             : "whisper.cpp not found — install with: brew install whisper-cpp")
                            .font(.callout)
                        Spacer()
                        Button("Refresh") {
                            coordinator.refreshPermissionsAndBinaries()
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(8)
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(granted ? .green : .orange)
            Text(title)
                .font(.callout)
            Spacer()
            if granted {
                Text("Ready")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
    }

    private var hotkeySection: some View {
        GroupBox("Push-to-Talk Key & Behavior") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Active Key:")
                        .font(.callout.bold())
                    Text(coordinator.isCapturingHotkey
                         ? "Press any key or shortcut now... (Esc to cancel)"
                         : coordinator.settings.hotkey.displayName)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(6)
                    Spacer()
                    Button(coordinator.isCapturingHotkey ? "Cancel" : "Set Custom Key") {
                        if coordinator.isCapturingHotkey {
                            coordinator.cancelHotkeyCapture()
                        } else {
                            coordinator.startHotkeyCapture()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 8) {
                    Text("Quick presets:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ForEach(HotkeyBinding.presets, id: \.displayName) { preset in
                        Button(preset.displayName) {
                            coordinator.updateHotkey(preset)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }

                Picker("Trigger Mode:", selection: Binding(
                    get: { coordinator.settings.hotkeyMode },
                    set: { coordinator.updateHotkeyMode($0) }
                )) {
                    ForEach(HotkeyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if coordinator.settings.hotkeyMode == .longPressToToggle {
                    Picker("Hold Delay to Lock:", selection: Binding(
                        get: { coordinator.settings.holdLockDuration },
                        set: { coordinator.updateHoldLockDuration($0) }
                    )) {
                        Text("1s").tag(1.0)
                        Text("1.5s").tag(1.5)
                        Text("2s").tag(2.0)
                        Text("3s").tag(3.0)
                    }
                    .pickerStyle(.segmented)

                    Text("Press \(coordinator.settings.hotkey.displayName) to start listening immediately. Release early to transcribe right away, or keep holding for \(String(format: "%.1f", coordinator.settings.holdLockDuration).replacingOccurrences(of: ".0", with: ""))s to lock hands-free and keep listening until you press again.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if coordinator.settings.hotkeyMode == .holdToTalk {
                    Text("Hold \(coordinator.settings.hotkey.displayName) while speaking and release to transcribe.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("Press \(coordinator.settings.hotkey.displayName) once to start listening, and press again to stop.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Toggle("Automatically paste text into active app", isOn: Binding(
                    get: { coordinator.settings.autoPaste },
                    set: { coordinator.updateAutoPaste($0) }
                ))

                Toggle("Restore previous clipboard after pasting", isOn: Binding(
                    get: { coordinator.settings.restoreClipboardAfterPaste },
                    set: { coordinator.updateRestoreClipboard($0) }
                ))
                .disabled(!coordinator.settings.autoPaste)

                Toggle("Play start/stop sound cues", isOn: Binding(
                    get: { coordinator.settings.playSoundEffects },
                    set: { coordinator.updateSoundEffects($0) }
                ))
            }
            .padding(8)
        }
    }

    private var engineSection: some View {
        GroupBox("Speech-to-Text Engine (100% Free & Local)") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Engine:", selection: Binding(
                    get: { coordinator.settings.engine },
                    set: { coordinator.updateEngine($0) }
                )) {
                    ForEach(STTEngineKind.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }

                Picker("Language:", selection: Binding(
                    get: { coordinator.settings.languageCode },
                    set: { coordinator.updateLanguage($0) }
                )) {
                    ForEach(languages, id: \.code) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }

                if coordinator.settings.engine == .whisperLocal {
                    Divider()
                    Text("Local Whisper Model (No API Key / No Cost)")
                        .font(.callout.bold())

                    ForEach(WhisperModelPreset.allPresets) { preset in
                        let isSelected = coordinator.settings.selectedModelId == preset.id
                        let downloaded = coordinator.isModelDownloaded(preset)
                        let isDownloading = coordinator.downloadingModelId == preset.id

                        HStack {
                            Button {
                                coordinator.selectModel(preset.id)
                            } label: {
                                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(preset.displayName)
                                        .font(.callout.weight(isSelected ? .semibold : .regular))
                                    Text(preset.sizeDescription)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(preset.accuracyNote)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            if isDownloading {
                                ProgressView(value: coordinator.downloadProgress)
                                    .frame(width: 90)
                                Text("\(Int(coordinator.downloadProgress * 100))%")
                                    .font(.caption.monospacedDigit())
                            } else if downloaded {
                                Text("Downloaded")
                                    .font(.caption)
                                    .foregroundColor(.green)
                            } else {
                                Button("Download") {
                                    coordinator.downloadModel(preset)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 3)
                    }

                    if let downloadError = coordinator.downloadErrorMessage {
                        Text(downloadError)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .padding(8)
        }
    }

    private var dictionarySection: some View {
        GroupBox("Accuracy Boost: Custom Vocabulary & Spelling Rules") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Custom names, technical terms, or brands (comma-separated):")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextField("e.g. KeySpeak, Asad, Kubernetes, PostgreSQL", text: Binding(
                    get: { coordinator.settings.customVocabulary },
                    set: { coordinator.updateCustomVocabulary($0) }
                ))
                .textFieldStyle(.roundedBorder)

                Divider()

                Text("Exact auto-replace rules (fixes words that get misheard):")
                    .font(.caption)
                    .foregroundColor(.secondary)

                HStack {
                    TextField("Heard as (e.g. key speak)", text: $newRuleFind)
                        .textFieldStyle(.roundedBorder)
                    Text("→")
                    TextField("Replace with (e.g. KeySpeak)", text: $newRuleReplace)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        coordinator.addReplacementRule(find: newRuleFind, replaceWith: newRuleReplace)
                        newRuleFind = ""
                        newRuleReplace = ""
                    }
                    .disabled(newRuleFind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(coordinator.settings.replacementRules) { rule in
                    HStack {
                        Text("\"\(rule.find)\" → \"\(rule.replaceWith)\"")
                            .font(.caption)
                        Spacer()
                        Button(role: .destructive) {
                            coordinator.removeReplacementRule(id: rule.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .padding(8)
        }
    }

    private var historySection: some View {
        GroupBox("Recent Transcripts") {
            VStack(alignment: .leading, spacing: 8) {
                if coordinator.history.isEmpty {
                    Text("No recordings yet. Press your hotkey and speak!")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(coordinator.history.prefix(10)) { entry in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.text)
                                    .font(.callout)
                                Text("\(entry.engineName) • \(String(format: "%.1fs", entry.durationSeconds))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Copy") {
                                coordinator.copyToClipboard(entry.text)
                            }
                            .controlSize(.small)
                        }
                        Divider()
                    }
                }
            }
            .padding(8)
        }
    }
}
