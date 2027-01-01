import Cocoa
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(coordinator: AppCoordinator) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsView(coordinator: coordinator)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "KeySpeak Settings"
        window.setContentSize(NSSize(width: 580, height: 680))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
