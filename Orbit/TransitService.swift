import AppKit
import ApplicationServices

/// One window in the Transit line.
struct TransitStop: @unchecked Sendable { // AXUIElement is a thread-safe CF type
    let element: AXUIElement
    let pid: pid_t
    let appName: String
    let appURL: URL?
    var title: String
    /// Where the window was before Transit took it (top-left global coordinates), for turning off.
    let originalFrame: CGRect
    /// The window server's id, for taking its picture. Learned when found, corrected when it's in front.
    var windowID: CGWindowID?
}

/// Transit: every window fills the screen and sits in one line; ⌥S or a two-finger swipe slides
/// to the next one. Windows are moved through Accessibility. The slide uses pictures of the
/// windows (Screen Recording); without that permission, switching is instant.
@MainActor
final class TransitService: ObservableObject {
    /// One line of full-screen apps. Only the current line is on screen; the others are parked.
    struct Line {
        var stops: [TransitStop] = []
        var index = 0
    }

    @Published private(set) var isOn = false
    /// Up to `maxLines` lines; swiping and ⌥S move within `currentLine`.
    @Published private(set) var lines: [Line] = []
    @Published private(set) var currentLine = 0
    /// Open windows that aren't in any line, for + Add app (filled by `loadAddable`).
    @Published private(set) var addable: [TransitStop] = []
    static let maxLines = 4

    /// The current line's stops and position.
    private(set) var stops: [TransitStop] {
        get { lines.indices.contains(currentLine) ? lines[currentLine].stops : [] }
        set { if lines.indices.contains(currentLine) { lines[currentLine].stops = newValue } }
    }
    private(set) var index: Int {
        get { lines.indices.contains(currentLine) ? lines[currentLine].index : 0 }
        set { if lines.indices.contains(currentLine) { lines[currentLine].index = newValue } }
    }
    /// Windows taken out of a line with ×: the new-window scan leaves them alone.
    private var excluded: [AXUIElement] = []

    private let windows = WindowService()
    private let shortcuts: ShortcutManager
    private let swipe = TrackpadSwipeTap()
    private let strip = TransitStripController()
    private let snapshots = TransitSnapshots()
    private let slide = TransitSlideOverlay()
    private var screen: NSScreen?

    /// A slide is running; key presses that arrive meanwhile wait in `pendingSteps`.
    private var isAnimating = false
    /// Notices windows opened while Transit is on: a cheap check of the window list every second,
    /// and a full scan only when a window that wasn't there before shows up.
    private var watcher: Timer?
    private var knownWindowIDs = Set<CGWindowID>()
    /// Windows that can't be made full screen (System Settings, some dialogs), by window, with
    /// the size they keep. They're shown centred, alone, with the wallpaper around them.
    private var keptSizes: [UInt: CGSize] = [:]
    /// Bumped for every slide, so a slide cut short by a new swipe doesn't tidy up after the new one.
    private var slideGeneration = 0
    private var pendingSteps = 0

    /// A two-finger swipe in progress.
    private struct Drag {
        let from: Int
        var travel: CGFloat = 0
        /// The pictures are up and following the fingers.
        var ready = false
        /// No pictures (no permission, or no window id): the swipe just switches at the end.
        var fallback = false
        var pendingEnd: (travel: CGFloat, velocity: CGFloat)?
    }
    private var drag: Drag?

    /// Finger travel that slides one whole app across: the trackpad is much smaller than the
    /// screen, so the windows move this many times further than the fingers.
    private let fingerTravelPerApp: CGFloat = 380
    private var gain: CGFloat { slide.pageWidth / fingerTravelPerApp }

    init(shortcuts: ShortcutManager) {
        self.shortcuts = shortcuts
        shortcuts.onTransitNext = { [weak self] in self?.step(1) }
        shortcuts.onTransitPrevious = { [weak self] in self?.step(-1) }
        swipe.onBegin = { [weak self] in self?.swipeBegan() }
        swipe.onMove = { [weak self] travel in self?.swipeMoved(travel) }
        swipe.onEnd = { [weak self] travel, velocity in self?.swipeEnded(travel: travel, velocity: velocity) }
    }

