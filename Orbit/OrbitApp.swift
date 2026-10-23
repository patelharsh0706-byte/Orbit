import ApplicationServices
import SwiftUI

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Menu bar only: LSUIElement (set in the build settings) keeps Orbit out of the Dock.
        MenuBarExtra("Orbit", systemImage: "circle.hexagongrid.circle") {
            MenuBarContent(controller: appDelegate.controller, shortcuts: appDelegate.shortcuts)
        }
    }
}

private struct MenuBarContent: View {
    let controller: RadialMenuController
    @ObservedObject var shortcuts: ShortcutManager

    var body: some View {
        Button("Open Orbit  (\(shortcuts.combo.displayString))") { controller.toggle() }
        Button("Settings…") { controller.showSettings() }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Orbit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    let service = SystemControlService()
    let shortcuts = ShortcutManager()
    private(set) lazy var controller = RadialMenuController(state: state, service: service, shortcuts: shortcuts)

    func applicationDidFinishLaunching(_ notification: Notification) {
        shortcuts.onTrigger = { [weak self] in self?.controller.shortcutPressed() }
        shortcuts.onStepBack = { [weak self] in self?.controller.shortcutStepBack() }
        shortcuts.onBack = { [weak self] in self?.controller.shortcutBack() }
        NSLog("[Orbit] launched; Accessibility trusted=%d", AXIsProcessTrusted() ? 1 : 0)
    }
}
