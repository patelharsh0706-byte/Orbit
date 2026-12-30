import AppKit
import Combine
import SwiftUI

/// Shows the welcome window at first launch, and the "Orbit lives here" bubble under the
/// menu bar icon on its last page.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private static let completedKey = "onboardingCompleted"
    private static let clipsSeenKey = "clipsPageSeen"

    private let shortcuts: ShortcutManager
    private let clips: ClipStore
    private let openRing: () -> Void
    private var window: NSWindow?
    private var model: OnboardingModel?
    private var bubble: NSPanel?
    private var pageWatch: AnyCancellable?
    private var bubbleRetries = 0

    init(shortcuts: ShortcutManager, clips: ClipStore, openRing: @escaping () -> Void) {
        self.shortcuts = shortcuts
        self.clips = clips
        self.openRing = openRing
    }

    enum LaunchPages { case all, clipsOnly }

    /// What opens by itself at launch: everything the first time; after that, the Clips page once,
    /// for people who had Orbit before Clips started keeping what they copy.
    static func atLaunch(finished: Bool, clipsSeen: Bool, clipsOn: Bool) -> LaunchPages? {
        if !finished { return .all }
        return clipsOn && !clipsSeen ? .clipsOnly : nil
    }

    func showAtLaunch() {
        let defaults = UserDefaults.standard
        guard let pages = Self.atLaunch(finished: defaults.bool(forKey: Self.completedKey),
                                        clipsSeen: defaults.bool(forKey: Self.clipsSeenKey), clipsOn: clips.isOn) else { return }
        show(pages)
    }

    func show(_ pages: LaunchPages = .all) {
        // The whole welcome was asked for while only the Clips page is open.
        if pages == .all, model?.clipsOnly == true { window?.close() }
        if window == nil {
            let model = OnboardingModel(shortcuts: shortcuts, clips: clips, clipsOnly: pages == .clipsOnly)
            model.onFinish = { [weak self] in
                self?.window?.close()
                if pages == .all { self?.openRing() }
            }
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: OnboardingView.size),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Welcome to Orbit"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.appearance = Self.appearance
            window.delegate = self
            window.contentView = NSHostingView(rootView: OnboardingView(model: model))
            window.center()
            self.window = window
            self.model = model
            #if DEBUG
            // `-onboardingPage <1-8>`: open straight on that page.
            if pages == .all, let page = OnboardingModel.Page(rawValue: UserDefaults.standard.integer(forKey: "onboardingPage") - 1) {
                model.page = page
            }
            #endif
            pageWatch = model.$page.sink { [weak self] page in
                // @Published fires before the change lands; wait for the page to switch.
                DispatchQueue.main.async { self?.updateBubble(for: page) }
            }
        }
        // Orbit has no Dock icon, so the window has to be brought forward by hand.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// While the setup page is open, pressing the shortcut ticks "Try it" instead of opening the ring.
    func interceptShortcut() -> Bool {
        guard let model, window?.isVisible == true, model.page == .permissions else { return false }
        model.shortcutTried = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        UserDefaults.standard.set(true, forKey: Self.clipsSeenKey)
        pageWatch = nil
        bubble?.orderOut(nil)
        bubble = nil
        window = nil
        model = nil
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let model { updateBubble(for: model.page) }
    }

    private static var appearance: NSAppearance? {
        OnboardingOptions.followsSystemLook ? nil : NSAppearance(named: .darkAqua)
    }

    // MARK: - Menu bar bubble

    private func updateBubble(for page: OnboardingModel.Page) {
        guard let model, page == .ready else {
            bubble?.orderOut(nil)
            return
        }
        guard let icon = menuBarIconFrame else {
            bubble?.orderOut(nil)
            if bubbleRetries < 6 {
                bubbleRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, let model = self.model else { return }
                    self.updateBubble(for: model.page)
                }
            } else {
                model.menuBarIconFound = false
            }
            return
        }
        bubbleRetries = 0
        model.menuBarIconFound = true
        let panel = bubble ?? makeBubble(text: model.copy.bubble)
        bubble = panel
        let size = OnboardingBubble.size
        panel.setFrame(CGRect(x: icon.midX - size.width / 2, y: icon.minY - size.height - 2,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        NSLog("[Orbit] welcome bubble at %@ under icon %@", NSStringFromRect(panel.frame), NSStringFromRect(icon))
    }

    /// Where the menu bar icon is on screen; nil when macOS has hidden it.
    private var menuBarIconFrame: CGRect? {
        // Each display's menu bar has its own copy of the icon; use the one on the welcome window's display.
        // Just after launch the icon's window exists but hasn't been put in the menu bar yet.
        let icons = NSApp.windows.filter { icon in
            guard icon.className.contains("NSStatusBarWindow"), let screen = icon.screen else { return false }
            return icon.frame.maxY > screen.frame.maxY - 10
        }
        return (icons.first { $0.screen == window?.screen } ?? icons.first)?.frame
    }

    private func makeBubble(text: String) -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: OnboardingBubble.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: OnboardingBubble(text: text))
        return panel
    }

    // MARK: - Renders

    #if DEBUG
    /// Writes a PNG of each page (and the bubble) into `directory`, without showing anything.
    func renderPages(to directory: URL) async {
        var hosts: [(name: String, view: NSView, window: NSWindow)] = []
        func add(_ name: String, _ view: some View, size: CGSize) {
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = Self.appearance
            window.backgroundColor = .clear
            window.contentView = host
            hosts.append((name, host, window))
        }
        for page in OnboardingModel.Page.allCases {
            let model = OnboardingModel(shortcuts: shortcuts, clips: clips)
            model.page = page
            add("page-\(page.rawValue + 1)", OnboardingView(model: model), size: OnboardingView.size)
        }
        let updated = OnboardingModel(shortcuts: shortcuts, clips: clips, clipsOnly: true)
        add("clips-after-update", OnboardingView(model: updated), size: OnboardingView.size)
        add("bubble", OnboardingBubble(text: OnboardingOptions.copy.bubble), size: OnboardingBubble.size)

        try? await Task.sleep(for: .seconds(0.6))
        for host in hosts {
            host.view.layoutSubtreeIfNeeded()
            guard let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) else { continue }
            host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
            let file = directory.appendingPathComponent("\(host.name).png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
    #endif
}
