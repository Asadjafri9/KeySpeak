import KeySpeakCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var coordinator: AppCoordinator
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: coordinator.menuBarIconName)
                    .foregroundColor(coordinator.isRecording ? .red : .accentColor)
                Text("KeySpeak")
                    .font(.headline)
                Spacer()
                Text(coordinator.statusBadge)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Divider()

            Button {
                coordinator.toggleManualRecording()
            } label: {
                Label(
                    coordinator.isRecording ? "Stop & Transcribe" : "Start Recording Now",
                    systemImage: coordinator.isRecording ? "stop.circle.fill" : "mic.circle.fill"
                )
            }
            .disabled(coordinator.isTranscribing)

            Text("Hotkey: \(coordinator.settings.hotkey.displayName) (\(coordinator.settings.hotkeyMode.displayName))")
                .font(.caption)
                .foregroundColor(.secondary)

            if !coordinator.accessibilityGranted || !coordinator.microphoneGranted {
                Button {
                    openSettingsWindow()
                } label: {
                    Label("Setup Required Permissions...", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                }
            }

            if !coordinator.history.isEmpty {
                Divider()
                Text("Recent Transcripts (click to copy)")
                    .font(.caption)
                    .foregroundColor(.secondary)

                ForEach(coordinator.history.prefix(5)) { entry in
                    Button {
                        coordinator.copyToClipboard(entry.text)
                    } label: {
                        Text(entry.text)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .frame(maxWidth: 280, alignment: .leading)
                    }
                }
            }

            Divider()

            Button("Settings & Key Setup...") {
                openSettingsWindow()
            }

            Button("Quit KeySpeak") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 310)
    }

    private func openSettingsWindow() {
        openSettings()
    }
}
