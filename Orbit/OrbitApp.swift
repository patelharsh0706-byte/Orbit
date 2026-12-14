import ApplicationServices
import SwiftUI

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Menu bar only: LSUIElement (set in the build settings) keeps Orbit out of the Dock.
        MenuBarExtra("Orbit", systemImage: "circle.hexagongrid.circle") {
            MenuBarContent(controller: appDelegate.controller, onboarding: appDelegate.onboarding,
                           shortcuts: appDelegate.shortcuts, updates: appDelegate.updates)
        }
    }
}

private struct MenuBarContent: View {
    let controller: RadialMenuController
    let onboarding: OnboardingWindowController
    @ObservedObject var shortcuts: ShortcutManager
    @ObservedObject var updates: Updates

    var body: some View {
        Button("Open Orbit  (\(shortcuts.combo.displayString))") { controller.toggle() }
        Button("Settings…") { controller.showSettings() }
            .keyboardShortcut(",")
        Button("Show Welcome…") { onboarding.show() }
        Button("Check for Updates…") { updates.checkNow() }
            .disabled(!updates.canCheck)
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
    let updates = Updates()
    private(set) lazy var controller = RadialMenuController(state: state, service: service, shortcuts: shortcuts, updates: updates)
    private(set) lazy var onboarding = OnboardingWindowController(shortcuts: shortcuts) { [weak self] in
        self?.controller.toggle()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // `-onboardingRender <folder>`: write a picture of each welcome page, then quit.
        if let folder = UserDefaults.standard.string(forKey: "onboardingRender") {
            Task {
                await onboarding.renderPages(to: URL(fileURLWithPath: folder))
                NSApp.terminate(nil)
            }
            return
        }
        #endif
        shortcuts.onTrigger = { [weak self] in
            guard let self, !onboarding.interceptShortcut() else { return }
            controller.shortcutPressed()
        }
        shortcuts.onStepBack = { [weak self] in self?.controller.shortcutStepBack() }
        shortcuts.onBack = { [weak self] in self?.controller.shortcutBack() }
        NSLog("[Orbit] launched; Accessibility trusted=%d", AXIsProcessTrusted() ? 1 : 0)
        #if DEBUG
        // `-settingsRender <folder>`: write pictures of the Settings window, then quit.
        if let folder = UserDefaults.standard.string(forKey: "settingsRender") {
            Task {
                await controller.renderSettings(to: URL(fileURLWithPath: folder))
                NSApp.terminate(nil)
            }
        }
        #endif
        if onboarding.isFirstLaunch { onboarding.show() }
    }
}
