import AppKit
import Combine
import SwiftUI

/// Orbit's menu bar icon and the glass panel it opens: Clips, then Transit and Focus as cards with their
/// switches (each opens its settings right below when on), then Settings, Welcome, Updates and Quit.
/// The panel floats under the icon and closes on a click elsewhere, Esc, or switching apps.
@MainActor
final class OrbitMenu: NSObject {
    private let controller: RadialMenuController
    private let onboarding: OnboardingWindowController
    private let shortcuts: ShortcutManager
    private let updates: Updates
    private let transit: TransitService
    private let focus: FocusService
    private let clips: ClipsController
    private let icon = OrbitIconModel()
    private let model = OrbitPanelModel()
    private var panel: OrbitPanelWindow?
    private var monitors: [Any] = []
    private var openMonitors: [Any] = []
    private var workspaceObserver: NSObjectProtocol?
    private var watching: Set<AnyCancellable> = []
    private var item: NSStatusItem?
    private var hideGeneration = 0

    /// Room around the card inside the panel window, for its shadow.
    private static let margin: CGFloat = 26
    private static let topGap: CGFloat = 5

    init(controller: RadialMenuController, onboarding: OnboardingWindowController, shortcuts: ShortcutManager,
         updates: Updates, transit: TransitService, focus: FocusService, clips: ClipsController) {
        self.focus = focus
        self.clips = clips
        self.controller = controller
        self.onboarding = onboarding
        self.shortcuts = shortcuts
        self.updates = updates
        self.transit = transit
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: OrbitIconView.iconWidth)
        item.button?.setAccessibilityLabel("Orbit")
        if let button = item.button {
            let host = PassThroughHostingView(rootView: OrbitIconView(model: icon, focus: focus))
            host.frame = button.bounds
            host.autoresizingMask = [.width, .height]
            button.addSubview(host)
            button.target = self
            button.action = #selector(iconClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        self.item = item

        // Room for the countdown beside the icon during a Focus session.
        focus.$sessionEnd.map { $0 != nil }.removeDuplicates().sink { [weak self] timing in
            self?.item?.length = OrbitIconView.iconWidth + (timing ? OrbitIconView.timerWidth : 0)
        }.store(in: &watching)
        updates.$canCheck.sink { [model] in model.canCheck = $0 }.store(in: &watching)
        shortcuts.$combo.sink { [model] in model.shortcut = $0.displayString }.store(in: &watching)

        shortcuts.$clipsCombo.sink { [model] in model.clipsShortcut = $0.displayString }.store(in: &watching)
        clips.store.$isOn.sink { [shortcuts] in shortcuts.setClipsKey($0) }.store(in: &watching)
        shortcuts.onClips = { [weak self] in self?.toggleClips() }
        controller.openClips = { [weak self] in self?.toggleClips() }

        // Only a copy made by hand flies to the icon. One an app made by itself is kept quietly.
        clips.store.onCopy = { [weak self] clip, byHand in
            guard byHand, let self, let window = self.item?.button?.window else { return }
            self.clips.fly(clip, to: window.frame) { [icon = self.icon] in icon.gulps += 1 }
        }

        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: moved) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { moved($0); return $0 }) { monitors.append(m) }
    }

    /// The icon leans toward the pointer and swells as it comes within about 140 points.
    private func pointerMoved() {
        guard let window = item?.button?.window else { return }
        let frame = window.frame
        let p = NSEvent.mouseLocation
        let dx = max(frame.minX - p.x, 0, p.x - frame.maxX)
        let dy = max(frame.minY - p.y, 0, p.y - frame.maxY)
        let near = max(0, 1 - hypot(dx, dy) / 140)
        let lean = near > 0 ? max(-1, min(1, (p.x - frame.midX) / 140)) * 2.5 * near : 0
        guard abs(near - icon.near) > 0.01 || abs(lean - icon.lean) > 0.1 else { return }
        icon.near = near
        icon.lean = lean
    }

    @objc private func iconClicked() {
        if clips.isShown || clips.justClosed { return clips.hide() }
        if model.shown { hide() } else { show() }
    }

    // MARK: Panel

    private func makePanel() -> OrbitPanelWindow {
        let panel = OrbitPanelWindow()
        let view = OrbitPanelView(model: model, clips: clips.store, transit: transit, focus: focus, actions: .init(
            close: { [weak self] in self?.hide() },
            clips: { [weak self] in self?.openClips() },
            openRing: { [weak self] in self?.run { $0.controller.toggle() } },
            settings: { [weak self] in self?.run { $0.controller.showSettings() } },
            welcome: { [weak self] in self?.run { $0.onboarding.show() } },
            updates: { [weak self] in self?.run { $0.updates.checkNow() } },
            quit: { NSApp.terminate(nil) }))
        let host = NSHostingView(rootView: view
            .padding(.horizontal, Self.margin)
            .padding(.top, Self.topGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.hide() }
        panel.onKey = { [weak self] e in self?.keyEquivalent(e) ?? false }
        return panel
    }

    /// Hides the panel, then runs an action that opens something else.
    private func run(_ action: @escaping @MainActor (OrbitMenu) -> Void) {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { action(self) }
        }
    }

    /// The menu tucks away and the Clips panel slides in on the same screen.
    private func openClips() {
        guard let screen = item?.button?.window?.screen ?? NSScreen.main else { return }
        run { $0.clips.show(on: screen) }
    }

    /// The Clips shortcut: the panel slides in on the screen the pointer is on, or out again.
    private func toggleClips() {
        if clips.isShown { return clips.hide() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        controller.dismiss()
        if model.shown { run { $0.clips.show(on: screen) } } else { clips.show(on: screen) }
    }

    private func show() {
        guard let button = item?.button, let buttonWindow = button.window,
              let screen = buttonWindow.screen ?? NSScreen.main else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hideGeneration += 1

        focus.refreshNow(reorder: true)
        if transit.isOn { transit.loadAddable() }

        let visible = screen.visibleFrame
        let width = OrbitPanelView.width + Self.margin * 2
        let cardX = min(max(buttonWindow.frame.midX - OrbitPanelView.width / 2, visible.minX + 8),
                        visible.maxX - 8 - OrbitPanelView.width)
        // Just after launch the icon may not have its place yet: hang from the menu bar then.
        let top = buttonWindow.frame.minY > visible.midY ? buttonWindow.frame.minY : visible.maxY
        panel.setFrame(NSRect(x: cardX - Self.margin, y: visible.minY, width: width, height: top - visible.minY),
                       display: false)
        model.maxHeight = top - visible.minY - Self.topGap - 40
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        button.highlight(true)
        Glass.tap()

        model.shown = false
        DispatchQueue.main.async { [model] in withAnimation(Glass.spring) { model.shown = true } }

        let outside: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: outside) {
            openMonitors.append(m)
        }
        // A click on the panel's clear margin, below or beside the card, closes it too.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, e.window === panel else { return e }
                let p = e.locationInWindow
                let card = NSRect(x: Self.margin, y: panel.frame.height - Self.topGap - self.model.cardHeight,
                                  width: OrbitPanelView.width, height: self.model.cardHeight)
                if card.contains(p) { return e }
                self.hide()
                return nil
            }
        }) { openMonitors.append(m) }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                // A window just picked in Focus coming forward: stay open for the next pick.
                if self.focus.isBringingForward(pid) { self.panel?.makeKey() } else { self.hide() }
            }
        }
    }

    private func hide() {
        guard model.shown, let panel else { return }
        openMonitors.forEach(NSEvent.removeMonitor)
        openMonitors = []
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
        item?.button?.highlight(false)
        withAnimation(.easeIn(duration: 0.14)) { model.shown = false }
        hideGeneration += 1
        let generation = hideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideGeneration == generation else { return }
                panel.orderOut(nil)
            }
        }
    }

    /// ⌘Q quits, ⌘, opens Settings, ⌘W closes, as they did in the menu.
    private func keyEquivalent(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        switch e.charactersIgnoringModifiers {
        case "q": NSApp.terminate(nil)
        case ",": run { $0.controller.showSettings() }
        case "w": hide()
        default: return false
        }
        return true
    }

    #if DEBUG
    /// Runs Focus's order test with the panel open.
    func orderTest(pids: [pid_t]) async {
        show()
        await focus.orderTest(pids: pids) { model.shown }
    }

    /// `-panelShot <file>`: open the panel for a moment, take a picture of just its window
    /// (with the desktop blurred behind it), close it and quit.
    func shoot(to url: URL, transitOn: Bool) {
        if transitOn { transit.loadPreview() }
        focus.loadPreview(on: true)
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                NSLog("[Orbit] panel shot: open=%d card=%.0f max=%.0f", self.model.shown ? 1 : 0, self.model.cardHeight, self.model.maxHeight)
                let id = CGWindowID(panel.windowNumber)
                if let image = CGWindowListCreateImage(.null, .optionIncludingWindow, id, [.bestResolution]) {
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    NSLog("[Orbit] panel shot written: %@", url.path)
                } else {
                    NSLog("[Orbit] panel shot failed")
                }
                self.hide()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
            }
        }
    }
    #endif
}

