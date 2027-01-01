import KeySpeakCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep app as a clean menu bar utility without cluttering the Dock
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: Notification.Name("KeySpeakShowSettings"), object: nil)
        return true
    }
}

@main
struct KeySpeakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(coordinator: coordinator) {
                coordinator.openSettingsWindow()
            }
        } label: {
            Image(systemName: coordinator.menuBarIconName)
        }
        .menuBarExtraStyle(.window)
    }
}
