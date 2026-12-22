import AppKit
import Combine

/// Focus: pick windows to bring them forward (two or more are tiled) and everything else but the
/// window you're in goes quiet behind a blur. Nothing is blurred until a window is picked.
/// One blur layer sits over every normal window, with window-shaped holes for the sharp ones; clicks pass through it, so clicking a blurred window brings it forward and it turns sharp.
///
/// macOS won't let Orbit slip a window under another app's front window, so the holes follow the windows instead: the window list is read about 30
/// times a second while Focus is on, and the holes are redrawn only when something moved.
@MainActor
final class FocusService: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case soft, deep, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        /// Blur radius (points), how much darker, and how much colour is left.
        var preset: (blur: Double, dim: Double, saturation: Double) {
            switch self {
            case .soft: (6, 0.12, 0.9)
            case .deep: (18, 0.35, 0.6)
            case .dark: (12, 0.62, 0.35)
            }
        }
    }

    enum Tint: String, CaseIterable, Identifiable {
        case none, warm, cool, rose
        var id: String { rawValue }
        var color: NSColor? {
            switch self {
            case .none: nil
            case .warm: NSColor(red: 1, green: 0.67, blue: 0.35, alpha: 0.16)
            case .cool: NSColor(red: 0.35, green: 0.59, blue: 1, alpha: 0.16)
            case .rose: NSColor(red: 1, green: 0.39, blue: 0.59, alpha: 0.14)
            }
        }
    }

    /// A normal app window on screen. `bounds` is in global screen points, top-left origin.
    struct Window: Identifiable, Equatable {
        let id: CGWindowID
        let pid: pid_t
        let appName: String
        let title: String
        let bounds: CGRect
        let appURL: URL?
    }

    struct Style: Equatable {
        var blur: Double
        var dim: Double
        var saturation: Double
        var grain: Double
        var tint: Tint
    }

    @Published private(set) var isOn = false
    @Published var mode: Mode { didSet { guard mode != oldValue else { return }; applyPreset() } }
    @Published var blur: Double { didSet { styleChanged() } }
    @Published var dim: Double { didSet { styleChanged() } }
    @Published var saturation: Double { didSet { styleChanged() } }
    @Published var grain: Double { didSet { styleChanged() } }
    @Published var tint: Tint { didSet { styleChanged() } }
    /// Windows that stay sharp as well as the one you're in, in the order picked.
    @Published private(set) var picked: [CGWindowID] = []
    /// Normal windows on screen, for the panel: front to back as of when the panel opened, then
    /// kept in that order so tiles don't jump about while windows come forward. Their bounds can
    /// be out of date; `current` has the live ones.
    @Published private(set) var windows: [Window] = []
    /// The same windows as the window server has them now, front to back.
    private var current: [Window] = []
    @Published private(set) var frontID: CGWindowID?

    /// A timed session: its length, when it ends, and how far along it is (0…1).
    @Published private(set) var sessionMinutes = 0
    @Published private(set) var sessionEnd: Date?
    @Published private(set) var progress: Double = 0
    @Published private(set) var remaining: TimeInterval = 0

    var style: Style { Style(blur: blur, dim: dim, saturation: saturation, grain: grain, tint: tint) }
    var isTiming: Bool { sessionEnd != nil }

    /// The blur only goes up once at least one open window is picked: with Focus on and nothing
    /// picked, nothing is blurred.
    var isBlurring: Bool { isOn && picked.contains { id in windows.contains { $0.id == id } } }
    private var blurShown = false

    /// Picked windows that are still open, in pick order.
    var livePicks: [Window] { picked.compactMap { id in current.first { $0.id == id } } }
    /// How two or more picked windows share the screen (nil with fewer than two). Two always start
    /// side by side; another layout lasts as long as that pair. For three or more, the last one
    /// chosen is remembered.
    var layout: FocusLayout? {
        let options = FocusLayout.options(for: livePicks.count)
        guard let first = options.first else { return nil }
        if livePicks.count == 2 { return pairLayout ?? first }
        let saved = defaults.string(forKey: "focus.layout.\(min(livePicks.count, 4))").flatMap(FocusLayout.init(rawValue:))
        return saved.flatMap { options.contains($0) ? $0 : nil } ?? first
    }
    private var pairLayout: FocusLayout?
    private let tiler = FocusTiler()

    private let overlays = FocusOverlays()
    private var tracker: Timer?
    private let reader = DispatchQueue(label: "com.easycontrol.orbit.focus-reader", qos: .userInteractive)
    private var bringingUntil = Date.distantPast
    private var reading = false
    private var forceNext = false
    /// The app you're using, kept up to date by its activation notice.
    private var activePID: pid_t?
    private var sessionTimer: Timer?
    private var lastSnapshot: [CGWindowID: CGRect] = [:]
    private var lastOrder: [CGWindowID] = []
    private var lastSharp: Set<CGWindowID> = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: Any?
    private let defaults = UserDefaults.standard
    private var apps: [pid_t: (name: String, url: URL?)] = [:]

    init() {
        let d = UserDefaults.standard
        let mode = Mode(rawValue: d.string(forKey: "focus.mode") ?? "") ?? .deep
        self.mode = mode
        blur = d.object(forKey: "focus.blur") as? Double ?? mode.preset.blur
        dim = d.object(forKey: "focus.dim") as? Double ?? mode.preset.dim
        saturation = d.object(forKey: "focus.saturation") as? Double ?? mode.preset.saturation
        grain = d.object(forKey: "focus.grain") as? Double ?? 0.25
        tint = Tint(rawValue: d.string(forKey: "focus.tint") ?? "") ?? .none
    }

    /// Gets the blur ready while nothing is moving (shortly after launch).
    func prepare() {
        overlays.prepare(style: style)
        refreshNow(reorder: true)
    }

    // MARK: On and off

    func toggle() { isOn ? turnOff() : turnOn() }

    func turnOn() {
        guard !isOn else { return }
        isOn = true
        overlays.prepare(style: style)
        refreshNow()
        startTracking()
        if !livePicks.isEmpty { arrange() }
        NSLog("[Orbit] focus on: mode=%@ engine=%@", mode.rawValue, overlays.engine)
    }

    /// `surface`: fade everything back slowly, as at the end of a session.
    func turnOff(surface: Bool = false) {
        guard isOn else { return }
        pairLayout = nil
        isOn = false
        stopSession()
        stopTracking()
        tiler.arrange([], forward: [], layout: nil) {}
        if blurShown { overlays.hide(duration: surface ? 2.2 : 0.3) }
        blurShown = false
        NSLog("[Orbit] focus off%@", surface ? " (session done)" : "")
    }

    // MARK: Picking windows

    /// Picking brings the window forward; with two or more picked they're tiled. Unpicking puts a
    /// tiled window back where it was.
    func togglePick(_ id: CGWindowID) {
        pairLayout = nil
        if let i = picked.firstIndex(of: id) { picked.remove(at: i) } else { picked.append(id) }
        if isOn { rearrange(newest: picked.contains(id) ? id : nil) } else { turnOn() }
    }

    func clearPicks() {
        pairLayout = nil
        picked = []
        rearrange()
    }

    func setLayout(_ layout: FocusLayout) {
        if livePicks.count == 2 {
            pairLayout = layout
        } else {
            defaults.set(layout.rawValue, forKey: "focus.layout.\(min(livePicks.count, 4))")
        }
        objectWillChange.send()
        rearrange()
    }

    /// Whether an app coming to the front is Orbit bringing a picked window forward (so the panel
    /// stays open for the next pick) and not you switching apps.
    func isBringingForward(_ pid: pid_t?) -> Bool {
        Date() < bringingUntil && livePicks.contains { $0.pid == pid }
    }

    private func rearrange(newest: CGWindowID? = nil) {
        update(force: true)
        arrange(newest: newest)
    }

    /// The picked windows to bring to the front, in order: any that has an unpicked window in front
    /// of it, then the newest pick, which ends on top.
    private func toBringForward(newest: CGWindowID?) -> [Window] {
        let onTop = Set(current.prefix { picked.contains($0.id) }.map(\.id))
        let newest = newest.flatMap { id in livePicks.first { $0.id == id } }
        return livePicks.filter { !onTop.contains($0.id) && $0.id != newest?.id } + [newest].compactMap { $0 }
    }

    /// Glides the picked windows into place; the blur's holes follow at the screen's pace meanwhile.
    private func arrange(newest: CGWindowID? = nil) {
        let forward = toBringForward(newest: newest)
        if !forward.isEmpty { bringingUntil = Date().addingTimeInterval(1.5) }
        if isOn { track(every: 1.0 / 60) }
        tiler.arrange(livePicks, forward: forward, layout: layout) { [weak self] in
            guard let self else { return }
            if self.isOn { self.track(every: 1.0 / 30) }
            self.refresh(force: true)
        }
    }

    // MARK: Look

    func applyPreset() {
        let p = mode.preset
        blur = p.blur
        dim = p.dim
        saturation = p.saturation
        defaults.set(mode.rawValue, forKey: "focus.mode")
        overlays.apply(style: style, animated: true)
    }

    private func styleChanged() {
        defaults.set(blur, forKey: "focus.blur")
        defaults.set(dim, forKey: "focus.dim")
        defaults.set(saturation, forKey: "focus.saturation")
        defaults.set(grain, forKey: "focus.grain")
        defaults.set(tint.rawValue, forKey: "focus.tint")
        overlays.apply(style: style, animated: false)
    }

    // MARK: Session

    func startSession(minutes: Int) {
        stopSession()
        if !isOn { turnOn() }
        sessionMinutes = minutes
        sessionEnd = Date().addingTimeInterval(Double(minutes) * 60)
        tickSession()
        sessionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickSession() }
        }
    }

    func stopSession() {
        sessionTimer?.invalidate()
        sessionTimer = nil
        sessionEnd = nil
        sessionMinutes = 0
        progress = 0
        remaining = 0
    }

    private func tickSession() {
        guard let end = sessionEnd else { return }
        let total = Double(sessionMinutes) * 60
        remaining = max(0, end.timeIntervalSinceNow)
        progress = total > 0 ? min(1, 1 - remaining / total) : 0
        if remaining <= 0 {
            NSSound(named: "Glass")?.play()
            turnOff(surface: true)
        }
    }

    // MARK: Following the windows

    private func startTracking() {
        track(every: 1.0 / 30)
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                           object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                self?.activePID = pid
                self?.refresh(force: true)
            }
        })
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.overlays.rebuild(style: self.style)
                self.refresh(force: true)
            }
        }
    }

    /// In the common modes, so the blur keeps following while a slider is dragged or a menu is open.
    private func track(every interval: TimeInterval) {
        tracker?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tracker = timer
    }

    private func stopTracking() {
        tracker?.invalidate()
        tracker = nil
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        lastSnapshot = [:]
    }

    /// A window as the window server lists it.
    private struct Listed: Sendable { let id: CGWindowID; let pid: pid_t; let owner: String; let title: String; let bounds: CGRect }

    /// The normal windows on screen, front to back. The window server can take 100 ms or more to
    /// answer while windows are moving, so while Focus is running this is read off the main thread.
    nonisolated private static func readWindows() -> [Listed] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let me = getpid()
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width >= 60, bounds.height >= 40 else { return nil }
            return Listed(id: id, pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "App",
                          title: info[kCGWindowName as String] as? String ?? "", bounds: bounds)
        }
    }

    /// Looks at the windows again in the background and follows any change. One look at a time.
    private func refresh(force: Bool = false) {
        if force { forceNext = true }
        guard !reading else { return }
        reading = true
        reader.async { [weak self] in
            let list = Self.readWindows()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reading = false
                    let force = self.forceNext
                    self.forceNext = false
                    self.current = self.named(list)
                    self.update(force: force)
                }
            }
        }
    }

    /// Looks at the windows right away. `reorder`: list them front to back again (the panel opening).
    func refreshNow(reorder: Bool = false) {
        activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        current = named(Self.readWindows())
        update(force: true, reorder: reorder)
    }

    private func named(_ list: [Listed]) -> [Window] {
        list.map { w in
            let app = apps[w.pid] ?? {
                let running = NSRunningApplication(processIdentifier: w.pid)
                let entry = (name: running?.localizedName ?? w.owner, url: running?.bundleURL)
                apps[w.pid] = entry
                return entry
            }()
            return Window(id: w.id, pid: w.pid, appName: app.name, title: w.title, bounds: w.bounds, appURL: app.url)
        }
    }

    /// Brings the panel's list and the blur in line with `current` and the picks; redraws the holes
    /// when a window moved, came forward or closed.
    private func update(force: Bool, reorder: Bool = false) {
        let found = current
        if apps.count > 200 { apps = [:] }
        // The window you're in: the top window of the app you're using. Some apps keep invisible
        // windows at the top of the list (screen recorders), so the list's first isn't enough.
        let front = (found.first { $0.pid == activePID } ?? found.first)?.id
        let sharp = Set(picked).union(front.map { [$0] } ?? [])
        let snapshot = Dictionary(found.map { ($0.id, $0.bounds) }, uniquingKeysWith: { a, _ in a })
        let order = found.map(\.id)
        let moved = order != lastOrder || snapshot != lastSnapshot
        // Only tell the panel when the list itself changes, not each time a window moves.
        var listed = found
        if !reorder {
            let place = Dictionary(windows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            listed = found.enumerated().sorted {
                (place[$0.element.id] ?? windows.count + $0.offset) < (place[$1.element.id] ?? windows.count + $1.offset)
            }.map(\.element)
        }
        if listed.map(\.id) != windows.map(\.id) || listed.map(\.title) != windows.map(\.title) { windows = listed }
        if frontID != front { frontID = front }
        guard isOn else { return }
        // Up when the first picked window is there, down when none is left.
        let wasShown = blurShown
        if isBlurring != blurShown {
            blurShown = isBlurring
            if blurShown { overlays.show(style: style) } else { overlays.hide(duration: 0.3) }
        }
        guard blurShown else { return }
        if force || moved || sharp != lastSharp || !wasShown {
            lastSnapshot = snapshot
            lastOrder = order
            lastSharp = sharp
            overlays.cut(windows: found.reversed().map { ($0.bounds, sharp.contains($0.id)) })
        }
    }

    /// Takes the blur down at once (quitting Orbit).
    func tearDown() {
        tiler.restoreNow()
        stopSession()
        stopTracking()
        overlays.hide(duration: 0)
        blurShown = false
        isOn = false
    }
}

