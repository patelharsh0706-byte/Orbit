import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Borderless, transparent panel that can take key focus (for Esc / arrows)
/// without activating Orbit or stealing focus from the frontmost app's menu bar.
final class OrbitPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true // resets `level`, so set the level after it
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Presents the menu at the cursor and turns mouse / scroll / key input into state changes.
@MainActor
final class RadialMenuController {
    private let state: AppState
    private let service: SystemControlService
    private let shortcuts: ShortcutManager
    private let windowService = WindowService()
    private let settingsPanes = SettingsPaneService()
    private let media = MediaService()
    /// Keeps the player's song and play state current while it's open.
    private var playerTimer: Timer?
    private var isRefreshingPlayer = false
    /// Windows step 1 list, kept so "back" from the layout step can restore it.
    private var openWindows: [OpenWindow] = []

    // Window Tile: the screen the pointer opened Orbit on, its windows front to back,
    // the slot order picked by hand, the last tiled windows, and the apps Clean Space hid.
    private var pointerScreen: NSScreen?
    private var tileWindows: [OpenWindow] = []
    private var tilePicks: [OpenWindow] = []
    private var lastTiledIDs: [CGWindowID] = []
    /// Where each tiled window was before Orbit first tiled it (top-left global coordinates),
    /// for Untile. Kept only while Orbit runs.
    private var untileFrames: [CGWindowID: CGRect] = [:]
    private var cleanSpaceHidden: [pid_t] = []

    private lazy var panel: OrbitPanel = {
        let frame = NSRect(x: 0, y: 0, width: RadialMenuView.panelWidth, height: RadialMenuView.panelHeight)
        let panel = OrbitPanel(contentRect: frame)
        let host = NSHostingView(rootView: RadialMenuView(state: state))
        host.frame = frame
        panel.contentView = host
        return panel
    }()

    private var settingsWindow: NSWindow?
    private var monitors: [Any] = []
    private var hoverTimer: Timer?
    private var lastMouse: CGPoint = .zero
    private var scrollAccumulator: CGFloat = 0
    /// Ring centre in screen coordinates (AppKit, y-up).
    private var center: CGPoint = .zero

    // Hold mode: the shortcut opened the menu and its modifiers (e.g. ⌥) are still down.
    private var isHolding = false
    /// Something was chosen during the hold (pointed at a segment or tapped the key),
    /// so releasing the modifiers commits it. A plain quick press leaves the menu open.
    private var holdChoseSomething = false
    /// The pointer left the centre during the hold. Coming back to it then arms "release to cancel";
    /// a pointer that never moved (Space-tapping through windows) still commits on release.
    private var pointerLeftCenter = false
    /// Taps / a release that arrived while the window list was still loading.
    private var pendingSteps = 0
    private var pendingCommit = false

    /// Inside this radius the pointer selects nothing (and clicks mean "back").
    private let deadZone: CGFloat = RadialMenuView.innerRadius - 8
    /// Trackpad pixels that count as one scroll step.
    private let trackpadStep: CGFloat = 24

    private let updates: Updates
    private let transit: TransitService
    /// Set by the app delegate once Focus exists.
    var focus: FocusService?
    /// Set at launch; Settings can turn it off and empty it.
    var clips: ClipStore?
    /// Closes the ring and slides the Clips panel in. Set by Orbit's menu, which owns the panel.
    var openClips: (() -> Void)?

    init(state: AppState, service: SystemControlService, shortcuts: ShortcutManager, updates: Updates,
         transit: TransitService) {
        self.state = state
        self.transit = transit
        self.service = service
        self.shortcuts = shortcuts
        self.updates = updates
    }

    // MARK: - Presentation

    func toggle() {
        state.isPresented ? dismiss() : present()
    }

    /// The activation shortcut was pressed. Opens the menu and starts a hold; pressing it
    /// again while still holding the modifiers steps forward instead of closing.
    func shortcutPressed() {
        if !state.isPresented {
            present()
            isHolding = true
            holdChoseSomething = false
            pointerLeftCenter = false
            shortcuts.beginHold()
        } else if isHolding {
            holdStep(1)
        } else {
            dismiss()
        }
    }

    /// The shortcut + ⇧ while holding: step backwards.
    func shortcutStepBack() {
        if isHolding { holdStep(-1) }
    }

