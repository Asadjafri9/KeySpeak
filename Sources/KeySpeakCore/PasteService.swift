import ApplicationServices
import Cocoa
import Foundation

public enum PasteResult {
    case pastedAndCopied
    case copiedOnlyNeedsAccessibility
    case copiedOnly
}

public enum PasteService {
    public static func deliverText(
        _ text: String,
        autoPaste: Bool,
        restorePreviousClipboard: Bool
    ) -> PasteResult {
        let pasteboard = NSPasteboard.general
        let previousText = restorePreviousClipboard ? pasteboard.string(forType: .string) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard autoPaste else {
            return .copiedOnly
        }

        guard AXIsProcessTrusted() else {
            return .copiedOnlyNeedsAccessibility
        }

        simulateCommandV()

        if restorePreviousClipboard, let previousText {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                pasteboard.clearContents()
                pasteboard.setString(previousText, forType: .string)
            }
        }

        return .pastedAndCopied
    }

    private static func simulateCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let vKeyCode: CGKeyCode = 9 // 'V'

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}
