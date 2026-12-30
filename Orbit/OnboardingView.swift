import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// TEMPORARY: switches for the choices that aren't made yet, so each one can be seen running.
/// Set from launch arguments, e.g. `-onboardingCopy B -onboardingRequireAccessibility YES`.
/// Remove once the choices are made.
enum OnboardingOptions {
    private static var defaults: UserDefaults { .standard }

    static var copy: OnboardingCopy { defaults.string(forKey: "onboardingCopy") == "B" ? .b : .a }
    static var requiresAccessibility: Bool { defaults.bool(forKey: "onboardingRequireAccessibility") }
    static var followsSystemLook: Bool { defaults.string(forKey: "onboardingLook") == "system" }
    static var usesSystemAccent: Bool { defaults.string(forKey: "onboardingAccent") == "system" }
    /// "off" (default), "on", or "hidden" to leave the feature out.
    static var loginItem: String { defaults.string(forKey: "onboardingLogin") ?? "off" }

    static var accent: Color {
        usesSystemAccent ? .accentColor : Color(red: 1.0, green: 0.58, blue: 0.33)
    }
}

/// DRAFT wording, two variants per page. Nothing here is final.
struct OnboardingCopy {
    var helloTitle, helloBody, helloButton: String
    var permissionsTitle, permissionsBody: String
    var accessibilityNeeded, accessibilitySkippable: String
    var everydayTitle, everydayBody: String
    var tilingTitle, tilingBody: String
    var transitTitle, transitBody: String
    var focusTitle, focusBody: String
    var clipsTitle, clipsBody, clipsOffBody: String
    /// The Clips page's title when it's shown by itself, to someone who updated.
    var clipsNewTitle: String
    var readyTitle, readyBody, bubble: String
    var cards: [Demo: (title: String, body: String)]

    static let a = OnboardingCopy(
        helloTitle: "Your Mac's controls, in one ring",
        helloBody: "Press the shortcut and a ring opens under your pointer: volume, brightness, apps, music and windows.",
        helloButton: "Get started",
        permissionsTitle: "Set up Orbit",
        permissionsBody: "One permission and one shortcut. You can change both later in Settings.",
        accessibilityNeeded: "Orbit needs this to move and arrange your windows.",
        accessibilitySkippable: "Lets Orbit move and arrange windows. The Windows and Window Tile features stay off until you allow this.",
        everydayTitle: "Everyday controls",
        everydayBody: "Six things you reach for all day. Press play on a card to see it.",
        tilingTitle: "Window Tile",
        tilingBody: "Arrange what's on screen without dragging anything.",
        transitTitle: "Transit",
        transitBody: "Every window full screen, side by side in one line. Turn it on from the ring or Orbit's menu.",
        focusTitle: "Focus",
        focusBody: "Keep the windows you're working in sharp, and blur everything else.",
        clipsTitle: "Clips",
        clipsBody: "Find and paste what you copied. Orbit keeps your last 50 copies for 7 days, on your Mac. To turn it off, open Settings from Orbit's menu.",
        clipsOffBody: "Clips is off. When it's on, Orbit keeps your last 50 copies for 7 days, on your Mac. To turn it on, open Settings from Orbit's menu.",
        clipsNewTitle: "New in Orbit: Clips",
        readyTitle: "You're ready",
        readyBody: "Orbit runs quietly in your menu bar. Open the ring whenever you need it.",
        bubble: "Orbit lives here",
        cards: [
            .volume: ("Volume", "Scroll to turn it up or down."),
            .brightness: ("Brightness", "Scroll to dim or brighten the screen."),
            .apps: ("Apps", "Open or switch to an app."),
            .media: ("Media", "Play, pause and skip from a record."),
            .windows: ("Windows", "Jump to any open window."),
            .settings: ("Settings", "Type to find a System Settings page."),
            .tileLayout: ("Tile a layout", "Pick columns or a grid; your windows fill it."),
            .pickSlots: ("Pick slots", "Choose which window goes where."),
            .untile: ("Untile", "Put every window back where it was."),
            .cleanSpace: ("Clean Space", "Hide everything except what you tiled."),
            .transitSwipe: ("Swipe", "Two fingers sideways slide to the next app."),
            .transitKey: ("⌥S", "Next app. ⌥⇧S goes back."),
            .transitMenu: ("Orbit's menu", "Jump to an app or drag to reorder."),
            .focusOn: ("1. Turn it on", "From the ring or Orbit's menu."),
            .focusPick: ("2. Pick your windows", "Click them in Orbit's menu. The rest blurs."),
            .focusOff: ("3. Turn it off", "Your windows go back where they were."),
            .clipsCopy: ("1. Copy as usual", "Text, links, pictures and files."),
            .clipsOpen: ("2. Press ⌥V", "Your copies slide in, newest first."),
            .clipsPaste: ("3. Click one to paste", "It goes into the app you're in."),
        ]
    )

