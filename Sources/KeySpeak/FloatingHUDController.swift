import Cocoa
import SwiftUI

public enum HUDState: Equatable {
    case hidden
    case recording
    case transcribing
    case done(String)
    case error(String)
}

@MainActor
public final class HUDViewModel: ObservableObject {
    @Published public var state: HUDState = .hidden
    @Published public var audioLevel: Float = 0
    @Published public var hintText: String = ""
}

private struct FloatingHUDView: View {
    @ObservedObject var model: HUDViewModel

    var body: some View {
        HStack(spacing: 12) {
            switch model.state {
            case .hidden:
                EmptyView()
            case .recording:
                Circle()
                    .fill(Color.red)
                    .frame(width: 10, height: 10)
                    .shadow(color: .red.opacity(0.8), radius: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("KeySpeak • Listening")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                    if !model.hintText.isEmpty {
                        Text(model.hintText)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
                AudioBarsView(level: model.audioLevel)
                    .frame(width: 48, height: 22)

            case .transcribing:
                ProgressView()
                    .controlSize(.small)
                    .colorScheme(.dark)
                Text("Transcribing locally...")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)

            case .done(let text):
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                    .font(.system(size: 15))
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 320, alignment: .leading)

            case .error(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)
                    .font(.system(size: 15))
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .frame(maxWidth: 320, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.84))
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

private struct AudioBarsView: View {
    let level: Float
    private let multipliers: [CGFloat] = [0.45, 0.75, 1.0, 0.8, 0.55]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<multipliers.count, id: \.self) { idx in
                let normalized = CGFloat(max(0.12, min(1.0, level)))
                let height = max(4, 20 * normalized * multipliers[idx])
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: 4, height: height)
                    .animation(.easeOut(duration: 0.06), value: level)
            }
        }
    }
}

@MainActor
public final class FloatingHUDController {
    private let viewModel = HUDViewModel()
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?

    public func update(state: HUDState, hint: String = "") {
        hideWorkItem?.cancel()
        viewModel.state = state
        viewModel.hintText = hint

        if state == .hidden {
            panel?.orderOut(nil)
            return
        }

        ensurePanel()
        positionPanel()
        panel?.orderFrontRegardless()

        switch state {
        case .done:
            scheduleHide(after: 1.8)
        case .error:
            scheduleHide(after: 3.4)
        default:
            break
        }
    }

    public func updateAudioLevel(_ level: Float) {
        viewModel.audioLevel = level
    }

    private func scheduleHide(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.viewModel.state = .hidden
            self?.panel?.orderOut(nil)
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hosting = NSHostingView(rootView: FloatingHUDView(model: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 52)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        self.panel = panel
    }

    private func positionPanel() {
        guard let panel else { return }
        let hosting = panel.contentView
        hosting?.layoutSubtreeIfNeeded()
        let fitting = hosting?.fittingSize ?? NSSize(width: 300, height: 50)
        let width = max(220, min(420, fitting.width))
        let height = max(44, fitting.height)

        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let x = screenFrame.midX - (width / 2)
        let y = screenFrame.minY + 42

        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}
