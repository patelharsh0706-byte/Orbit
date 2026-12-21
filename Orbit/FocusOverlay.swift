import AppKit
import QuartzCore

/// The blur that Focus lays over the screen: one see-through, click-through window per display,
/// just above normal app windows (menus, tooltips, the Dock and the menu bar stay above it). It
/// blurs, dims, tints and grains what's behind it, except where `cut` leaves holes for sharp windows.
@MainActor
final class FocusOverlays {
    private var windows: [FocusOverlayWindow] = []
    private var shown = false
    private var generation = 0
    private var lastCut: [(CGRect, Bool)] = []
    /// "backdrop" (adjustable blur) or "effect view" (system blur, fixed strength).
    private(set) var engine = FocusBlurView.canMakeBackdrop ? "backdrop" : "effect view"

    /// Builds the overlays ahead of time and has them drawn once, unseen, so the first pick
    /// doesn't wait for them. Builds them again if the screens changed since.
    func prepare(style: FocusService.Style) {
        guard !shown else { return }
        guard windows.map(\.frame) != NSScreen.screens.map(\.frame) else { return }
        windows.forEach { $0.orderOut(nil); $0.close() }
        build(style: style)
        for w in windows {
            w.alphaValue = 0
            w.orderFrontRegardless()
        }
        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.generation == gen, !self.shown else { return }
            self.windows.forEach { $0.orderOut(nil) }
        }
    }

    func show(style: FocusService.Style) {
        if windows.isEmpty { build(style: style) }
        shown = true
        generation += 1
        for w in windows {
            if !w.isVisible { w.alphaValue = 0 }
            w.orderFrontRegardless()
        }
        fade(to: 1, duration: 0.35)
    }

    func hide(duration: TimeInterval) {
        shown = false
        generation += 1
        let gen = generation
        guard duration > 0 else { windows.forEach { $0.orderOut(nil) }; return }
        fade(to: 0, duration: duration, timing: duration > 1 ? .easeInEaseOut : .easeIn) { [weak self] in
            guard let self, self.generation == gen, !self.shown else { return }
            self.windows.forEach { $0.orderOut(nil) }
        }
    }

    func rebuild(style: FocusService.Style) {
        windows.forEach { $0.orderOut(nil); $0.close() }
        windows = []
        build(style: style)
        if shown {
            windows.forEach { $0.alphaValue = 1; $0.orderFrontRegardless() }
            cut(windows: lastCut)
        }
    }

    func apply(style: FocusService.Style, animated: Bool) {
        windows.forEach { $0.blurView.apply(style, animated: animated) }
    }

    /// `windows`: every normal window, back to front, and whether it stays sharp.
    func cut(windows rects: [(CGRect, Bool)]) {
        lastCut = rects
        windows.forEach { $0.blurView.cut(rects) }
    }

    private func build(style: FocusService.Style) {
        windows = NSScreen.screens.map { FocusOverlayWindow(screen: $0, style: style) }
        engine = windows.first?.blurView.engine ?? engine
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval,
                      timing: CAMediaTimingFunctionName = .easeOut, done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: timing)
            windows.forEach { $0.animator().alphaValue = alpha }
        }, completionHandler: done.map { done in { MainActor.assumeIsolated { done() } } })
    }
}

final class FocusOverlayWindow: NSWindow {
    let blurView: FocusBlurView