    static let b = OnboardingCopy(
        helloTitle: "Hello. This is Orbit.",
        helloBody: "One shortcut, one ring. Everything you adjust on your Mac sits around your pointer.",
        helloButton: "Use Orbit",
        permissionsTitle: "Before you start",
        permissionsBody: "Allow window control and choose your shortcut.",
        accessibilityNeeded: "Required: Orbit can't arrange windows without it.",
        accessibilitySkippable: "Optional. Without it, Orbit can't touch your windows.",
        everydayTitle: "What's in the ring",
        everydayBody: "Tap play to watch each one.",
        tilingTitle: "Tidy your windows",
        tilingBody: "Four ways to arrange the screen in a second.",
        transitTitle: "Move through your apps",
        transitBody: "Transit lines up every window, full screen. Turn it on from the ring.",
        focusTitle: "Quiet the rest",
        focusBody: "Focus blurs everything except the windows you pick and the one you're in.",
        clipsTitle: "Copy now, paste later",
        clipsBody: "Clips keeps your last 50 copies for 7 days, on your Mac. Turn it off any time: Orbit's menu, then Settings.",
        clipsOffBody: "Clips is off. Turn it on to keep your last 50 copies for 7 days, on your Mac: Orbit's menu, then Settings.",
        clipsNewTitle: "New: copy now, paste later",
        readyTitle: "That's it",
        readyBody: "Orbit waits in the menu bar until you call it.",
        bubble: "Find Orbit here",
        cards: [
            .volume: ("Volume", "Louder, quieter."),
            .brightness: ("Brightness", "Brighter, dimmer."),
            .apps: ("Apps", "Launch and switch."),
            .media: ("Media", "Your music, on a record."),
            .windows: ("Windows", "Every open window, one flick away."),
            .settings: ("Settings", "Any settings page, by name."),
            .tileLayout: ("Tile", "Side by side, instantly."),
            .pickSlots: ("Pick slots", "You decide the order."),
            .untile: ("Untile", "Undo the arrangement."),
            .cleanSpace: ("Clean Space", "Clear the clutter behind."),
            .transitSwipe: ("Swipe", "Two fingers, sideways."),
            .transitKey: ("⌥S", "Next. Add ⇧ to go back."),
            .transitMenu: ("Orbit's menu", "Lines, apps and their order."),
            .focusOn: ("1. Switch it on", "From the ring or Orbit's menu."),
            .focusPick: ("2. Pick windows", "In Orbit's menu. They stay sharp."),
            .focusOff: ("3. Switch it off", "Everything returns to its place."),
            .clipsCopy: ("1. Copy", "The way you always do."),
            .clipsOpen: ("2. ⌥V", "See what you copied."),
            .clipsPaste: ("3. Click", "Pasted into the app you're in."),
        ]
    )
}

@MainActor
final class OnboardingModel: ObservableObject {
    enum Page: Int, CaseIterable { case hello, permissions, everyday, tiling, transit, focus, clips, ready }

    @Published var page: Page = .hello {
        didSet { playing = nil }
    }
    /// The one demo that is playing, if any.
    @Published var playing: Demo?
    @Published var accessibility = AXIsProcessTrusted()
    @Published var shortcutTried = false
    /// Starts as the Mac has it, so going through the welcome again doesn't turn it off.
    @Published var opensAtLogin = OnboardingOptions.loginItem == "on" || SMAppService.mainApp.status == .enabled
    @Published var clipsOn: Bool
    /// False when the menu bar icon is hidden (crowded bar, notch): the last page says so in words.
    @Published var menuBarIconFound = true

    let shortcuts: ShortcutManager
    let clips: ClipStore
    /// Only the Clips page, for people who had Orbit before Clips.
    let clipsOnly: Bool
    let copy = OnboardingOptions.copy
    var onFinish: () -> Void = {}

    init(shortcuts: ShortcutManager, clips: ClipStore, clipsOnly: Bool = false) {
        self.shortcuts = shortcuts
        self.clips = clips
        self.clipsOnly = clipsOnly
        clipsOn = clips.isOn
        if clipsOnly { page = .clips }
    }

