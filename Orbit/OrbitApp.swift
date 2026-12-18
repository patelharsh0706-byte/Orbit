import ApplicationServices
import SwiftUI

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Menu bar only: LSUIElement (set in the build settings) keeps Orbit out of the Dock.
        // The menu bar icon and its menu are `OrbitMenu`, made by the app delegate.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    let service = SystemControlService()
    let shortcuts = ShortcutManager()
    let updates = Updates()
    private(set) lazy var transit = TransitService(shortcuts: shortcuts)
    private(set) lazy var controller = RadialMenuController(state: state, service: service, shortcuts: shortcuts,
                                                            updates: updates, transit: transit)
    private(set) lazy var menu = OrbitMenu(controller: controller, onboarding: onboarding, shortcuts: shortcuts,
                                           updates: updates, transit: transit)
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
        // `-transitRender <folder>`: write pictures of the Transit icon strip and ring, then quit.
        if let folder = UserDefaults.standard.string(forKey: "transitRender") {
            TransitStripController.renderSamples(to: URL(fileURLWithPath: folder))
            NSApp.terminate(nil)
            return
        }
        #endif
        menu.install()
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

    /// Quitting puts every window back where it was before Transit.
    func applicationWillTerminate(_ notification: Notification) {
        if transit.isOn { _ = transit.turnOff() }
    }
}