    /// The shortcut's modifiers + Z while holding: go back a level without choosing anything
    /// (layouts → windows, a fan → the ring, the ring → closed). Letting go then commits nothing.
    func shortcutBack() {
        guard isHolding, state.status == nil else { return }
        holdChoseSomething = false
        pendingSteps = 0
        pendingCommit = false
        back()
    }

    func present() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        pointerScreen = screen
        // Keep the ring itself on screen; the transparent panel around it may overhang.
        let ring = RadialMenuView.ringExtent
        center = CGPoint(
            x: min(max(mouse.x, visible.minX + ring), visible.maxX - ring),
            y: min(max(mouse.y, visible.minY + ring), visible.maxY - ring)
        )
        let fanReach = RadialMenuView.outerRadius + FanLayout.gap + FanLayout.thumbnails.pillWidth
        state.fanOnRight = center.x + fanReach <= visible.maxX || center.x - fanReach < visible.minX
        lastMouse = mouse
        scrollAccumulator = 0
        state.reset()
        state.transitOn = transit.isOn
        state.focusOn = focus?.isOn ?? false
        service.refreshApps()

        let width = RadialMenuView.panelWidth, height = RadialMenuView.panelHeight
        panel.setFrame(NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height), display: true)
        panel.makeKeyAndOrderFront(nil)
        installMonitors()

        // Next runloop pass, so the panel is on screen in its collapsed state before it springs open.
        DispatchQueue.main.async { [state] in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) { state.isPresented = true }
        }
    }

    func dismiss() {
        guard state.isPresented else { return }
        endHold()
        stopPlayer()
        removeMonitors()
        withAnimation(.easeIn(duration: 0.14)) { state.isPresented = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, !self.state.isPresented else { return }
            self.panel.orderOut(nil)
            self.state.reset()
        }
    }

    #if DEBUG
    var isShown: Bool { state.isPresented }

    /// Chooses Clips in the open ring, as a click would.
    func chooseClipsForTest() { state.selected = .clips; activate(.clips) }

    /// Writes pictures of the Settings window: the top, and scrolled to the bottom.
    func renderSettings(to directory: URL) async {
        showSettings()
        try? await Task.sleep(for: .seconds(0.8))
        guard let view = settingsWindow?.contentView else { return }
        func save(_ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
        }
        save("settings-top")
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        for scroll in scrollViews(in: view) {
            if let doc = scroll.documentView {
                doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.height : 0))
            }
        }
        try? await Task.sleep(for: .seconds(0.5))
        save("settings-bottom")
    }
    #endif

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: .zero,
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Orbit Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(shortcuts: shortcuts, updates: updates, clips: clips))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Input

    private func installMonitors() {
        removeMonitors()

        // Poll the pointer: works whether or not the cursor is over the panel,
        // with no Accessibility permission needed.
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }

        let local = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .scrollWheel: self.handleScroll(event)
            case .leftMouseDown: self.handleClick()
            case .rightMouseDown: self.back()
            case .keyDown: return self.handleKey(event) ? nil : event
            default: return event
            }
            return nil
        }
        // Clicks that land in other apps close the menu.
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        monitors = [local, global].compactMap { $0 }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    private func pointerMoved() {
        if isHolding, !NSEvent.modifierFlags.contains(shortcuts.combo.modifierFlags) {
            holdReleased()
        }

        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse

        if isHolding {
            let inCenter = hypot(mouse.x - center.x, mouse.y - center.y) <= deadZone
            if !inCenter { pointerLeftCenter = true }
            let armed = pointerLeftCenter && inCenter
            if armed != state.cancelArmed { state.cancelArmed = armed }
        }

        guard state.status == nil, let slot = slot(at: mouse) else { return }
        switch state.mode {
        case .browsing:
            let segment = Segment(rawValue: slot)!
            if segment != state.selected { state.selected = segment }
            if isHolding { holdChoseSomething = true }
        case .player:
            if let control = playerControl(at: mouse), control != state.playerControl { state.playerControl = control }
        case .picking, .adjusting:
            break
        }
    }

    /// Ring slot under a screen point, by angle from the ring centre; nil inside the dead zone.
    private func slot(at point: CGPoint) -> Int? {
        let dx = point.x - center.x
        let dy = center.y - point.y // flip to SwiftUI's y-down so angles match RadialMenuView
        guard hypot(dx, dy) > deadZone else { return nil }
        let degrees = atan2(dy, dx) * 180 / .pi
        let index = Int(((degrees + 90) / Segment.sweep).rounded())
        let count = AppState.slotCount
        return (index % count + count) % count
    }

    private func handleScroll(_ event: NSEvent) {
        guard state.status == nil else { return }
        // Positive = scroll "up" in the user's chosen direction.
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        let step: Int
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += delta
            guard abs(scrollAccumulator) >= trackpadStep else { return }
            step = scrollAccumulator > 0 ? 1 : -1
            scrollAccumulator = 0
        } else {
            guard delta != 0 else { return }
            step = delta > 0 ? 1 : -1
        }

        switch state.mode {
        case .browsing: state.cycleSegment(by: -step) // scroll down = clockwise
        case .player: movePlayerControl(by: -step)
        case .picking: state.moveOption(by: -step)
        case .adjusting(let segment): adjust(segment, up: step > 0)
        }
    }

    /// Offset from the selected option of the fan pill under a screen point, if any.
    private func fanOffset(at point: CGPoint) -> Int? {
        let dx = point.x - center.x
        let dy = center.y - point.y
        let distance = hypot(dx, dy)
        let fan = state.fanLayout
        let near = RadialMenuView.outerRadius + FanLayout.gap - 6
        guard distance >= near, distance <= near + fan.pillWidth + 12 else { return nil }
        var degrees = atan2(dy, dx) * 180 / .pi // -180...180, clockwise from 3 o'clock
        if !state.fanOnRight { degrees = 180 - (degrees < 0 ? degrees + 360 : degrees) }
        let offset = Int((degrees / fan.stepDegrees).rounded())
        guard abs(offset) <= fan.visibleRange,
              state.options.indices.contains(state.optionIndex + offset) else { return nil }
        return offset
    }

    private func handleClick() {
        guard state.status == nil else { return }
        let inCenter = hypot(lastMouse.x - center.x, lastMouse.y - center.y) <= deadZone
        switch state.mode {
        case .browsing: inCenter ? dismiss() : activate(state.selected)
        case .adjusting: inCenter ? back() : dismiss()
        case .player:
            if inCenter {
                back()
            } else if let control = playerControl(at: lastMouse) {
                state.playerControl = control
                runPlayerControl()
            }
        case .picking:
            if inCenter {
                back()
            } else if let offset = fanOffset(at: lastMouse) {
                state.moveOption(by: offset)
                runCurrentOption()
            } else if let slot = slot(at: lastMouse), hypot(lastMouse.x - center.x, lastMouse.y - center.y) <= RadialMenuView.outerRadius,
                      Segment(rawValue: slot)! != state.selected {
                // Clicking another segment on the ring switches to it.
                state.selected = Segment(rawValue: slot)!
                activate(state.selected)
            } else {
                runCurrentOption()
            }
        }
    }

    /// Returns true when the key was handled.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard state.status == nil else { return true }
        if state.mode == .picking(.settings), handleSettingsTyping(event) { return true }
        switch Int(event.keyCode) {
        case kVK_Escape:
            state.mode == .browsing ? dismiss() : back()
        case kVK_ANSI_Z where event.modifierFlags.contains(shortcuts.combo.modifierFlags):
            back()
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
            handleClickEquivalent()
        case kVK_RightArrow, kVK_DownArrow:
            handleScrollEquivalent(-1)
        case kVK_LeftArrow, kVK_UpArrow:
            handleScrollEquivalent(1)
        default:
            return false
        }
        return true
    }

    /// Letters and digits narrow the Settings fan, Delete removes the last one,
    /// and Esc clears the filter before it goes back. Returns true when handled.
    private func handleSettingsTyping(_ event: NSEvent) -> Bool {
        var query = state.query
        switch Int(event.keyCode) {
        case kVK_Delete:
            guard !query.isEmpty else { return true }
            query.removeLast()
        case kVK_Escape:
            guard !query.isEmpty else { return false }
            query = ""
        default:
            guard event.modifierFlags.intersection([.command, .control]).isEmpty,
                  let typed = event.charactersIgnoringModifiers, typed.count == 1,
                  typed.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) else { return false }
            query += typed
        }
        state.query = query
        state.options = settingsPanes.options(matching: query)
        state.optionIndex = 0
        return true
    }

    private func handleClickEquivalent() {
        switch state.mode {
        case .browsing: activate(state.selected)
        case .adjusting: dismiss()
        case .player: runPlayerControl()
        case .picking: runCurrentOption()
        }
    }

    private func handleScrollEquivalent(_ step: Int) {
        switch state.mode {
        case .browsing: state.cycleSegment(by: -step)
        case .player: movePlayerControl(by: -step)
        case .picking: state.moveOption(by: -step)
        case .adjusting(let segment): adjust(segment, up: step > 0)
        }
    }

    // MARK: - Hold mode

    private func endHold() {
        isHolding = false
        state.cancelArmed = false
        shortcuts.endHold()
    }

    /// A tap of the shortcut key while holding: open the highlighted segment, or step its fan.
    private func holdStep(_ step: Int) {
        guard state.status == nil else { return }
        holdChoseSomething = true
        switch state.mode {
        case .browsing:
            activate(state.selected)
        case .picking:
            if state.options.isEmpty { pendingSteps += step } else { state.moveOption(by: step) }
        case .adjusting(let segment):
            adjust(segment, up: step > 0)
        case .player:
            movePlayerControl(by: step)
        }
    }

    /// The modifiers were let go. Commit whatever the hold pointed at or stepped to.
    private func holdReleased() {
        let cancelled = state.cancelArmed
        endHold()
        if cancelled { dismiss(); return }
        guard holdChoseSomething, state.status == nil else { return }
        switch state.mode {
        case .browsing:
            activate(state.selected)
        case .picking:
            if state.options.isEmpty { pendingCommit = true } else { commitHoldChoice() }
        case .adjusting:
            dismiss()
        case .player:
            break // letting go only ends the hold, so a glance at the player never presses anything
        }
    }

    /// Releasing in a fan runs the highlighted item. For windows that means switching
    /// straight to it, like ⌘Tab; the layout step stays available through clicks.
    private func commitHoldChoice() {
        guard case .picking(let segment) = state.mode, let option = state.currentOption else { return }
        if segment == .windows, state.pickedWindow == nil,
           let window = openWindows.first(where: { String($0.id) == option.id }) {
            Task { finish(with: await windowService.apply(.front, to: window)) }
        } else {
            runCurrentOption()
        }
    }

    private func back() {
        if state.mode == .browsing {
            dismiss()
        } else if state.mode == .player {
            stopPlayer()
            state.playerMessage = nil
            state.mode = .browsing
        } else if case .slots = state.tileStep {
            showTileLayouts()
        } else if state.pickedWindow != nil {
            showWindowList(selecting: state.pickedWindow?.id)
        } else {
            state.query = ""
            state.tileStep = nil
            state.mode = .browsing
        }
    }

    // MARK: - Actions

    private func activate(_ segment: Segment) {
        state.tileStep = nil
        switch segment {
        case .volume:
            guard let volume = service.outputVolume() else {
                finish(with: "Volume not adjustable on this output")
                return
            }
            state.level = volume
            state.mode = .adjusting(.volume)
        case .brightness:
            guard service.ensureAccessibility() else {
                finish(with: "Allow Orbit in Privacy & Security › Accessibility, then try again")
                return
            }
            state.level = nil // macOS has no public way to read it; its own HUD shows the level
            state.mode = .adjusting(.brightness)
        case .apps:
            state.options = service.appOptions
            state.optionIndex = 0
            state.mode = .picking(.apps)
        case .media:
            openPlayer()
        case .windows:
            openWindowList()
        case .tile:
            openTile()
        case .transit:
            finish(with: transit.toggle())
        case .focus:
            guard let focus else { return }
            focus.toggle()
            finish(with: focus.isOn ? "Focus on" : "Focus off")
        case .clips:
            openClips?()
        case .settings:
            state.query = ""
            state.options = settingsPanes.options(matching: "")
            state.optionIndex = 0
            state.mode = .picking(.settings)
        }
    }

    private func adjust(_ segment: Segment, up: Bool) {
        switch segment {
        case .volume:
            // Re-read first so volume-key changes made while the menu is open aren't overwritten.
            let current = service.outputVolume() ?? state.level ?? 0
            let target = min(max(current + (up ? 1 : -1) * SystemControlService.levelStep, 0), 1)
            let ok = service.setOutputVolume(target)
            NSLog("[Orbit] set volume %.3f ok=%d", target, ok ? 1 : 0)
            state.level = service.outputVolume() ?? current
        case .brightness:
            service.stepBrightness(up: up)
        default:
            break
        }
    }

    // MARK: - Windows

    /// Step 1: list open windows, then fill in their thumbnails as they arrive.
    private func openWindowList() {
        guard windowService.hasScreenRecordingAccess else {
            windowService.requestScreenRecordingAccess()
            finish(with: "Allow Orbit in Privacy & Security › Screen Recording, then reopen Orbit")
            return
        }
        openWindows = []
        pendingSteps = 0
        pendingCommit = false
        state.pickedWindow = nil
        state.fanUsesThumbnails = true
        state.options = []
        state.optionIndex = 0
        state.mode = .picking(.windows)

        Task {
            guard let (windows, sources) = try? await windowService.openWindows() else {
                finish(with: "Couldn't list windows")
                return
            }
            guard isShowingWindowList else { return }
            openWindows = windows
            if windows.isEmpty { finish(with: "No open windows"); return }
            showWindowList(selecting: nil)
            // Like ⌘Tab: while holding, start on the previous window (the first is the current one).
            if holdChoseSomething, windows.count > 1 { state.optionIndex = 1 }
            if pendingSteps != 0 { state.moveOption(by: pendingSteps); pendingSteps = 0 }
            if pendingCommit { pendingCommit = false; commitHoldChoice(); return }

            let thumbnails = await windowService.thumbnails(for: sources)
            for index in openWindows.indices { openWindows[index].thumbnail = thumbnails[openWindows[index].id] }
            if isShowingWindowList { state.options = openWindows.map(MenuOption.init(window:)) }
        }
    }

    private var isShowingWindowList: Bool {
        state.isPresented && state.mode == .picking(.windows) && state.pickedWindow == nil
    }

    private func showWindowList(selecting windowID: CGWindowID?) {
        state.pickedWindow = nil
        state.fanUsesThumbnails = true
        state.options = openWindows.map(MenuOption.init(window:))
        state.optionIndex = openWindows.firstIndex { $0.id == windowID } ?? 0
    }

    /// Step 2: offer layouts for the picked window.
    private func pickWindow(_ window: OpenWindow) {
        state.pickedWindow = window
        state.fanUsesThumbnails = false
        state.options = WindowLayout.allCases.map(MenuOption.init(layout:))
        state.optionIndex = 0
    }

    private func runCurrentOption() {
        guard case .picking(let segment) = state.mode, let option = state.currentOption else { return }
        if segment == .tile {
            guard !option.isDisabled else { return }
            if let action = option.tileAction {
                runTileAction(action)
            } else if let layout = option.tile {
                tilePicks = []
                state.optionIndex = 0
                showSlots(layout)
            } else if case .slots(let layout, _, _) = state.tileStep,
                      let window = tileWindows.first(where: { String($0.id) == option.id }) {
                pickSlot(window, layout: layout)
            }
        } else if segment == .windows {
            if let window = state.pickedWindow, let layout = option.layout {
                Task { finish(with: await windowService.apply(layout, to: window)) }
            } else if let window = openWindows.first(where: { String($0.id) == option.id }) {
                pickWindow(window)
            }
        } else if segment == .settings {
            finish(with: settingsPanes.open(option))
        } else if segment == .apps {
            Task {
                let message = await service.launchApp(option)
                finish(with: message)
            }
        }
    }

    // MARK: - Media player

    private func openPlayer() {
        state.playerControl = .playPause
        state.playerMessage = nil
        state.mode = .player
        refreshPlayer()
        playerTimer?.invalidate()
        playerTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPlayer() }
        }
    }

    private func stopPlayer() {
        playerTimer?.invalidate()
        playerTimer = nil
    }

    private func refreshPlayer() {
        guard !isRefreshingPlayer else { return }
        isRefreshingPlayer = true
        Task {
            let now = await media.nowPlaying()
            isRefreshingPlayer = false
            guard state.mode == .player else { return }
            if now != state.nowPlaying { state.nowPlaying = now }
            if !now.controls.contains(state.playerControl) { state.playerControl = .playPause }
        }
    }

    private var playerControls: [MediaControl] { (state.nowPlaying ?? .anyApp).controls }

    private func movePlayerControl(by step: Int) {
        let controls = playerControls
        guard let index = controls.firstIndex(of: state.playerControl) else { return }
        state.playerControl = controls[min(max(index + step, 0), controls.count - 1)]
    }

    /// The button under a screen point: by angle across the top arc, between the label and the rim.
    private func playerControl(at point: CGPoint) -> MediaControl? {
        let dx = point.x - center.x
        let dy = center.y - point.y // SwiftUI's y-down, like RadialMenuView
        let distance = hypot(dx, dy)
        guard distance > deadZone, distance <= RadialMenuView.outerRadius + 30 else { return nil }
        let controls = playerControls
        return PlayerLayout.index(atAngle: atan2(dy, dx) * 180 / .pi, count: controls.count).map { controls[$0] }
    }

    /// Presses the highlighted button; the player stays open and catches up straight away.
    private func runPlayerControl() {
        let control = state.playerControl
        let player = (state.nowPlaying ?? .anyApp).player
        Task {
            let message = await media.perform(control, on: player)
            state.playerMessage = message
            try? await Task.sleep(for: .milliseconds(150))
            refreshPlayer()
        }
    }

    // MARK: - Window Tile

    /// Lists this screen's windows (thumbnails follow), then shows the tile layouts.
    private func openTile() {
        guard windowService.hasScreenRecordingAccess else {
            windowService.requestScreenRecordingAccess()
            finish(with: "Allow Orbit in Privacy & Security › Screen Recording, then reopen Orbit")
            return
        }
        pendingSteps = 0
        pendingCommit = false
        state.pickedWindow = nil
        state.tileStep = nil
        state.fanUsesThumbnails = false
        state.options = []
        state.optionIndex = 0
        state.mode = .picking(.tile)

        Task {
            guard let (windows, sources) = try? await windowService.openWindows() else {
                finish(with: "Couldn't list windows")
                return
            }
            guard state.isPresented, state.mode == .picking(.tile) else { return }
            openWindows = windows
            if windows.isEmpty { finish(with: "No open windows"); return }
            showTileLayouts()
            if pendingSteps != 0 { state.moveOption(by: pendingSteps); pendingSteps = 0 }
            if pendingCommit { pendingCommit = false; commitHoldChoice(); return }

            let thumbnails = await windowService.thumbnails(for: sources)
            for index in openWindows.indices { openWindows[index].thumbnail = thumbnails[openWindows[index].id] }
            for index in tileWindows.indices { tileWindows[index].thumbnail = thumbnails[tileWindows[index].id] }
            if state.mode == .picking(.tile), case .slots(let layout, _, _) = state.tileStep { showSlots(layout) }
        }
    }

    private func runTileAction(_ action: TileAction) {
        switch action {
        case .untile:
            let frames = untileFrames
            untileFrames = [:]
            finish(with: windowService.restore(frames, current: openWindows))
        case .tileNow:
            guard case .slots(let layout, let windows, _) = state.tileStep else { return }
            tile(windows, as: layout)
        case .cleanSpace:
            toggleCleanSpace()
        }
    }

    /// Tile step 1: the layouts, with the ones this screen is too narrow for faded.
    private func showTileLayouts() {
        let onScreen = openWindows.filter { WindowService.screen(containing: $0.frame)?.frame == pointerScreen?.frame }
        tileWindows = onScreen.isEmpty ? openWindows : onScreen
        let fit = windowService.maxColumns(on: pointerScreen)
        state.tileFitColumns = fit
        state.tileStep = .layouts
        state.pickedWindow = nil
        state.fanUsesThumbnails = false

        var options: [MenuOption] = []
        let restorable = untileFrames.count
        if restorable > 0 {
            options.append(MenuOption(id: "tile.untile", title: "Untile", symbol: "arrow.uturn.backward",
                                      subtitle: "\(restorable) window\(restorable == 1 ? "" : "s")", tileAction: .untile))
        }
        for layout in [TileLayout.columns(2), .columns(3), .columns(4), .grid2x2] {
            let fits = switch layout {
            case .columns(let count): count <= fit
            case .grid2x2: fit >= 2
            }
            options.append(MenuOption(id: "tile.\(layout.title)", title: layout.title, symbol: "rectangle.split.3x1",
                                      subtitle: fits ? nil : "Too narrow", tile: layout, isDisabled: !fits))
        }
        let cleaning = !cleanSpaceHidden.isEmpty
        options.append(MenuOption(id: "tile.clean", title: cleaning ? "Clean Space: On" : "Clean Space",
                                  symbol: "sparkles", subtitle: cleaning ? "Show the rest" : "Hide the rest",
                                  tileAction: .cleanSpace))
        state.options = options
        state.optionIndex = 0
    }

    /// Hand-picked windows first, then the frontmost others, one per slot.
    private func slotOrder(_ layout: TileLayout, picks: [OpenWindow]) -> [OpenWindow] {
        let rest = tileWindows.filter { window in !picks.contains { $0.id == window.id } }
        return Array((picks + rest).prefix(layout.slotCount))
    }

    /// Tile step 2: "Tile now", then this screen's windows to pick slot by slot.
    private func showSlots(_ layout: TileLayout) {
        let windows = slotOrder(layout, picks: tilePicks)
        state.tileStep = .slots(layout, windows: windows, picked: tilePicks.count)
        state.fanUsesThumbnails = true
        let index = state.optionIndex
        state.options = [MenuOption(id: "tile.now", title: "Tile now", symbol: "return",
                                    subtitle: "\(windows.count) window\(windows.count == 1 ? "" : "s")",
                                    tile: layout, tileAction: .tileNow)]
            + tileWindows.map { window in
                var option = MenuOption(window: window)
                if let slot = tilePicks.firstIndex(where: { $0.id == window.id }) {
                    option.subtitle = "Slot \(slot + 1) · \(window.appName)"
                }
                return option
            }
        state.optionIndex = min(index, state.options.count - 1)
    }

    /// Puts a window in the next slot (or takes it back out); tiles once every slot is filled.
    private func pickSlot(_ window: OpenWindow, layout: TileLayout) {
        if let existing = tilePicks.firstIndex(where: { $0.id == window.id }) {
            tilePicks.remove(at: existing)
        } else {
            tilePicks.append(window)
        }
        if tilePicks.count >= min(layout.slotCount, tileWindows.count) {
            tile(slotOrder(layout, picks: tilePicks), as: layout)
        } else {
            showSlots(layout)
        }
    }

    private func tile(_ windows: [OpenWindow], as layout: TileLayout) {
        guard let screen = pointerScreen, !windows.isEmpty else {
            finish(with: "No windows to tile")
            return
        }
        lastTiledIDs = windows.map(\.id)
        // Keep the frame from before the first tiling, so Untile undoes repeated tiling too.
        for window in windows where untileFrames[window.id] == nil { untileFrames[window.id] = window.frame }
        Task { finish(with: await windowService.tile(windows, as: layout, on: screen)) }
    }

    /// Hides every app without a tiled window (or, before any tiling, every app but the front one);
    /// the second time shows exactly those apps again.
    private func toggleCleanSpace() {
        if cleanSpaceHidden.isEmpty {
            let tiled = lastTiledIDs.compactMap { id in openWindows.first { $0.id == id }?.pid }
            let keep = Set(tiled.isEmpty ? openWindows.prefix(1).map(\.pid) : tiled)
            cleanSpaceHidden = windowService.hideApps(except: keep)
            let count = cleanSpaceHidden.count
            finish(with: count == 0 ? "Nothing to hide" : "Hid \(count) app\(count == 1 ? "" : "s")")
        } else {
            let count = cleanSpaceHidden.count
            windowService.unhideApps(cleanSpaceHidden)
            cleanSpaceHidden = []
            finish(with: "Showed \(count) app\(count == 1 ? "" : "s") again")
        }
    }

    /// Shows a confirmation in the centre, then closes the menu.
    private func finish(with message: String) {
        state.status = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.dismiss() }
    }
}