    /// The permission and the Clips switch can change while the window is open.
    func refresh() {
        let trusted = AXIsProcessTrusted()
        if accessibility != trusted { accessibility = trusted }
        if clipsOn != clips.isOn { clipsOn = clips.isOn }
    }

    var canContinue: Bool {
        page != .permissions || accessibility || !OnboardingOptions.requiresAccessibility
    }

    func next() {
        guard canContinue else { return }
        if clipsOnly { return onFinish() }
        if page == .permissions { applyLoginItem() }
        if let next = Page(rawValue: page.rawValue + 1) { page = next } else { onFinish() }
    }

    func back() {
        if let previous = Page(rawValue: page.rawValue - 1) { page = previous }
    }

    func toggle(_ demo: Demo) {
        playing = playing == demo ? nil : demo
    }

    private func applyLoginItem() {
        guard OnboardingOptions.loginItem != "hidden" else { return }
        do {
            if opensAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("[Orbit] open at login failed: %@", error.localizedDescription)
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    static let size = CGSize(width: 920, height: 640)
    private var copy: OnboardingCopy { model.copy }
    private let everySecond = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let content = VStack(spacing: 0) {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(model.page)
                .transition(.opacity)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeInOut(duration: 0.2), value: model.page)
        .onReceive(everySecond) { _ in model.refresh() }

        if OnboardingOptions.followsSystemLook {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else {
            content.background(Color(red: 0.055, green: 0.055, blue: 0.067)).environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder private var page: some View {
        switch model.page {
        case .hello: hello
        case .permissions: PermissionsPage(model: model)
        case .everyday: cardPage(copy.everydayTitle, copy.everydayBody, demos: Demo.everyday, columns: 3)
        case .tiling: cardPage(copy.tilingTitle, copy.tilingBody, demos: Demo.tiling, columns: 2)
        case .transit: cardPage(copy.transitTitle, copy.transitBody, demos: Demo.transit, columns: 3)
        case .focus: cardPage(copy.focusTitle, copy.focusBody, demos: Demo.focus, columns: 3)
        case .clips: cardPage(model.clipsOnly ? copy.clipsNewTitle : copy.clipsTitle, model.clipsOn ? copy.clipsBody : copy.clipsOffBody,
                              demos: Demo.clips, columns: 3)
        case .ready: ready
        }
    }

    // MARK: Pages

    private var hello: some View {
        VStack(spacing: 28) {
            ZStack {
                MockDesktop(scene: DesktopScript.poster(.intro))
                RingDemo(demo: .intro, isPlaying: true, scale: 0.8)
            }
            .frame(width: 600, height: 330)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))

            heading(copy.helloTitle, copy.helloBody)
        }
        .padding(.top, 44)
    }

    private func cardPage(_ title: String, _ body: String, demos: [Demo], columns: Int) -> some View {
        VStack(spacing: 24) {
            heading(title, body)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: columns), spacing: 16) {
                ForEach(demos) { demo in
                    DemoCard(demo: demo, text: text(for: demo), clipsShortcut: clipsShortcut, isPlaying: model.playing == demo,
                             height: columns == 3 ? 140 : 150) { model.toggle(demo) }
                }
            }
            .padding(.horizontal, columns == 3 ? 44 : 130)
        }
        .padding(.top, 40)
    }

    /// The keys that open Clips, or nil when they can't (Clips is off, or the ring or another app has them).
    private var clipsShortcut: KeyCombo? {
        model.clipsOn && model.shortcuts.clipsError == nil ? model.shortcuts.clipsCombo : nil
    }

    /// A card's wording, true to how Orbit is set up on this Mac.
    private func text(for demo: Demo) -> (title: String, body: String) {
        guard let text = copy.cards[demo] else { return ("", "") }
        switch demo {
        case .clipsOpen:
            guard let clipsShortcut else { return ("2. Open Clips", "From the ring or Orbit's menu.") }
            return (text.title.replacingOccurrences(of: "⌥V", with: clipsShortcut.displayString), text.body)
        case .clipsPaste where !model.accessibility:
            return ("3. Click one, then press ⌘V", "Allow Accessibility to paste in one click.")
        default:
            return text
        }
    }