/// What the panel's SwiftUI side needs from outside.
@MainActor
final class OrbitPanelModel: ObservableObject {
    @Published var shown = false
    @Published var canCheck = false
    @Published var shortcut = "⌥Space"
    @Published var clipsShortcut = "⌥V"
    @Published var maxHeight: CGFloat = 900
    /// The card's height as laid out, so clicks on the clear margin around it can close the panel.
    var cardHeight: CGFloat = 0
}

/// The borderless, non-activating window the panel lives in: it can take keys (Esc, ⌘Q) without
/// bringing Orbit forward or taking the front app's focus away.
final class OrbitPanelWindow: NSPanel {
    var onCancel: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKey?(event) == true || super.performKeyEquivalent(with: event)
    }
}

// MARK: The panel

struct OrbitPanelView: View {
    struct Actions {
        var close: () -> Void
        var clips: () -> Void
        var openRing: () -> Void
        var settings: () -> Void
        var welcome: () -> Void
        var updates: () -> Void
        var quit: () -> Void
    }

    @ObservedObject var model: OrbitPanelModel
    let clips: ClipStore
    @ObservedObject var transit: TransitService
    @ObservedObject var focus: FocusService
    let actions: Actions
    /// Off for still pictures, which can't draw a scroll view.
    var scrolls = true
    @State private var contentHeight: CGFloat = 0