    /// Turns Transit on or off. Returns a short status message.
    @discardableResult
    func toggle() -> String { isOn ? turnOff() : turnOn() }

    func turnOn() -> String {
        guard !isOn else { return "Transit is on" }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            return "Allow Orbit in Privacy & Security › Accessibility, then try again"
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return "No screen found" }
        self.screen = screen

        // No setup: every open window joins, most recently used (frontmost) first.
        let found = Self.standardWindows(timeout: 1)
        guard !found.isEmpty else { return "No windows to line up" }
        lines = [Line(stops: found, index: 0)]
        currentLine = 0
        excluded = []
        keptSizes = [:]
        isOn = true
        loadAddable()

        let target = Self.fullFrame(of: screen)
        for stop in stops.reversed() { place(stop, in: target) }
        bringForward(stops[0])
        stepAside(for: 0, on: screen)

        shortcuts.setTransitKeys(true)
        startWatching()
        let tapOK = swipe.start()
        let canSlide = snapshots.isAllowed
        transitLog.notice("on: \(self.stops.count, privacy: .public) windows, swipe tap=\(tapOK, privacy: .public), slide pictures=\(canSlide, privacy: .public), ids known=\(self.stops.filter { $0.windowID != nil }.count, privacy: .public)")
        strip.show(stops: stops, index: index, on: screen)
        // Take every window's picture once it has settled at its new size, so the first slide is instant.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isOn else { return }
            let ids = self.stops.compactMap(\.windowID)
            Task { await self.snapshots.capture(ids) }
        }
        return "Transit on: \(stops.count) window\(stops.count == 1 ? "" : "s")"
    }

    func turnOff() -> String {
        guard isOn else { return "Transit is off" }
        shortcuts.setTransitKeys(false)
        watcher?.invalidate()
        watcher = nil
        swipe.stop()
        strip.hide()
        slide.end()
        snapshots.clear()
        isAnimating = false
        pendingSteps = 0
        drag = nil
        let front = stops.indices.contains(index) ? stops[index] : nil
        let all = lines.flatMap(\.stops)
        var restored = 0
        for stop in all where Self.isAlive(stop.element) {
            if windows.setFrame(stop.originalFrame, of: stop.element, pid: stop.pid) != nil { restored += 1 }
        }
        if let front, Self.isAlive(front.element) { bringForward(front) }
        transitLog.notice("off: restored \(restored, privacy: .public) of \(all.count, privacy: .public)")
        lines = []
        currentLine = 0
        addable = []
        excluded = []
        keptSizes = [:]
        isOn = false
        return "Transit off: windows back where they were"
    }

    // MARK: - Menu bar panel

    /// Jumps straight to stop `i` of the current line.
    func jump(to i: Int) {
        guard isOn, stops.indices.contains(i), i != index, !isAnimating, drag == nil else { return }
        switchInstantly(to: i)
    }

    /// Takes stop `i` out of the line: its window goes back to where it was and stays open,
    /// and is listed under + Add app.
    func remove(at i: Int) {
        guard isOn, stops.indices.contains(i), !isAnimating, drag == nil else { return }
        let stop = stops.remove(at: i)
        excluded.append(stop.element)
        addable.append(stop)
        if Self.isAlive(stop.element) { _ = windows.setFrame(stop.originalFrame, of: stop.element, pid: stop.pid) }
        if stops.isEmpty { index = 0; strip.hide(); return }
        let wasCurrent = i == index
        if i < index { index -= 1 }
        index = min(index, stops.count - 1)
        if wasCurrent, let screen { arrive(at: index, on: screen) }
    }

    /// Moves stop `from` to position `to` in the current line (dragging tiles in the menu).
    /// The window you're on stays on screen; only the swipe order changes.
    func move(from: Int, to: Int) {
        guard isOn, stops.indices.contains(from), stops.indices.contains(to), from != to,
              !isAnimating, drag == nil else { return }
        let current = stops[index].element
        let stop = stops.remove(at: from)
        stops.insert(stop, at: to)
        index = stops.firstIndex { CFEqual($0.element, current) } ?? index
        transitLog.info("moved \(stop.appName, privacy: .public) \(from + 1) → \(to + 1)")
    }

    /// Finds open windows that aren't in any line (in the background), for + Add app.
    func loadAddable() {
        Task.detached(priority: .userInitiated) {
            let found = Self.standardWindows()
            await MainActor.run { [weak self] in
                guard let self else { return }
                let inLines = self.lines.flatMap(\.stops)
                self.addable = found.filter { candidate in !inLines.contains { CFEqual($0.element, candidate.element) } }
            }
        }
    }

    /// Adds a window to the current line, right after the app you're on, and goes to it.
    func add(_ stop: TransitStop) {
        guard isOn, let screen, !isAnimating, drag == nil else { return }
        excluded.removeAll { CFEqual($0, stop.element) }
        addable.removeAll { CFEqual($0.element, stop.element) }
        guard Self.isAlive(stop.element), !lines.contains(where: { $0.stops.contains { CFEqual($0.element, stop.element) } }) else { return }
        place(stop, in: Self.fullFrame(of: screen))
        let at = stops.isEmpty ? 0 : index + 1
        stops.insert(stop, at: at)
        arrive(at: at, on: screen)
        afterSwitch()
    }

    /// Starts a new, empty line and goes to it (up to `maxLines`).
    func newLine() {
        guard isOn, lines.count < Self.maxLines else { return }
        lines.append(Line())
        switchLine(to: lines.count - 1)
        loadAddable()
    }

    /// Goes to another line: this line's windows are parked out of sight, that line's come back.
    func switchLine(to l: Int) {
        guard isOn, lines.indices.contains(l), l != currentLine, let screen, !isAnimating, drag == nil else { return }
        slide.end()
        for stop in stops where Self.isAlive(stop.element) { park(stop, on: screen) }
        currentLine = l
        stops.removeAll { !Self.isAlive($0.element) }
        let target = Self.fullFrame(of: screen)
        for stop in stops.reversed() { place(stop, in: target) }
        if stops.isEmpty {
            strip.hide()
        } else {
            index = min(index, stops.count - 1)
            arrive(at: index, on: screen)
            afterSwitch()
        }
        transitLog.notice("line \(l + 1, privacy: .public): \(self.stops.count, privacy: .public) apps")
    }

    /// Closes a line other than the first: its windows go back to where they were.
    func deleteLine(_ l: Int) {
        guard isOn, l > 0, lines.indices.contains(l), !isAnimating, drag == nil else { return }
        if l == currentLine { switchLine(to: l - 1) }
        for stop in lines[l].stops where Self.isAlive(stop.element) {
            _ = windows.setFrame(stop.originalFrame, of: stop.element, pid: stop.pid)
        }
        lines.remove(at: l)
        if currentLine > l { currentLine -= 1 }
    }

    /// Moves a window almost entirely off the bottom-right corner of the screen, keeping its size,
    /// so it's out of sight without hiding its whole app (another window of that app may be in
    /// the line on screen). macOS keeps a sliver of it on screen.
    private func park(_ stop: TransitStop, on screen: NSScreen) {
        let full = WindowService.flipped(screen.frame)
        var point = CGPoint(x: full.maxX - 1, y: full.maxY - 1)
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(stop.element, kAXPositionAttribute as CFString, value)
        }
    }

    // MARK: - ⌥S / ⌥⇧S

    /// Slides `direction` stops along the line, going round at the ends.
    func step(_ direction: Int) {
        guard isOn else { return }
        if isAnimating || drag != nil { pendingSteps += direction; return }
        let metrics = TransitMetrics.shared
        metrics.begin(direction > 0 ? "key next" : "key previous")
        let refreshStart = TransitMetrics.now
        refresh()
        metrics.refreshed(TransitMetrics.ms(since: refreshStart))
        guard !stops.isEmpty, let screen else { _ = turnOff(); return }
        let from = index, to = wrap(index + direction)
        guard to != from else { strip.show(stops: stops, index: index, on: screen); metrics.finish("one window"); return }

        guard snapshots.isAllowed, let fromID = stops[from].windowID, let toID = stops[to].windowID else {
            switchInstantly(to: to)
            metrics.finish("instant (no picture)")
            return
        }
        isAnimating = true
        let side = direction > 0 ? 1 : -1
        let cached = snapshots.cached([fromID, toID])
        let start: @MainActor ([CGWindowID: CGImage]) -> Void = { [weak self] images in
            guard let self else { return }
            guard self.isOn, let current = images[fromID], let next = images[toID] else {
                self.isAnimating = false
                self.switchInstantly(to: to)
                metrics.finish("instant (capture failed)")
                return
            }
            self.slide.begin(on: screen, pages: [self.page(0, current, self.stops[from]), self.page(side, next, self.stops[to])])
            metrics.ready(cached: cached.count == 2)
            self.arrive(at: to, on: screen)
            metrics.settling()
            metrics.will("slid")
            self.slide.animate(to: -CGFloat(side) * self.slide.pageWidth) { [weak self, generation = slideGeneration] in self?.finishSlide(generation) }
        }
        if cached.count == 2 {
            start(cached)
        } else {
            Task { start(await snapshots.images(for: [fromID, toID], fresh: [])) }
        }
    }

    // MARK: - Two-finger swipe

    private func swipeBegan() {
        guard isOn, drag == nil, let screen else { return }
        if isAnimating {
            // A new swipe during the settle: land the old slide now and start from there.
            slideGeneration += 1
            slide.end()
            isAnimating = false
            pendingSteps = 0
            TransitMetrics.shared.finish("cut short by a new swipe")
        }
        let metrics = TransitMetrics.shared
        metrics.begin("swipe", at: metrics.lastTap)
        let refreshStart = TransitMetrics.now
        refresh()
        metrics.refreshed(TransitMetrics.ms(since: refreshStart))
        guard stops.count > 1 else { metrics.finish("one window"); return }
        let from = index
        drag = Drag(from: from)
        guard snapshots.isAllowed, let currentID = stops[from].windowID else {
            drag?.fallback = true
            return
        }
        let before = wrap(from - 1), after = wrap(from + 1)
        let ids = [currentID] + [stops[before].windowID, stops[after].windowID].compactMap { $0 }
        let cached = snapshots.cached(ids)
        let cachedStart = cached[currentID] != nil
        let show: @MainActor ([CGWindowID: CGImage]) -> Void = { [weak self] images in
            guard let self, self.isOn, var current = self.drag, current.from == from, let picture = images[currentID] else {
                self?.drag?.fallback = true
                return
            }
            var pages = [self.page(0, picture, self.stops[from])]
            if let id = self.stops[before].windowID, let image = images[id] { pages.append(self.page(-1, image, self.stops[before])) }
            if let id = self.stops[after].windowID, let image = images[id] { pages.append(self.page(1, image, self.stops[after])) }
            self.slide.begin(on: screen, pages: pages)
            TransitMetrics.shared.ready(cached: cachedStart)
            current.ready = true
            self.drag = current
            self.follow(current)
            if let end = current.pendingEnd { self.swipeEnded(travel: end.travel, velocity: end.velocity) }
        }
        if cached[currentID] != nil {
            // Start at once from the last pictures; swap in a fresh one of the current window when it lands.
            show(cached)
            Task {
                await snapshots.capture([currentID])
                if let fresh = snapshots.cached([currentID])[currentID], slide.isShowing { slide.replace(slot: 0, with: fresh) }
            }
        } else {
            Task { show(await snapshots.images(for: ids, fresh: [currentID])) }
        }
    }

    private func swipeMoved(_ travel: CGFloat) {
        guard var current = drag else { return }
        current.travel = travel
        drag = current
        TransitMetrics.shared.event(tapTime: TransitMetrics.shared.lastTap)
        if current.ready { follow(current) }
    }

    private func swipeEnded(travel: CGFloat, velocity: CGFloat) {
        guard var current = drag, let screen else { return }
        current.travel = travel
        if !current.ready && !current.fallback {
            current.pendingEnd = (travel, velocity)
            drag = current
            return
        }
        let flick = abs(velocity) > 450 && (velocity < 0) == (travel < 0) && abs(travel) > 12
        let commit = abs(travel) > fingerTravelPerApp * 0.3 || flick
        let direction = travel < 0 ? 1 : -1
        transitLog.notice("swipe end: travel \(Int(travel), privacy: .public) velocity \(Int(velocity), privacy: .public) → \(commit ? (direction > 0 ? "next" : "previous") : "stay", privacy: .public)")
        drag = nil

        let metrics = TransitMetrics.shared
        guard current.ready else {
            metrics.finish(commit ? "no pictures, switching instantly" : "no pictures, stay")
            if commit { step(direction) }
            return
        }
        metrics.settling()
        metrics.will(commit ? (direction > 0 ? "next" : "previous") : "sprang back")
        isAnimating = true
        let speed = velocity * gain
        if commit {
            arrive(at: wrap(current.from + direction), on: screen)
            slide.animate(to: -CGFloat(direction) * slide.pageWidth, velocity: speed) { [weak self, generation = slideGeneration] in self?.finishSlide(generation) }
        } else {
            strip.show(stops: stops, index: index, on: screen)
            slide.animate(to: 0, velocity: speed) { [weak self, generation = slideGeneration] in self?.finishSlide(generation) }
        }
    }

    /// Moves the pictures and the icon strip with the fingers. Past the last window (one window
    /// only) the strip resists instead of following.
    private func follow(_ current: Drag) {
        guard let screen else { return }
        let started = TransitMetrics.now
        let page = slide.pageWidth
        let offset = max(-page, min(page, current.travel * gain))
        slide.setOffset(offset)
        strip.track(stops: stops, position: Double(current.from) - Double(offset / slide.pageWidth), on: screen)
        TransitMetrics.shared.followed(TransitMetrics.ms(since: started))
    }

    // MARK: - Switching

    /// The real switch, done under the slide's pictures: bring the window forward and move the strip.
    private func arrive(at to: Int, on screen: NSScreen) {
        index = to
        let started = TransitMetrics.now
        let stop = stops[to]
        let target = frame(for: stop, on: screen)
        if let frame = windows.frame(of: stop.element), !frame.isClose(to: target) { place(stop, in: Self.fullFrame(of: screen)) }
        bringForward(stop)
        stepAside(for: to, on: screen)
        TransitMetrics.shared.arrived(TransitMetrics.ms(since: started))
        strip.show(stops: stops, index: to, on: screen)
        transitLog.notice("→ \(to + 1, privacy: .public)/\(self.stops.count, privacy: .public) \(stop.appName, privacy: .public)")
    }

    private func switchInstantly(to: Int) {
        guard let screen else { return }
        arrive(at: to, on: screen)
        afterSwitch()
    }

    private func finishSlide(_ generation: Int) {
        guard generation == slideGeneration else { return }
        TransitMetrics.shared.finish(TransitMetrics.shared.outcome)
        slide.end()
        isAnimating = false
        afterSwitch()
    }

    /// After every switch: learn the front window's id, picture the neighbours for the next slide,
    /// and run a key press that arrived during the slide.
    private func afterSwitch() {
        let arrived = index
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isOn, self.stops.indices.contains(arrived), arrived == self.index else { return }
            let pid = self.stops[arrived].pid
            if let front = Self.frontToBack().first(where: { $0.pid == pid }) {
                // Another stop may have been given this id by mistake (same app, same frame).
                for i in self.stops.indices where i != arrived && self.stops[i].windowID == front.id { self.stops[i].windowID = nil }
                self.stops[arrived].windowID = front.id
            }
            let neighbours = [arrived, self.wrap(arrived - 1), self.wrap(arrived + 1)].compactMap { self.stops[$0].windowID }
            Task { await self.snapshots.capture(neighbours) }
            self.scanInBackground()
        }
        if pendingSteps != 0 {
            let direction = pendingSteps > 0 ? 1 : -1
            pendingSteps -= direction
            step(direction)
        }
    }

    private func page(_ slot: Int, _ image: CGImage, _ stop: TransitStop) -> TransitSlideOverlay.Page {
        // Where the window belongs in the line, not where it is now (it may be stepped aside).
        let home = screen.map { self.frame(for: stop, on: $0) } ?? CGRect.zero
        return .init(slot: slot, image: image, frame: WindowService.flipped(home))
    }

    /// A window that can't fill the screen shows alone: the rest of the line steps aside so it
    /// isn't sitting on top of the app before it. They come back when you swipe to them.
    private func stepAside(for i: Int, on screen: NSScreen) {
        guard stops.indices.contains(i), keptSizes[Self.key(stops[i])] != nil else { return }
        for (j, other) in stops.enumerated() where j != i { park(other, on: screen) }
    }

    private static func key(_ stop: TransitStop) -> UInt { UInt(CFHash(stop.element)) }

    /// Where a stop sits when it's on screen: full screen, or centred at the size it keeps.
    private func frame(for stop: TransitStop, on screen: NSScreen) -> CGRect {
        let full = Self.fullFrame(of: screen)
        guard let size = keptSizes[Self.key(stop)] else { return full }
        return Self.centred(size, in: full)
    }

    private static func centred(_ size: CGSize, in full: CGRect) -> CGRect {
        CGRect(x: (full.midX - size.width / 2).rounded(), y: (full.midY - size.height / 2).rounded(),
               width: min(size.width, full.width), height: min(size.height, full.height))
    }

    private func wrap(_ i: Int) -> Int {
        stops.isEmpty ? 0 : ((i % stops.count) + stops.count) % stops.count
    }

    /// Before each switch, quick: drop closed windows and follow a window the user brought
    /// forward themselves (click, ⌘Tab). New windows are found by `scanInBackground`.
    private func refresh() {
        let current = stops.indices.contains(index) ? stops[index].element : nil
        stops.removeAll { !Self.isAlive($0.element) }

        let focused = Self.focusedWindow()
        if let focused, !stops.contains(where: { CFEqual($0.element, focused) }),
           let l = lines.firstIndex(where: { $0.stops.contains { CFEqual($0.element, focused) } }) {
            // The user reached a parked window (⌘Tab, Dock): go to its line.
            if let i = lines[l].stops.firstIndex(where: { CFEqual($0.element, focused) }) { lines[l].index = i }
            switchLine(to: l)
        }
        if let focused, let i = stops.firstIndex(where: { CFEqual($0.element, focused) }) {
            index = i
        } else if let current, let i = stops.firstIndex(where: { CFEqual($0.element, current) }) {
            index = i
        } else {
            index = min(index, max(stops.count - 1, 0))
        }
    }

    private var isScanning = false

    private func startWatching() {
        knownWindowIDs = Set(Self.frontToBack().map(\.id))
        watcher?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForNewWindows() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
    }

    private func checkForNewWindows() {
        guard isOn else { return }
        let ids = Set(Self.frontToBack().map(\.id))
        let appeared = !ids.subtracting(knownWindowIDs).isEmpty
        knownWindowIDs = ids
        if appeared { scanInBackground() }
    }

    /// Re-reads every app's window list off the main thread (it can take seconds when an app is
    /// slow to answer), then adds new windows right after the current one and updates titles.
    private func scanInBackground() {
        guard isOn, !isScanning else { return }
        isScanning = true
        Task.detached(priority: .utility) {
            let started = TransitMetrics.now
            let found = Self.standardWindows()
            let ms = TransitMetrics.ms(since: started)
            await MainActor.run { [weak self] in self?.merge(found, scanMs: ms) }
        }
    }

    private func merge(_ found: [TransitStop], scanMs: Double) {
        isScanning = false
        guard isOn else { return }
        transitLog.debug("window scan \(Int(scanMs), privacy: .public) ms")
        for l in lines.indices {
            let gone = lines[l].stops.filter { !Self.isAlive($0.element) }
            if !gone.isEmpty {
                transitLog.notice("line \(l + 1, privacy: .public): \(gone.count, privacy: .public) window(s) closed: \(gone.map(\.appName).joined(separator: ", "), privacy: .public)")
            }
            lines[l].stops.removeAll { !Self.isAlive($0.element) }
            for i in lines[l].stops.indices {
                if let match = found.first(where: { CFEqual($0.element, lines[l].stops[i].element) }) {
                    lines[l].stops[i].title = match.title
                }
            }
            lines[l].index = min(lines[l].index, max(lines[l].stops.count - 1, 0))
        }
        excluded.removeAll { !Self.isAlive($0) }
        let inLines = lines.flatMap(\.stops)
        addable = found.filter { candidate in !inLines.contains { CFEqual($0.element, candidate.element) } }
        let fresh = found.filter { candidate in
            !inLines.contains { CFEqual($0.element, candidate.element) } && !excluded.contains { CFEqual($0, candidate.element) }
        }
        guard !fresh.isEmpty, let screen else { return }
        guard !isAnimating, drag == nil else {
            // Mid-slide: try again once it has settled, so the window still joins this line.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.scanInBackground() }
            return
        }
        let target = Self.fullFrame(of: screen)
        for stop in fresh { place(stop, in: target) }
        let wasEmpty = stops.isEmpty
        stops.insert(contentsOf: fresh, at: wasEmpty ? 0 : index + 1)
        transitLog.notice("line \(self.currentLine + 1, privacy: .public): added \(fresh.count, privacy: .public) new window(s): \(fresh.map(\.appName).joined(separator: ", "), privacy: .public)")
        // The window you just opened is the one you're looking at: make it the current stop.
        let focused = Self.focusedWindow()
        if let focused, let i = stops.firstIndex(where: { CFEqual($0.element, focused) }) {
            index = i
        } else if wasEmpty {
            index = 0
        }
        strip.show(stops: stops, index: index, on: screen)
        stepAside(for: index, on: screen)
        afterSwitch()
    }

    /// Makes a window full screen; one that keeps its own size is centred instead.
    private func place(_ stop: TransitStop, in target: CGRect) {
        if let size = keptSizes[Self.key(stop)] {
            _ = windows.setFrame(Self.centred(size, in: target), of: stop.element, pid: stop.pid)
            return
        }
        let actual = windows.setFrame(target, of: stop.element, pid: stop.pid)
        if let actual, !actual.isClose(to: target) {
            keptSizes[Self.key(stop)] = actual.size
            _ = windows.setFrame(Self.centred(actual.size, in: target), of: stop.element, pid: stop.pid)
            transitLog.notice("\(stop.appName, privacy: .public) keeps its size \(Int(actual.width), privacy: .public)×\(Int(actual.height), privacy: .public): centred")
        }
    }

    private func bringForward(_ stop: TransitStop) {
        AXUIElementSetAttributeValue(stop.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(stop.element, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: stop.pid)?.activate()
    }

    // MARK: - Finding windows

    /// The screen's visible area (below the menu bar, above the Dock) in top-left global coordinates.
    private static func fullFrame(of screen: NSScreen) -> CGRect {
        WindowService.flipped(screen.visibleFrame).integral
    }

    /// Standard, resizable, unminimised windows of regular apps, frontmost first.
    /// Dialogs, sheets, panels and fixed-size windows are left to float.
    /// `timeout`: how long to wait for each app to answer before skipping it for this scan.
    nonisolated static func standardWindows(timeout: Float = 2) -> [TransitStop] {
        let own = ProcessInfo.processInfo.processIdentifier
        let order = frontToBack()
        let onScreenPIDs = Set(order.map(\.pid))
        var taken = Set<CGWindowID>()
        var result: [(stop: TransitStop, rank: Int)] = []

        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isHidden && app.processIdentifier != own {
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            // An app that's busy or hung must not hold everything up: give up on it after 0.25 s.
            // Only ask apps that have a window on screen: an app with none can't add one, and
            // some of those (helpers, hung apps) are the slowest to answer.
            guard onScreenPIDs.contains(pid) else { continue }
            AXUIElementSetMessagingTimeout(axApp, timeout)
            let appStarted = ProcessInfo.processInfo.systemUptime
            defer {
                let ms = (ProcessInfo.processInfo.systemUptime - appStarted) * 1000
                if ms > 100 { transitLog.notice("slow app: \(app.localizedName ?? "?", privacy: .public) \(Int(ms), privacy: .public) ms") }
            }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let elements = value as? [AXUIElement] else { continue }
            for element in elements {
                // Moving and raising this window later: wait up to 1 s for a busy app.
                AXUIElementSetMessagingTimeout(element, 1)
                guard string(element, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                      bool(element, kAXMinimizedAttribute) != true,
                      isSettable(element, kAXSizeAttribute),
                      let frame = axFrame(of: element),
                      frame.width >= 120, frame.height >= 80 else { continue }
                let name = app.localizedName ?? "App"
                // Match to the window server's front-to-back list by owner and frame.
                let rank = order.firstIndex { $0.pid == pid && $0.frame.isClose(to: frame) && !taken.contains($0.id) }
                let id = rank.map { order[$0].id }
                if let id { taken.insert(id) }
                let stop = TransitStop(element: element, pid: pid, appName: name, appURL: app.bundleURL,
                                       title: title(of: element) ?? name, originalFrame: frame, windowID: id)
                result.append((stop, rank ?? Int.max))
            }
        }
        return result.sorted { $0.rank < $1.rank }.map(\.stop)
    }

    /// A window's frame (top-left global coordinates), read straight from Accessibility.
    nonisolated private static func axFrame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }

    /// On-screen windows, front to back, from the window server (owner, bounds and id need no permission).
    nonisolated private static func frontToBack() -> [(pid: pid_t, frame: CGRect, id: CGWindowID)] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return info.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (pid, frame, number)
        }
    }

    nonisolated private static func focusedWindow() -> AXUIElement? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString,
                                            &value) == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    /// Whether a window still exists. Only a definite "this window is gone" (or its app has quit)
    /// counts: an app that's slow to answer (Spotify, Xcode…) is still there, just busy.
    nonisolated private static func isAlive(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success, NSRunningApplication(processIdentifier: pid) == nil { return false }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) != .invalidUIElement
    }

    nonisolated static func title(of element: AXUIElement) -> String? {
        string(element, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 }
    }

    nonisolated private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }

    nonisolated private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? Bool
    }

    nonisolated private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }
}

#if DEBUG
extension TransitService {
    /// Fills the service with sample lines (no real windows), for rendering the panel.
    func loadPreview() {
        var pid: pid_t = 100
        func stop(_ name: String, _ path: String, _ title: String) -> TransitStop {
            pid += 1
            return TransitStop(element: AXUIElementCreateApplication(pid), pid: pid, appName: name,
                        appURL: URL(fileURLWithPath: path), title: title, originalFrame: .zero, windowID: nil)
        }
        lines = [Line(stops: [stop("Safari", "/Applications/Safari.app", "Docs — Orbit"),
                              stop("Terminal", "/System/Applications/Utilities/Terminal.app", "zsh"),
                              stop("Safari", "/Applications/Safari.app", "GitHub — Orbit"),
                              stop("Notes", "/System/Applications/Notes.app", "Notes")], index: 2),
                 Line(stops: [stop("Mail", "/System/Applications/Mail.app", "Inbox")], index: 0)]
        currentLine = 0
        addable = [stop("Music", "/System/Applications/Music.app", "Music"),
                   stop("Calendar", "/System/Applications/Calendar.app", "Calendar")]
        isOn = true
    }
}
#endif
