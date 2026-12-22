import AppKit
import ApplicationServices

/// How picked windows share the screen in Focus. One picked window just comes forward at its own
/// size; two or more are tiled. Each count has a few layouts; the first is the default.
enum FocusLayout: String, CaseIterable, Identifiable {
    case halves, stacked, bigLeft, columns, rows, grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .halves: "Side by side"
        case .stacked: "Top and bottom"
        case .bigLeft: "One big, two stacked"
        case .columns: "Columns"
        case .rows: "Rows"
        case .grid: "Grid"
        }
    }

    static func options(for count: Int) -> [FocusLayout] {
        switch count {
        case ..<2: []
        case 2: [.halves, .stacked]
        case 3: [.bigLeft, .columns, .rows]
        default: [.grid, .columns]
        }
    }

    /// Each window's place as a fraction of the screen (top-left origin), in pick order.
    func units(count n: Int) -> [CGRect] {
        guard n > 0 else { return [] }
        switch self {
        case .halves:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]
        case .stacked:
            return [CGRect(x: 0, y: 0, width: 1, height: 0.5), CGRect(x: 0, y: 0.5, width: 1, height: 0.5)]
        case .bigLeft:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1),
                    CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                    CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        case .columns:
            return (0..<n).map { CGRect(x: CGFloat($0) / CGFloat(n), y: 0, width: 1 / CGFloat(n), height: 1) }
        case .rows:
            return (0..<n).map { CGRect(x: 0, y: CGFloat($0) / CGFloat(n), width: 1, height: 1 / CGFloat(n)) }
        case .grid:
            let cols = Int(ceil(sqrt(Double(n))))
            let rows = Int(ceil(Double(n) / Double(cols)))
            return (0..<n).map { i in
                CGRect(x: CGFloat(i % cols) / CGFloat(cols), y: CGFloat(i / cols) / CGFloat(rows),
                       width: 1 / CGFloat(cols), height: 1 / CGFloat(rows))
            }
        }
    }

    /// The frames in an area (top-left global coordinates), with a small gap between windows.
    func frames(count n: Int, in area: CGRect, gap: CGFloat = 8) -> [CGRect] {
        units(count: n).map { u in
            CGRect(x: area.minX + u.minX * area.width, y: area.minY + u.minY * area.height,
                   width: u.width * area.width, height: u.height * area.height)
                .insetBy(dx: gap / 2, dy: gap / 2)
                .integral
        }
    }
}

/// Moves picked windows into place and remembers where each was, so it can put them back.
/// Apps can take a while to answer a move, so all of that happens on its own queue: the panel's
/// animations never wait for another app. `saved` and `elements` are only touched on that queue.
final class FocusTiler: @unchecked Sendable {
    private struct Saved { let element: AXUIElement; let pid: pid_t; let frame: CGRect }
    private struct Move { let id: CGWindowID; let element: AXUIElement; let pid: pid_t; let from: CGRect; let to: CGRect }

    private let queue = DispatchQueue(label: "com.easycontrol.orbit.focus-tiler", qos: .userInteractive)
    private var saved: [CGWindowID: Saved] = [:]
    private var elements: [CGWindowID: AXUIElement] = [:]

    private let lock = NSLock()
    private var latest = 0

    private static let glide: TimeInterval = 0.26

    /// Arranges the picked windows (in pick order). The ones in `forward` come to the front, the last
    /// of them on top and ready for typing; two or more picked are tiled on the screen the first is on. Windows no longer tiled go back where they were.
    /// A newer call takes over from wherever the windows have got to. `done` is only called for
    /// the newest one.
    @MainActor
    func arrange(_ picked: [FocusService.Window], forward: [FocusService.Window], layout: FocusLayout?, done: @escaping @MainActor () -> Void) {
        let turn = nextTurn()
        var targets: [CGWindowID: CGRect] = [:]
        if let layout, picked.count >= 2 {
            let frames = layout.frames(count: picked.count, in: Self.visibleArea(around: picked[0].bounds))
            for (w, frame) in zip(picked, frames) { targets[w.id] = frame }
        }
        queue.async { [self] in
            if isLatest(turn) { run(picked, forward: forward, targets: targets, turn: turn) }
            DispatchQueue.main.async { [self] in
                MainActor.assumeIsolated { if isLatest(turn) { done() } }
            }
        }
    }