    private var ready: some View {
        VStack(spacing: 22) {
            Image(systemName: "circle.hexagongrid.circle")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(OnboardingOptions.accent)
            heading(copy.readyTitle, copy.readyBody)
            if !model.menuBarIconFound {
                Text("Orbit's icon is hidden by a crowded menu bar. The shortcut still works.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func heading(_ title: String, _ body: String) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 30, weight: .semibold, design: .rounded))
            Text(body)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            Button(action: model.back) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .background(Circle().fill(.primary.opacity(0.08)))
            .opacity(model.page == .hello || model.clipsOnly ? 0 : 1)
            .disabled(model.page == .hello || model.clipsOnly)

            HStack(spacing: 6) {
                ForEach(OnboardingModel.Page.allCases, id: \.self) { page in
                    Capsule()
                        .fill(page == model.page ? AnyShapeStyle(OnboardingOptions.accent) : AnyShapeStyle(.primary.opacity(0.18)))
                        .frame(width: page == model.page ? 22 : 12, height: 4)
                }
            }
            .opacity(model.clipsOnly ? 0 : 1)
            Spacer()
            Button(action: model.next) {
                HStack(spacing: 8) {
                    Text(continueTitle)
                    Text("↩").opacity(0.55)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(Capsule().fill(OnboardingOptions.accent))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .opacity(model.canContinue ? 1 : 0.35)
            .disabled(!model.canContinue)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
    }

    private var continueTitle: String {
        switch model.page {
        case _ where model.clipsOnly: "Got it"
        case .hello: copy.helloButton
        case .ready: "Press \(model.shortcuts.combo.displayString)"
        default: "Continue"
        }
    }
}

// MARK: - Cards

private struct DemoCard: View {
    let demo: Demo
    let text: (title: String, body: String)
    let clipsShortcut: KeyCombo?
    let isPlaying: Bool
    let height: CGFloat
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if demo.usesRing {
                        RingDemo(demo: demo, isPlaying: isPlaying, scale: 0.42)
                    } else if Demo.transit.contains(demo) {
                        TransitDemo(demo: demo, isPlaying: isPlaying)
                    } else if Demo.focus.contains(demo) {
                        FocusDemo(demo: demo, isPlaying: isPlaying)
                    } else if Demo.clips.contains(demo) {
                        ClipsDemo(demo: demo, isPlaying: isPlaying, shortcut: clipsShortcut)
                    } else {
                        DesktopDemo(demo: demo, isPlaying: isPlaying)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(Color.black.opacity(0.35))
                .clipped()

                Button(action: toggle) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(OnboardingOptions.accent))
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel(isPlaying ? "Stop \(text.title) demo" : "Play \(text.title) demo")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(text.title).font(.system(size: 14, weight: .semibold))
                Text(text.body).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1)))
    }
}

// MARK: - Permissions page

private struct PermissionsPage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 26) {
            VStack(spacing: 10) {
                Text(model.copy.permissionsTitle).font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(model.copy.permissionsBody).font(.system(size: 15)).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                row("accessibility", "Accessibility",
                    OnboardingOptions.requiresAccessibility ? model.copy.accessibilityNeeded : model.copy.accessibilitySkippable) {
                    if model.accessibility { granted } else { Button("Grant Access", action: grantAccessibility) }
                }
                Divider()
                if OnboardingOptions.loginItem != "hidden" {
                    row("power", "Open at login", "Start Orbit when you turn on your Mac.") {
                        Toggle("", isOn: $model.opensAtLogin).labelsHidden().toggleStyle(.switch)
                    }
                    Divider()
                }
                row("keyboard", "Shortcut", "Click to change it.") {
                    ShortcutRecorder(shortcuts: model.shortcuts)
                }
                Divider()
                row("hand.tap", "Try it", "Press \(model.shortcuts.combo.displayString) now.") {
                    if model.shortcutTried { granted } else { Text("Waiting…").foregroundStyle(.secondary) }
                }
            }
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(width: 560)
        }
        .tint(OnboardingOptions.accent)
    }

    private var granted: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String,
                     @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(OnboardingOptions.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    /// Asks macOS to list Orbit under Accessibility, then opens that pane.
    private func grantAccessibility() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Click, then press the new shortcut. Esc cancels.
private struct ShortcutRecorder: View {
    @ObservedObject var shortcuts: ShortcutManager
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? shortcuts.combo.displayString : "Press keys…") {
            monitor == nil ? start() : stop()
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        shortcuts.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if let combo = KeyCombo(event: event) {
                shortcuts.update(combo)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        shortcuts.resume()
    }
}

// MARK: - Menu bar bubble

/// Sits under the menu bar icon on the last page.
struct OnboardingBubble: View {
    let text: String

    static let size = CGSize(width: 190, height: 62)

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "arrowtriangle.up.fill").font(.system(size: 12))
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(OnboardingOptions.accent))
        }
        .foregroundStyle(OnboardingOptions.accent)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
    }
}