    static let width: CGFloat = 324
    static let padding: CGFloat = 12
    static let radius: CGFloat = 26
    /// The width inside a card.
    static let inner: CGFloat = width - padding * 2 - 24

    var body: some View {
        Group {
            if scrolls {
                ScrollView(.vertical, showsIndicators: false) {
                    card.background(GeometryReader { geo in
                        Color.clear.onAppear { fit(geo.size.height) }
                            .onChange(of: geo.size.height) { _, h in fit(h) }
                    })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(contentHeight, model.maxHeight))
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            } else {
                card
            }
        }
        .frame(width: Self.width)
        .background { backdrop }
        .onChange(of: model.maxHeight) { _, _ in model.cardHeight = min(contentHeight, model.maxHeight) }
        .scaleEffect(model.shown ? 1 : 0.94, anchor: .top)
        .offset(y: model.shown ? 0 : -6)
        .opacity(model.shown ? 1 : 0)
    }

    /// The panel grows and shrinks on the same spring as what's inside it.
    private func fit(_ height: CGFloat) {
        guard height != contentHeight else { return }
        model.cardHeight = min(height, model.maxHeight)
        if contentHeight == 0 { contentHeight = height } else { withAnimation(Glass.spring) { contentHeight = height } }
    }

    private var card: some View {
        VStack(spacing: 10) {
            header
            ClipsRow(store: clips, shortcut: model.clipsShortcut, open: actions.clips)
            TransitMenuView(transit: transit, close: actions.close)
            FocusSection(focus: focus)
            footer
        }
        .padding(Self.padding)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var backdrop: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        return ZStack {
            shape.fill(Color.black.opacity(0.18)).blur(radius: 18).offset(y: 12).padding(6)
            FrostedBackdrop().clipShape(shape)
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.32), Color.white.opacity(0.08)],
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.75), Color.white.opacity(0.15)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
            shape.strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5).padding(-0.5)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(red: 0.42, green: 0.55, blue: 1), Color(red: 0.55, green: 0.33, blue: 0.95)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "circle.hexagongrid.circle").font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)
            .shadow(color: Color(red: 0.5, green: 0.4, blue: 1).opacity(0.4), radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text("Orbit").font(.system(size: 15, weight: .semibold))
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary).contentTransition(.opacity)
            }
            Spacer()
            Button(action: actions.openRing) {
                HStack(spacing: 5) {
                    Image(systemName: "circle.circle").font(.system(size: 11, weight: .semibold))
                    Text(model.shortcut).font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .glassCapsule()
            }
            .buttonStyle(GlassPress())
            .help("Open the ring")
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 2)
    }

    private var status: String {
        switch (transit.isOn, focus.isOn) {
        case (true, true): "Transit and Focus are on"
        case (true, false): "Transit is on"
        case (false, true): "Focus is on"
        case (false, false): "Everything at a press"
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: actions.settings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text("Settings").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text("⌘,").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .glassCapsule()
                .contentShape(Capsule())
            }
            .buttonStyle(GlassPress())
            round("hand.wave.fill", help: "Show Welcome", action: actions.welcome)
            round("arrow.down.circle.fill", help: "Check for Updates", action: actions.updates)
                .disabled(!model.canCheck)
                .opacity(model.canCheck ? 1 : 0.45)
            round("power", help: "Quit Orbit  ⌘Q", action: actions.quit)
        }
        .padding(.top, 2)
    }

    private func round(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 38, height: 38)
                .glassCapsule()
                .contentShape(Circle())
        }
        .buttonStyle(GlassPress(scale: 0.92))
        .help(help)
    }
}