#if DEBUG
extension FocusService {
    /// For pictures only: sets the state without touching the screen.
    func setPreview(windows: [Window], picked: [CGWindowID], isOn: Bool) {
        self.windows = windows
        current = windows
        self.picked = picked
        self.isOn = isOn
        frontID = windows.first?.id
    }

    /// `-focusTileTest <pid>`: pick that app's windows one by one, unpick them all, and log how long
    /// each pick held up the main thread, the longest stall while windows moved, and where they ended.
    /// `-focusOrderTest <pid>,<pid>`: pick windows of two apps in turn and log how far from the
    /// front each picked one is (0 = frontmost), which app is active, and whether the panel stayed.
    func orderTest(pids: [pid_t], panelOpen: () -> Bool) async {
        try? await Task.sleep(for: .milliseconds(1200))
        refreshNow(reorder: true)
        func state(_ name: String) {
            refreshNow()
            let places = picked.map { id in current.firstIndex { $0.id == id }.map(String.init) ?? "-" }
            NSLog("[Orbit] order test %@: places %@, active app is newest pick's: %d, panel open: %d", name, places.joined(separator: ","),
                  livePicks.last?.pid == activePID ? 1 : 0, panelOpen() ? 1 : 0)
        }
        let a = windows.filter { $0.pid == pids[0] }, b = windows.filter { $0.pid == pids[1] }
        NSLog("[Orbit] order test: A at %@, B at %@ of %d", a.map { w in "\(current.firstIndex(of: w) ?? -1)" }.joined(separator: ","),
              b.map { w in "\(current.firstIndex(of: w) ?? -1)" }.joined(separator: ","), current.count)
        // The back one of each app, then a second of the first app.
        for (name, w) in [("A3", a.last), ("B3", b.last), ("A2", a.dropLast().last)] {
            guard let w else { continue }
            togglePick(w.id)
            try? await Task.sleep(for: .milliseconds(900))
            state("pick \(name)")
        }
        turnOff()
        try? await Task.sleep(for: .milliseconds(600))
        NSLog("[Orbit] order test done")
    }