    /// Quitting: every tiled window goes back where it was, at once, before Orbit is gone.
    @MainActor
    func restoreNow() {
        _ = nextTurn()
        queue.sync {
            for s in saved.values { Self.set(s.frame, of: s.element, resize: true) }
            saved = [:]
        }
    }

    // MARK: On the queue

    private func run(_ picked: [FocusService.Window], forward: [FocusService.Window], targets: [CGWindowID: CGRect], turn: Int) {
        let began = CACurrentMediaTime()
        for w in forward { bringForward(w) }
        let raised = CACurrentMediaTime()
        // A busy app can miss its turn (no answer in time): go again for any window left behind.
        for attempt in 1...4 {
            place(picked, targets: targets, turn: turn)
            guard isLatest(turn) else { return }
            let left = picked.filter { w in
                guard let to = targets[w.id] else { return false }
                guard let element = elements[w.id], let now = Self.frame(of: element) else { return true }
                // Some apps keep their own size: being in the right place is enough.
                return !now.origin.isClose(to: to.origin)
            }
            if left.isEmpty || attempt == 4 {
                NSLog("[Orbit] focus arrange: %d picked, forward %.0fms, placed %.0fms, tries %d%@", picked.count,
                      (raised - began) * 1000, (CACurrentMediaTime() - raised) * 1000, attempt,
                      left.isEmpty ? "" : ", not placed: " + left.map(\.appName).joined(separator: ", "))
                return
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
    }

    private func place(_ picked: [FocusService.Window], targets: [CGWindowID: CGRect], turn: Int) {
        var moves: [Move] = []
        for w in picked {
            guard let to = targets[w.id], let element = element(for: w), let from = Self.frame(of: element) else { continue }
            if saved[w.id] == nil { saved[w.id] = Saved(element: element, pid: w.pid, frame: from) }
            moves.append(Move(id: w.id, element: element, pid: w.pid, from: from, to: to))
        }
        let returning = Set(saved.keys).subtracting(targets.keys)
        for id in returning {
            guard let s = saved[id] else { continue }
            guard let from = Self.frame(of: s.element) else { saved[id] = nil; continue } // closed
            moves.append(Move(id: id, element: s.element, pid: s.pid, from: from, to: s.frame))
        }
        // Forget a window's old place only once it's really back there.
        if glide(moves, turn: turn) { for id in returning { saved[id] = nil } }
    }

    /// Raising a window only lifts it above its own app's windows; to come above everything its app
    /// has to be the one in front too. `NSRunningApplication.activate()` is only a request, which
    /// macOS ignores when Orbit isn't the active app. Accessibility can do it, but brings all the
    /// app's windows up, over the other picked ones; so first ask for just its front window.
    private func bringForward(_ w: FocusService.Window) {
        let element = element(for: w)
        if let element {
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if !Self.activateFrontWindow(of: w.pid),
           AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) != .success, let url = w.appURL {
            let how = NSWorkspace.OpenConfiguration()
            how.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: how)
        }
        if let element { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
    }

    /// Makes an app active with only its front window coming forward. This is the old Process
    /// Manager call: still in macOS, but hidden from Swift, so it's looked up by name; false if a
    /// future macOS drops it.
    private static func activateFrontWindow(of pid: pid_t) -> Bool {
        typealias GetProcess = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
        typealias SetFront = @convention(c) (UnsafePointer<ProcessSerialNumber>, UInt32) -> OSStatus
        let all = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let get = dlsym(all, "GetProcessForPID"), let set = dlsym(all, "SetFrontProcessWithOptions") else { return false }
        var process = ProcessSerialNumber()
        guard unsafeBitCast(get, to: GetProcess.self)(pid, &process) == noErr else { return false }
        let frontWindowOnly: UInt32 = 1
        return unsafeBitCast(set, to: SetFront.self)(&process, frontWindowOnly) == noErr
    }

    /// Moves all the windows together along one ease-out curve. The curve follows the clock, so a
    /// slow app gets fewer steps, not a longer wait. False if a newer arrangement took over.
    private func glide(_ all: [Move], turn: Int) -> Bool {
        let moves = all.filter { $0.from != $0.to }
        guard !moves.isEmpty else { return isLatest(turn) }

        // Chromium / Electron apps ignore or animate frame changes themselves while "enhanced
        // user interface" is on: off for the glide, back on after.
        let enhanced = Set(moves.map(\.pid)).map(AXUIElementCreateApplication).filter { app in
            AXUIElementSetMessagingTimeout(app, 0.5)
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, Self.enhancedUI, &value) == .success && (value as? Bool) == true
        }
        enhanced.forEach { AXUIElementSetAttributeValue($0, Self.enhancedUI, kCFBooleanFalse) }
        defer { enhanced.forEach { AXUIElementSetAttributeValue($0, Self.enhancedUI, kCFBooleanTrue) } }

        let start = CACurrentMediaTime()
        while true {
            guard isLatest(turn) else { return false }
            let frameStart = CACurrentMediaTime()
            let t = (frameStart - start) / Self.glide
            if t >= 1 { break }
            let k = CGFloat(1 - pow(1 - t, 3))
            for m in moves { Self.set(m.from.mixed(with: m.to, k), of: m.element, resize: m.from.size != m.to.size) }
            let rest = 1.0 / 60 - (CACurrentMediaTime() - frameStart)
            if rest > 0 { Thread.sleep(forTimeInterval: rest) }
        }
        for m in moves {
            // Some apps clamp the size against the old position: move again after resizing.
            Self.set(m.to, of: m.element, resize: true)
            Self.set(m.to, of: m.element, resize: false)
        }
        return true
    }

    /// The Accessibility window for a window-server window: same app, same frame, and the same
    /// title when several of the app's windows sit in the same place.
    private func element(for w: FocusService.Window) -> AXUIElement? {
        if let e = elements[w.id] { return e }
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let list = Self.value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let near = list.filter { e in
            !elements.values.contains { CFEqual($0, e) } && Self.frame(of: e)?.isClose(to: w.bounds) == true
        }
        let match = near.first { Self.value($0, kAXTitleAttribute) as? String == w.title } ?? near.first
        if let match {
            AXUIElementSetMessagingTimeout(match, 0.5)
            elements[w.id] = match
        }
        return match
    }

    private static let enhancedUI = "AXEnhancedUserInterface" as CFString

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), let dimensions = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(dimensions as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    private static func set(_ frame: CGRect, of element: AXUIElement, resize: Bool) {
        var origin = frame.origin, size = frame.size
        if let position = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        }
        if resize, let dimensions = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
        }
    }

    // MARK: Turns

    private func nextTurn() -> Int { lock.withLock { latest += 1; return latest } }
    private func isLatest(_ turn: Int) -> Bool { lock.withLock { latest == turn } }

    /// The visible part (below the menu bar, above the Dock) of the screen a window is mostly on,
    /// in top-left global coordinates.
    @MainActor
    private static func visibleArea(around bounds: CGRect) -> CGRect {
        let cocoa = WindowService.flipped(bounds)
        let screen = NSScreen.screens.max {
            $0.frame.intersection(cocoa).area < $1.frame.intersection(cocoa).area
        } ?? NSScreen.screens[0]
        return WindowService.flipped(screen.visibleFrame).insetBy(dx: 4, dy: 4)
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    /// Part of the way (0…1) to another frame, on whole points.
    func mixed(with other: CGRect, _ k: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * k).rounded() }
        return CGRect(x: mix(minX, other.minX), y: mix(minY, other.minY),
                      width: mix(width, other.width), height: mix(height, other.height))
    }
}
