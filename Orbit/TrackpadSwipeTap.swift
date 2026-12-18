import AppKit
import CoreGraphics

/// Watches two-finger trackpad scrolls system-wide while Transit is on. At the start of each
/// gesture it decides once: mostly sideways → Orbit takes the whole gesture (momentum included)
/// and reports it as it moves, so the windows can follow the fingers; mostly up/down → the
/// gesture goes to the app untouched. An active event tap needs Accessibility.
final class TrackpadSwipeTap {
    /// A sideways gesture started.
    var onBegin: (@MainActor () -> Void)?
    /// Sideways finger travel so far, in points: negative = fingers moved left (towards the next window).
    var onMove: (@MainActor (CGFloat) -> Void)?
    /// Fingers lifted: total travel, and speed in points per second at the moment they lifted.
    var onEnd: (@MainActor (CGFloat, CGFloat) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The tap runs on its own thread, so a busy main thread can't make macOS switch it off
    /// (it does that to a tap that takes over a second to answer) and finger movements aren't lost.
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    private enum Lock { case undecided, sideways, vertical }
    private var lock = Lock.undecided
    private var travel = CGSize.zero
    private var ended = false
    /// Recent (time, dx) samples for the lift-off speed.
    private var samples: [(TimeInterval, CGFloat)] = []

    /// Points of finger travel before the direction is decided.
    private let decideAfter: CGFloat = 6

    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<TrackpadSwipeTap>.fromOpaque(context).takeUnretainedValue()
            return me.handle(type, event)
        }, userInfo: context) else {
            transitLog.error("couldn't create the swipe event tap (Accessibility?)")
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        reset()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let loop = CFRunLoopGetCurrent()
            self?.runLoop = loop
            CFRunLoopAddSource(loop, source, .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Orbit Transit swipe"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        ready.wait()
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source, let runLoop { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        if let runLoop { CFRunLoopStop(runLoop) }
        tap = nil
        source = nil
        runLoop = nil
        thread = nil
    }

    private func reset() {
        lock = .undecided
        travel = .zero
        ended = false
        samples = []
    }

    private func send(_ work: @escaping @MainActor () -> Void) {
        let tapTime = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { MainActor.assumeIsolated { TransitMetrics.shared.lastTap = tapTime; work() } }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            transitLog.notice("swipe tap was switched off by macOS (\(type == .tapDisabledByTimeout ? "too slow" : "user input", privacy: .public)); turning it back on")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel,
              event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return Unmanaged.passUnretained(event) }

        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)        // 1 began, 2 changed, 4 ended, 8 cancelled, 128 may begin
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)   // 1 begin, 2 continue, 3 end

        // Coasting after the fingers lift belongs to whoever owned the gesture.
        if momentum != 0 {
            let owned = lock == .sideways
            if momentum == 3 { reset() }
            return owned ? nil : Unmanaged.passUnretained(event)
        }
        guard phase != 0 else { return Unmanaged.passUnretained(event) } // not a trackpad gesture

        if phase == 1 || phase == 128 { reset() }

        // Finger direction, whatever the natural-scrolling setting.
        let ns = NSEvent(cgEvent: event)
        let inverted = ns?.isDirectionInvertedFromDevice ?? true
        let dx = (ns?.scrollingDeltaX ?? 0) * (inverted ? 1 : -1)
        let dy = (ns?.scrollingDeltaY ?? 0) * (inverted ? 1 : -1)
        let lifted = phase == 4 || phase == 8

        switch lock {
        case .vertical:
            return Unmanaged.passUnretained(event)
        case .undecided:
            travel.width += dx
            travel.height += dy
            if abs(travel.width) + abs(travel.height) >= decideAfter {
                lock = abs(travel.width) > abs(travel.height) * 1.5 ? .sideways : .vertical
            }
            guard lock == .sideways else { return Unmanaged.passUnretained(event) }
            transitLog.debug("swipe began (natural=\(inverted, privacy: .public))")
            let begin = onBegin, move = onMove, x = travel.width
            send { begin?(); move?(x) }
        case .sideways:
            guard !ended else { return nil }
            travel.width += dx
            let now = ProcessInfo.processInfo.systemUptime
            samples.append((now, dx))
            samples.removeAll { now - $0.0 > 0.08 }
            if lifted {
                ended = true
                let span = max((samples.last?.0 ?? now) - (samples.first?.0 ?? now), 1.0 / 60)
                let velocity = samples.count > 1 ? samples.dropFirst().reduce(0) { $0 + $1.1 } / CGFloat(span) : 0
                let end = onEnd, x = travel.width
                send { end?(x, velocity) }
            } else if dx != 0 {
                let move = onMove, x = travel.width
                send { move?(x) }
            }
        }
        // Fingers lifting keeps the lock, so the momentum that follows is taken too.
        return nil
    }
}
