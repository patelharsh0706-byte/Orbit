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
                                           updates: updates, transit: transit,
                                           focus: focus, clips: clips)
    let focus = FocusService()
    let clips = ClipsController(store: ClipStore())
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
        // `-focusRender <folder>`: write pictures of the Focus card and menu bar icon, then quit.
        if let folder = UserDefaults.standard.string(forKey: "focusRender") {
            FocusService.renderSamples(to: URL(fileURLWithPath: folder))
            NSApp.terminate(nil)
            return
        }
        // `-focusTileTest <pid>`: tile that app's windows and log how smoothly it went, then quit.
        let tilePID = UserDefaults.standard.integer(forKey: "focusTileTest")
        if tilePID > 0 {
            Task {
                await focus.tileTest(pid: pid_t(tilePID))
                NSApp.terminate(nil)
            }
            return
        }
        // `-clipsSelfTest`: check the clip store on a private clipboard, log the results, then quit.
        if UserDefaults.standard.bool(forKey: "clipsSelfTest") {
            Task {
                let passed = await ClipStore.selfTest()
                NSLog("[Orbit] clips self-test: %@", passed ? "all passed" : "FAILED")
                NSApp.terminate(nil)
            }
            return
        }
        // `-clipsPasteTest`: paste a made-up clip into the text window in front, then quit.
        if UserDefaults.standard.bool(forKey: "clipsPasteTest") {
            let test = ClipsController(store: ClipStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("orbit-clips-paste")))
            Task {
                await test.pasteTest()
                NSApp.terminate(nil)
            }
            return
        }
        // `-clipsShot <file> -clipsScene <name>`: open the Clips panel with made-up clips, picture it, then quit.
        if let file = UserDefaults.standard.string(forKey: "clipsShot") {
            let scene = UserDefaults.standard.string(forKey: "clipsScene") ?? ""
            let test = ClipsController(store: ClipStore(pasteboard: .withUniqueName(), folder: FileManager.default.temporaryDirectory.appendingPathComponent("orbit-clips-shot-\(getpid())")))
            Task {
                await test.shoot(to: URL(fileURLWithPath: file), scene: scene)
                NSApp.terminate(nil)
            }
            return
        }
        // `-focusSelfTest`: turn Focus on for two seconds, log what it found and how long a
        // window check takes, then quit.
        if UserDefaults.standard.bool(forKey: "focusSelfTest") {
            focus.turnOn()
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<60 { focus.refreshNow() }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 60
            NSLog("[Orbit] focus self-test: windows=%d front=%@ refresh=%.2fms", focus.windows.count,
                  focus.windows.first?.appName ?? "none", ms)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.focus.turnOff()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            }
            return
        }
        #endif
        controller.focus = focus
        controller.clips = clips.store
        clips.store.start()
        menu.install()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [focus] in focus.prepare() }
        #if DEBUG
        // `-focusOrderTest <pid>,<pid>`: check picked windows come to the front, then quit.
        if let pids = UserDefaults.standard.string(forKey: "focusOrderTest")?.split(separator: ",").compactMap({ pid_t($0) }), pids.count == 2 {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                await menu.orderTest(pids: pids)
                NSApp.terminate(nil)
            }
        }
        // `-clipsRingTest`: Clips in the ring closes the ring and opens the panel, then quit.
        if UserDefaults.standard.bool(forKey: "clipsRingTest") {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                controller.present()
                try? await Task.sleep(for: .milliseconds(500))
                let opened = controller.isShown
                controller.chooseClipsForTest()
                try? await Task.sleep(for: .milliseconds(700))
                NSLog("[Orbit] clips ring: opened=%d closed=%d panel=%d", opened ? 1 : 0, controller.isShown ? 0 : 1, clips.isShown ? 1 : 0)
                NSApp.terminate(nil)
            }
        }
        // `-clipsKeyTest`: the Clips shortcut opens the panel, then closes it, then quit.
        if UserDefaults.standard.bool(forKey: "clipsKeyTest") {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                for (step, shown) in [("opens", true), ("closes", false)] {
                    let sent = shortcuts.pressClipsForTest()
                    try? await Task.sleep(for: .milliseconds(500))
                    NSLog("[Orbit] clips key %@: %@ (%@)", step, sent && clips.isShown == shown ? "ok" : "FAIL", shortcuts.clipsCombo.displayString)
                }
                NSApp.terminate(nil)
            }
        }
        // `-panelShot <file>`: open the menu bar panel for a moment, picture it, then quit.
        if let file = UserDefaults.standard.string(forKey: "panelShot") {
            let transitOn = UserDefaults.standard.bool(forKey: "panelShotTransit")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [menu] in
                menu.shoot(to: URL(fileURLWithPath: file), transitOn: transitOn)
            }
        }
        #endif
        shortcuts.onTrigger = { [weak self] in
            guard let self, !onboarding.interceptShortcut() else { return }
            clips.hide()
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
        focus.tearDown()
        clips.store.finish()
    }
}
