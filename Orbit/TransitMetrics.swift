import AppKit
import QuartzCore

/// Timing for each Transit switch, written to the log as one `measure` line per swipe or key press,
/// so we can see where a stutter comes from. Times are in milliseconds.
///
/// - refresh: re-reading every app's window list before the switch (blocks everything).
/// - ready: from the gesture/key to the pictures being on screen.
/// - cached: whether the pictures were already taken (no capture wait).
/// - events: finger-movement events handled; lag = time from the trackpad event to Orbit handling it.
/// - gap: longest pause between two handled finger events.
/// - follow: time spent moving the pictures and the icon strip for one event.
/// - frames: screen refreshes while the pictures follow the fingers / while they settle;
///   missed = refreshes that came over 1.5× late (a visible hitch); worst = longest one.
/// - arrive: bringing the real window forward (Accessibility calls into the other app).
@MainActor
final class TransitMetrics {
    static let shared = TransitMetrics()

    private var kind = ""
    private var start: TimeInterval = 0
    private var refreshMs = 0.0
    private var readyMs: Double?
    private var cached = false
    private var events = 0
    private var lagSum = 0.0, lagMax = 0.0
    private var lastHandled: TimeInterval?
    private var gapMax = 0.0
    private var followSum = 0.0, followMax = 0.0
    private var arriveMs = 0.0
    private var phase = 0 // 0 = following, 1 = settling
    private var frames = [0, 0], missed = [0, 0], worst = [0.0, 0.0]
    private var lastFrame: CFTimeInterval?
    private var nominal: CFTimeInterval = 1.0 / 60
    private var active = false

    /// When the event tap saw the finger event now being handled.
    var lastTap: TimeInterval = 0
    private(set) var outcome = ""
    func will(_ outcome: String) { self.outcome = outcome }

    nonisolated static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    nonisolated static func ms(since t: TimeInterval) -> Double { (now - t) * 1000 }

    func begin(_ kind: String, at time: TimeInterval? = nil) {
        let time = time ?? Self.now
        self.kind = kind
        start = time
        refreshMs = 0; readyMs = nil; cached = false
        events = 0; lagSum = 0; lagMax = 0; lastHandled = nil; gapMax = 0
        followSum = 0; followMax = 0; arriveMs = 0
        phase = 0; frames = [0, 0]; missed = [0, 0]; worst = [0, 0]; lastFrame = nil
        active = true
    }

    func refreshed(_ ms: Double) { refreshMs = ms }
    func ready(cached: Bool) { guard active, readyMs == nil else { return }; readyMs = Self.ms(since: start); self.cached = cached }
    func arrived(_ ms: Double) { arriveMs = ms }
    func settling() { phase = 1; lastFrame = nil }

    /// A finger event reached the main thread; `tapTime` is when the event tap saw it.
    func event(tapTime: TimeInterval) {
        guard active else { return }
        let now = Self.now
        events += 1
        let lag = (now - tapTime) * 1000
        lagSum += lag; lagMax = max(lagMax, lag)
        if let last = lastHandled { gapMax = max(gapMax, (now - last) * 1000) }
        lastHandled = now
    }

    func followed(_ ms: Double) { followSum += ms; followMax = max(followMax, ms) }

    func frame(_ timestamp: CFTimeInterval, duration: CFTimeInterval) {
        guard active else { return }
        if duration > 0 { nominal = duration }
        if let last = lastFrame {
            let interval = timestamp - last
            frames[phase] += 1
            if interval > nominal * 1.5 { missed[phase] += 1 }
            worst[phase] = max(worst[phase], interval * 1000)
        }
        lastFrame = timestamp
    }

    func finish(_ outcome: String) {
        guard active else { return }
        active = false
        let f = { (v: Double) in String(format: "%.0f", v) }
        let avgLag = events > 0 ? lagSum / Double(events) : 0
        let avgFollow = events > 0 ? followSum / Double(events) : 0
        let line = "\(kind) → \(outcome) | total \(f(Self.ms(since: start))) refresh \(f(refreshMs)) ready \(readyMs.map(f) ?? "-") cached \(cached)"
            + " | events \(events) lag avg \(String(format: "%.1f", avgLag)) max \(f(lagMax)) gap max \(f(gapMax))"
            + " follow avg \(String(format: "%.1f", avgFollow)) max \(f(followMax))"
            + " | frames follow \(frames[0]) missed \(missed[0]) worst \(f(worst[0]))"
            + " settle \(frames[1]) missed \(missed[1]) worst \(f(worst[1])) @\(f(1 / nominal))Hz"
            + " | arrive \(f(arriveMs))"
        transitLog.notice("measure \(line, privacy: .public)")
    }
}

/// Counts screen refreshes on the main thread while the slide is on screen.
@MainActor
final class TransitFrameMeter: NSObject {
    private var link: CADisplayLink?

    func start(on view: NSView) {
        stop()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        TransitMetrics.shared.frame(link.timestamp, duration: link.duration)
    }
}
