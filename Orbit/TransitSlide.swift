import AppKit
import OSLog
import QuartzCore
import ScreenCaptureKit

let transitLog = Logger(subsystem: "com.easycontrol.orbit", category: "transit")

/// Pictures of the windows in the Transit line, so a switch can slide between them.
/// Captured with ScreenCaptureKit (Screen Recording), kept only in memory while Transit is on.
@MainActor
final class TransitSnapshots {
    private var cache: [CGWindowID: CGImage] = [:]

    var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Pictures for `ids`: fresh for the ones in `fresh` (or not cached yet), cached for the rest.
    func images(for ids: [CGWindowID], fresh: Set<CGWindowID>) async -> [CGWindowID: CGImage] {
        let missing = ids.filter { fresh.contains($0) || cache[$0] == nil }
        if !missing.isEmpty { _ = await capture(missing) }
        var result: [CGWindowID: CGImage] = [:]
        for id in ids { result[id] = cache[id] }
        return result
    }

    @discardableResult
    func capture(_ ids: [CGWindowID]) async -> Int {
        guard isAllowed, !ids.isEmpty,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return 0 }
        let wanted = content.windows.filter { ids.contains($0.windowID) }
        let shots = await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
            for window in wanted { group.addTask { await Self.shoot(window) } }
            var shots: [(CGWindowID, CGImage)] = []
            for await (id, image) in group { if let image { shots.append((id, image)) } }
            return shots
        }
        for (id, image) in shots { cache[id] = image }
        return shots.count
    }

    /// Pictures already taken, without waiting.
    func cached(_ ids: [CGWindowID]) -> [CGWindowID: CGImage] {
        var result: [CGWindowID: CGImage] = [:]
        for id in ids { result[id] = cache[id] }
        return result
    }

    func clear() { cache = [:] }

    private nonisolated static func shoot(_ window: SCWindow) async -> (CGWindowID, CGImage?) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (window.windowID, image)
    }
}

/// A screen-sized layer above the app windows that holds pictures of the current window and its
/// neighbours side by side, and slides between them. The real switch happens underneath; the
/// layer goes away when the slide ends, leaving the real window exactly where its picture was.
@MainActor
final class TransitSlideOverlay {
    /// Space between two apps while they slide; the wallpaper shows through it.
    static let gap: CGFloat = 18
    static let cornerRadius: CGFloat = 12

    struct Page {
        /// -1 = the window before, 0 = the current one, 1 = the window after.
        let slot: Int
        let image: CGImage
        /// The window's frame, Cocoa global coordinates (bottom-left origin).
        let frame: CGRect
    }

    private var window: NSWindow?
    private let strip = CALayer()
    private var pictures: [Int: CALayer] = [:]
    private let wallpaper = CALayer()
    private var wallpaperURL: URL?
    private var area: CGRect = .zero
    private(set) var isShowing = false
    private let meter = TransitFrameMeter()

    /// How far one app is from the next.
    var pageWidth: CGFloat { area.width + Self.gap }

    func begin(on screen: NSScreen, pages: [Page]) {
        area = screen.visibleFrame
        let window = self.window ?? makeWindow()
        self.window = window
        window.setFrame(area, display: false)
        guard let root = window.contentView?.layer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        showWallpaper(of: screen, in: root)
        strip.sublayers?.forEach { $0.removeFromSuperlayer() }
        pictures = [:]
        strip.removeAllAnimations()
        strip.anchorPoint = .zero
        strip.bounds = CGRect(origin: .zero, size: area.size)
        strip.position = .zero
        for page in pages {
            // Shadow on an outer layer, picture clipped to rounded corners inside it.
            let frame = CGRect(x: page.frame.minX - area.minX + CGFloat(page.slot) * pageWidth,
                               y: page.frame.minY - area.minY,
                               width: page.frame.width, height: page.frame.height)
            let holder = CALayer()
            holder.frame = frame
            holder.shadowColor = NSColor.black.cgColor
            holder.shadowOpacity = 0.35
            holder.shadowRadius = 14
            holder.shadowOffset = CGSize(width: 0, height: -4)
            holder.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size),
                                       cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil)
            let picture = CALayer()
            picture.frame = CGRect(origin: .zero, size: frame.size)
            picture.contents = page.image
            picture.contentsGravity = .resize
            picture.contentsScale = screen.backingScaleFactor
            picture.cornerRadius = Self.cornerRadius
            picture.cornerCurve = .continuous
            picture.masksToBounds = true
            holder.addSublayer(picture)
            strip.addSublayer(holder)
            pictures[page.slot] = picture
        }
        if strip.superlayer == nil { root.addSublayer(strip) }
        CATransaction.commit()

        window.orderFrontRegardless()
        isShowing = true
        if let view = window.contentView { meter.start(on: view) }
    }

    /// Swaps in a fresher picture once it arrives (the slide starts from the cached one).
    func replace(slot: Int, with image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictures[slot]?.contents = image
        CATransaction.commit()
    }

    /// Where the strip is on screen right now, mid-animation included.
    var currentOffset: CGFloat { (strip.presentation() ?? strip).position.x }

    /// Follows the fingers: `x` is how far the strip has moved (negative = left).
    func setOffset(_ x: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.position = CGPoint(x: x, y: 0)
        CATransaction.commit()
    }

    /// Springs the strip to `x`, starting at `velocity` points per second (the fingers' speed),
    /// so a swipe carries on at the speed it was let go instead of jumping.
    func animate(to x: CGFloat, velocity: CGFloat = 0, completion: @escaping @MainActor () -> Void) {
        let from = currentOffset
        let distance = x - from
        let spring = CASpringAnimation(keyPath: "position.x")
        spring.mass = 1
        spring.stiffness = 260
        spring.damping = 32 // just under critical: settles without a visible bounce
        spring.fromValue = from
        spring.toValue = x
        // The spring's starting speed is measured in whole distances per second.
        spring.initialVelocity = abs(distance) > 1 ? max(0, min(velocity / distance, 12)) : 0
        spring.duration = min(spring.settlingDuration, 0.6)
        spring.timingFunction = CAMediaTimingFunction(name: .linear)

        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        CATransaction.setDisableActions(true)
        strip.position = CGPoint(x: x, y: 0)
        strip.add(spring, forKey: "slide")
        CATransaction.commit()
    }

    /// The desktop picture behind the sliding windows, cropped like the Desktop shows it.
    private func showWallpaper(of screen: NSScreen, in root: CALayer) {
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        if url != wallpaperURL {
            wallpaperURL = url
            wallpaper.contents = url.flatMap { NSImage(contentsOf: $0) }
        }
        // The layer spans the whole screen and is shifted so the visible part lines up with the desktop.
        wallpaper.frame = CGRect(x: screen.frame.minX - area.minX, y: screen.frame.minY - area.minY,
                                 width: screen.frame.width, height: screen.frame.height)
        wallpaper.contentsGravity = .resizeAspectFill
        wallpaper.masksToBounds = true
        if wallpaper.superlayer == nil { root.insertSublayer(wallpaper, at: 0) }
    }

    func end() {
        meter.stop()
        window?.orderOut(nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.removeAllAnimations()
        strip.sublayers?.forEach { $0.removeFromSuperlayer() }
        pictures = [:]
        strip.position = .zero
        CATransaction.commit()
        isShowing = false
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        window.contentView = view
        return window
    }
}