    func tileTest(pid: pid_t) async {
        let warm = CACurrentMediaTime()
        prepare()
        NSLog("[Orbit] tile test: accessibility=%d, prepare %.1fms", AXIsProcessTrusted() ? 1 : 0, (CACurrentMediaTime() - warm) * 1000)
        try? await Task.sleep(for: .milliseconds(1500))
        let ids = windows.filter { $0.pid == pid }.map(\.id)
        guard ids.count >= 3 else { NSLog("[Orbit] tile test done: needs 3 windows, found %d", ids.count); return }
        func frames() -> String { ids.compactMap { id in current.first { $0.id == id }?.bounds }.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " | ") }
        NSLog("[Orbit] tile test: %d windows, start %@", ids.count, frames())
        func step(_ name: String, _ act: () -> Void) async {
            let t = CACurrentMediaTime()
            act()
            let held = (CACurrentMediaTime() - t) * 1000
            var last = CACurrentMediaTime(), worst = 0.0, seen = Set<String>()
            let end = last + 0.8
            while last < end {
                try? await Task.sleep(for: .milliseconds(4))
                let now = CACurrentMediaTime()
                worst = max(worst, now - last); last = now
                seen.insert(frames())
            }
            NSLog("[Orbit] tile test %@: pick held %.1fms, worst stall %.1fms, %d positions, end %@", name, held, worst * 1000, seen.count, frames())
        }
        await step("pick 1") { togglePick(ids[0]) }
        await step("pick 2") { togglePick(ids[1]) }
        await step("top and bottom") { setLayout(.stacked) }
        await step("unpick 2") { togglePick(ids[1]) }
        await step("pick 2 again (side by side)") { togglePick(ids[1]) }
        await step("pick 3") { togglePick(ids[2]) }
        let saved = defaults.string(forKey: "focus.layout.3")
        await step("layout") { setLayout(.columns) }
        defaults.set(saved, forKey: "focus.layout.3") // the real setting: leave it as it was
        await step("unpick 1") { togglePick(ids[0]) }
        // Off and on again mid-glide: the old places must survive.
        turnOff(); try? await Task.sleep(for: .milliseconds(90)); turnOn(); try? await Task.sleep(for: .milliseconds(90))
        await step("off") { turnOff() }
        refreshNow()
        NSLog("[Orbit] tile test done: %@", frames())
    }

    func previewSession(minutes: Int, left: TimeInterval) {
        sessionMinutes = minutes
        sessionEnd = Date().addingTimeInterval(left)
        remaining = left
        progress = 1 - left / (Double(minutes) * 60)
    }
}
#endif