    init(screen: NSScreen, style: FocusService.Style) {
        blurView = FocusBlurView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        // Just above normal windows; app menus, tooltips and floating panels stay above.
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        animationBehavior = .none
        contentView = blurView
        setFrame(screen.frame, display: false)
        blurView.apply(style, animated: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Blur + dim + tint + grain, masked to everything but the sharp windows.
final class FocusBlurView: NSView {
    private let screenFrame: CGRect
    private let blurHost = NSView()
    private var backdrop: CALayer?
    private var effectView: NSVisualEffectView?
    private let shadeHost = NSView()
    private let dimLayer = CALayer()
    private let tintLayer = CALayer()
    private let grainLayer = CALayer()
    private let maskLayer = CAShapeLayer()
    let engine: String

    /// Window corners on this macOS, so the holes match the windows.
    private static let cornerRadius: CGFloat =
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10

    init(frame: NSRect, screen: NSScreen) {
        screenFrame = screen.frame
        if let layer = Self.makeBackdrop() {
            backdrop = layer
            engine = "backdrop"
        } else {
            engine = "effect view"
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true

        blurHost.frame = bounds
        blurHost.autoresizingMask = [.width, .height]
        if let backdrop {
            backdrop.frame = bounds
            blurHost.layer = backdrop
            blurHost.wantsLayer = true
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.autoresizingMask = [.width, .height]
            effect.material = .fullScreenUI
            effect.blendingMode = .behindWindow
            effect.state = .active
            blurHost.addSubview(effect)
            effectView = effect
        }
        addSubview(blurHost)

        let shade = CALayer()
        shadeHost.frame = bounds
        shadeHost.autoresizingMask = [.width, .height]
        shadeHost.layer = shade
        shadeHost.wantsLayer = true
        for l in [dimLayer, tintLayer, grainLayer] {
            l.frame = bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            shade.addSublayer(l)
        }
        dimLayer.backgroundColor = NSColor.black.cgColor
        grainLayer.backgroundColor = NSColor(patternImage: Self.noise).cgColor
        grainLayer.compositingFilter = "overlayBlendMode"
        addSubview(shadeHost)

        maskLayer.fillRule = .evenOdd
        maskLayer.path = CGPath(rect: bounds, transform: nil)
        layer?.mask = maskLayer
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func apply(_ style: FocusService.Style, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(animated ? 0.35 : 0)
        if let backdrop {
            backdrop.setValue(style.blur, forKeyPath: "filters.blur.inputRadius")
            backdrop.setValue(style.saturation, forKeyPath: "filters.sat.inputAmount")
        } else {
            // The system blur has one strength: the slider fades it in and out instead.
            effectView?.alphaValue = CGFloat(min(1, style.blur / 12))
        }
        dimLayer.opacity = Float(style.dim)
        tintLayer.backgroundColor = style.tint.color?.cgColor ?? NSColor.clear.cgColor
        grainLayer.opacity = Float(style.grain * 0.5)
        CATransaction.commit()
    }

    /// Leaves holes where sharp windows can be seen. Windows come back to front, so a blurred
    /// window lying over part of a sharp one stays blurred there.
    func cut(_ rects: [(CGRect, Bool)]) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        var sharp = CGPath(rect: .zero, transform: nil)
        for (global, isSharp) in rects {
            let local = CGRect(x: global.minX - screenFrame.minX,
                               y: primaryHeight - global.maxY - screenFrame.minY,
                               width: global.width, height: global.height)
            guard local.intersects(bounds) else { continue }
            let shape = CGPath(roundedRect: local, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil)
            sharp = isSharp ? sharp.union(shape) : sharp.subtracting(shape)
        }
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addPath(sharp)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.path = path
        CATransaction.commit()
    }

    // MARK: Pieces

    static var canMakeBackdrop: Bool { NSClassFromString("CABackdropLayer") != nil && filter("gaussianBlur") != nil }

    /// The layer the system blur is made of, with a blur radius and saturation Orbit can set.
    /// Not public API; when it isn't there, Focus uses NSVisualEffectView (fixed blur).
    private static func makeBackdrop() -> CALayer? {
        if UserDefaults.standard.string(forKey: "focusBlurEngine") == "effect" { return nil }
        guard let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let blur = filter("gaussianBlur"), let sat = filter("colorSaturate") else { return nil }
        let layer = cls.init()
        layer.setValue(true, forKey: "windowServerAware")
        blur.setValue("blur", forKey: "name")
        blur.setValue(true, forKey: "inputNormalizeEdges")
        sat.setValue("sat", forKey: "name")
        layer.filters = [blur, sat]
        return layer
    }

    private static func filter(_ type: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let make = NSSelectorFromString("filterWithType:")
        guard cls.responds(to: make), let made = cls.perform(make, with: type) else { return nil }
        return made.takeUnretainedValue() as? NSObject
    }

    /// A small tile of film grain, repeated over the screen.
    private static let noise: NSImage = {
        let size = 128
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        var seed: UInt32 = 0x9E3779B9
        for i in 0..<(size * size) {
            seed = seed &* 1664525 &+ 1013904223
            let v = UInt8(truncatingIfNeeded: seed >> 24)
            bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v; bytes[i * 4 + 3] = 255
        }
        let image = bytes.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        return image.map { NSImage(cgImage: $0, size: NSSize(width: size / 2, height: size / 2)) } ?? NSImage()
    }()
}