// MARK: Transit

/// The Transit card: icon, title, what it's doing and a switch. When on, a second card opens below
/// with the lines (tap to switch, + to start one), the apps in this line as tiles in swipe order
/// (click to go there, drag to reorder, × to take out) and Add App / Close Line.
struct TransitMenuView: View {
    @ObservedObject var transit: TransitService
    let close: () -> Void
    @State private var hovered: Int?
    @State private var rowHover = false
    @State private var switching: Bool?
    /// While a tile is being dragged: which one, where the pointer is, and the order so far.
    @State private var dragged: UInt?
    @State private var dragPoint: CGPoint = .zero
    @State private var dragOrder: [UInt]?
    @Namespace private var space

    static let width: CGFloat = OrbitPanelView.width - OrbitPanelView.padding * 2

    var body: some View {
        VStack(spacing: 8) {
            header
            if transit.isOn {
                VStack(alignment: .leading, spacing: 12) {
                    lines
                    tiles
                    actions
                }
                .padding(12)
                .glass(20)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                                                    .combined(with: .offset(y: -8)),
                                        removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .top))))
            }
        }
    }

    private var line: TransitService.Line {
        transit.lines.indices.contains(transit.currentLine) ? transit.lines[transit.currentLine] : TransitService.Line()
    }

    /// Turning Transit on or off moves every window, which holds up drawing: let the switch slide
    /// across first, then do it.
    private func toggle() {
        guard switching == nil else { return }
        switching = !transit.isOn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(Glass.spring) {
                _ = transit.toggle()
                switching = nil
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 11) {
            GlyphTile(symbol: "rectangle.stack.fill", tint: Color(red: 0.2, green: 0.5, blue: 1), on: transit.isOn)
            VStack(alignment: .leading, spacing: 1) {
                Text("Transit").font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            GlassToggle(isOn: switching ?? transit.isOn, action: toggle)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .glass(20, lit: rowHover)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { rowHover = h } }
        .onTapGesture { Glass.tap(.levelChange); toggle() }
    }

    private var subtitle: String {
        guard transit.isOn else { return "Every window full screen, in one line" }
        let count = line.stops.count
        return "Line \(transit.currentLine + 1) · \(count) window\(count == 1 ? "" : "s") · swipe or ⌥S"
    }

    // MARK: Lines

    private var lines: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Lines")
            HStack(spacing: 2) {
                ForEach(transit.lines.indices, id: \.self) { l in
                    let current = l == transit.currentLine
                    let count = transit.lines[l].stops.count
                    Button {
                        Glass.tap(.alignment)
                        withAnimation(Glass.spring) { transit.switchLine(to: l) }
                    } label: {
                        VStack(spacing: 0) {
                            Text("\(l + 1)").font(.system(size: 14, weight: .semibold))
                            Text("\(count) window\(count == 1 ? "" : "s")").font(.system(size: 9.5))
                                .foregroundStyle(current ? Color.accentColor : Color.secondary)
                        }
                        .foregroundStyle(current ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if current {
                                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.clear).glass(11, lit: true)
                                    .matchedGeometryEffect(id: "line", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPress(scale: 0.94))
                }
                if transit.lines.count < TransitService.maxLines {
                    Button {
                        Glass.tap(.alignment)
                        withAnimation(Glass.spring) { transit.newLine() }
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                            Text("New").font(.system(size: 9.5))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPress(scale: 0.94))
                }
            }
            .padding(2)
            .well(13)
        }
    }

    // MARK: App tiles

    private static let columns = 4
    private static let spacing: CGFloat = 8
    private static let tileHeight: CGFloat = 48
    private static var tilesWidth: CGFloat { OrbitPanelView.inner }
    private static var tileWidth: CGFloat {
        (tilesWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns)
    }

    /// Where slot `i` sits (its centre), four per row in swipe order.
    private static func center(of i: Int) -> CGPoint {
        CGPoint(x: CGFloat(i % columns) * (tileWidth + spacing) + tileWidth / 2,
                y: CGFloat(i / columns) * (tileHeight + spacing) + tileHeight / 2)
    }

    /// The slot nearest to a point, among `count` slots.
    private static func slot(at p: CGPoint, count: Int) -> Int {
        let col = min(max(Int(p.x / (tileWidth + spacing)), 0), columns - 1)
        let row = max(Int(p.y / (tileHeight + spacing)), 0)
        return min(row * columns + col, count - 1)
    }

    private var tiles: some View {
        let items = TransitStripController.items(for: line.stops)
        // Each tile is known by its window, not its place, so a reorder moves tiles instead of
        // swapping what they show.
        let keys = line.stops.map { UInt(CFHash($0.element)) }
        let order = dragOrder ?? keys
        let rows = (items.count + Self.columns - 1) / Self.columns
        return VStack(alignment: .leading, spacing: 6) {
            label("In this line · drag to reorder")
            if items.isEmpty {
                Text("No apps in this line yet. Use Add App below.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .well(12)
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(zip(keys, items)), id: \.0) { key, item in
                        let slot = order.firstIndex(of: key) ?? item.id
                        let lifted = dragged == key
                        tile(item, isCurrent: item.id == line.index, lifted: lifted)
                            .frame(width: Self.tileWidth, height: Self.tileHeight)
                            .position(lifted ? dragPoint : Self.center(of: slot))
                            .zIndex(lifted ? 1 : 0)
                            .gesture(reorder(key, item, keys: keys))
                    }
                }
                .frame(width: Self.tilesWidth,
                       height: CGFloat(rows) * Self.tileHeight + CGFloat(rows - 1) * Self.spacing,
                       alignment: .topLeading)
                .coordinateSpace(name: "tiles")
            }
        }
    }

    /// Press and drag a tile to move it; a press without moving goes to that app. The dragged
    /// tile follows the pointer exactly; only the others animate out of its way.
    private func reorder(_ key: UInt, _ item: TransitStripModel.Item, keys: [UInt]) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("tiles"))
            .onChanged { g in
                let moved = hypot(g.translation.width, g.translation.height)
                guard dragged == key || moved > 4 else { return }
                var noAnimation = Transaction()
                noAnimation.disablesAnimations = true
                withTransaction(noAnimation) {
                    if dragged == nil { dragged = key; dragOrder = keys; hovered = nil; Glass.tap() }
                    dragPoint = g.location
                }
                let target = Self.slot(at: g.location, count: keys.count)
                if var order = dragOrder, let from = order.firstIndex(of: key), from != target {
                    order.remove(at: from)
                    order.insert(key, at: target)
                    Glass.tap(.alignment)
                    withAnimation(Glass.spring) { dragOrder = order }
                }
            }
            .onEnded { _ in
                guard dragged == key else {
                    transit.jump(to: item.id)
                    close()
                    return
                }
                // Drop: the line takes the new order and the tile glides into its slot.
                let to = dragOrder?.firstIndex(of: key) ?? item.id
                withAnimation(Glass.spring) {
                    if to != item.id { transit.move(from: item.id, to: to) }
                    dragged = nil
                    dragOrder = nil
                }
            }
    }

    private func tile(_ item: TransitStripModel.Item, isCurrent: Bool, lifted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            Color.clear
                .glass(13, lit: lifted || hovered == item.id)
                .overlay {
                    if isCurrent { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .overlay {
                    if let icon = item.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
                }
                .contentShape(shape)
            if let badge = item.badge {
                Text("\(badge)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(Color.accentColor))
                    .offset(x: -4, y: 4)
                    .allowsHitTesting(false)
            }
            if hovered == item.id && dragged == nil {
                Button { withAnimation(Glass.spring) { transit.remove(at: item.id) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .glassCapsule()
                }
                .buttonStyle(GlassPress(scale: 0.85))
                .help("Take out of the line (the window stays open)")
                .offset(x: 5, y: -5)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .scaleEffect(lifted ? 1.1 : 1)
        .shadow(color: .black.opacity(lifted ? 0.22 : 0), radius: 10, y: 6)
        .help(item.name)
        .onHover { h in withAnimation(Glass.snappy) { hovered = h ? item.id : (hovered == item.id ? nil : hovered) } }
    }

    // MARK: Add / close

    private var actions: some View {
        HStack(spacing: 8) {
            Button { popAddMenu() } label: {
                pill("plus.rectangle.on.rectangle", "Add App")
            }
            .buttonStyle(GlassPress())
            if transit.currentLine > 0 {
                Button {
                    withAnimation(Glass.spring) { transit.deleteLine(transit.currentLine) }
                } label: {
                    pill("xmark.rectangle", "Close Line \(transit.currentLine + 1)")
                }
                .buttonStyle(GlassPress())
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
    }

    private func pill(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .glassCapsule()
        .contentShape(Capsule())
    }

    /// The open windows not in a line, as a small menu under the pointer.
    private func popAddMenu() {
        let menu = NSMenu()
        if transit.addable.isEmpty {
            let none = NSMenuItem(title: "Every open window is in a line", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for stop in transit.addable {
            let title = stop.title == stop.appName ? stop.appName : "\(stop.appName) · \(stop.title)"
            let add = ClosureMenuItem(title: title, keyEquivalent: "") { [transit] in
                withAnimation(Glass.spring) { transit.add(stop) }
            }
            if let url = stop.appURL { add.image = ClosureMenuItem.small(AppIconCache.icon(for: url)) }
            menu.addItem(add)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.tertiary)
            .padding(.leading, 2)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, keyEquivalent: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { MainActor.assumeIsolated { run() } }

    static func small(_ icon: NSImage) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
    }
}
