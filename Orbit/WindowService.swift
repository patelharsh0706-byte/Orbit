import AppKit
import ApplicationServices
import ScreenCaptureKit

/// An app window that is open on screen right now.
struct OpenWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let appURL: URL?
    let title: String
    /// Global frame, top-left origin (the coordinate space Accessibility uses).
    let frame: CGRect
    var thumbnail: NSImage?
}

/// Where a picked window should go.
enum WindowLayout: String, CaseIterable {
    case front, left, right, full, center

    var title: String {
        switch self {
        case .front: "Bring to Front"
        case .left: "Left Half"
        case .right: "Right Half"
        case .full: "Fill Screen"
        case .center: "Center"
        }
    }

    /// The area the window takes on its screen, as fractions (top-left origin), drawn as the
    /// option's picture. `center` keeps the window's size, so its picture is only indicative.
    var unitRect: CGRect? {
        switch self {
        case .front: nil
        case .left: CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .right: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .full: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: CGRect(x: 0.2, y: 0.15, width: 0.6, height: 0.7)
        }
    }
}

/// Lists open windows with live thumbnails (ScreenCaptureKit, needs Screen Recording) and
/// moves / raises them (Accessibility). Only public APIs.
@MainActor
final class WindowService {
    nonisolated static let thumbnailWidth = 220

    var hasScreenRecordingAccess: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the Screen Recording prompt (or opens nothing if it was already denied once).
    func requestScreenRecordingAccess() { CGRequestScreenCaptureAccess() }

    /// Normal app windows on screen, frontmost first, without thumbnails.
    func openWindows() async throws -> (windows: [OpenWindow], sources: [CGWindowID: SCWindow]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownBundleID = Bundle.main.bundleIdentifier
        var sources: [CGWindowID: SCWindow] = [:]
        var windows: [OpenWindow] = []

        for window in content.windows {
            guard window.windowLayer == 0, window.isOnScreen,
                  window.frame.width >= 120, window.frame.height >= 80,
                  let app = window.owningApplication,
                  app.bundleIdentifier != ownBundleID else { continue }
            let running = NSRunningApplication(processIdentifier: app.processID)
            guard running?.activationPolicy == .regular else { continue }

            sources[window.windowID] = window
            windows.append(OpenWindow(
                id: window.windowID,
                pid: app.processID,
                appName: app.applicationName,
                appURL: running?.bundleURL,
                title: window.title?.isEmpty == false ? window.title! : app.applicationName,
                frame: window.frame
            ))
        }

        // ScreenCaptureKit doesn't promise an order; the window server's list is front to back.
        let order = Self.frontToBackOrder()
        windows.sort { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
        return (windows, sources)
    }

    /// Captures a small picture of each window, concurrently.
    func thumbnails(for sources: [CGWindowID: SCWindow]) async -> [CGWindowID: NSImage] {
        await withTaskGroup(of: (CGWindowID, NSImage?).self) { group in
            for (id, window) in sources {
                group.addTask {
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let config = SCStreamConfiguration()
                    let width = Self.thumbnailWidth * 2
                    config.width = width
                    config.height = max(1, Int(Double(width) * window.frame.height / max(window.frame.width, 1)))
                    config.showsCursor = false
                    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
                        return (id, nil)
                    }
                    return (id, NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2)))
                }
            }
            var result: [CGWindowID: NSImage] = [:]
            for await (id, image) in group { if let image { result[id] = image } }
            return result
        }
    }

    private nonisolated static func frontToBackOrder() -> [CGWindowID: Int] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var order: [CGWindowID: Int] = [:]
        for (index, info) in list.enumerated() {
            if let id = info[kCGWindowNumber as String] as? CGWindowID { order[id] = index }
        }
        return order
    }

    // MARK: - Placing (Accessibility)

    /// Brings the window forward and applies the layout. Returns a status message.
    func apply(_ layout: WindowLayout, to window: OpenWindow) async -> String {
        let trusted: Bool
        if layout == .front {
            // Switching needs no permission; Accessibility only picks the exact window
            // when the app has several, and only if it's already granted.
            trusted = AXIsProcessTrusted()
        } else {
            trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            guard trusted else { return "Allow Orbit in Privacy & Security › Accessibility, then try again" }
        }

        let element = trusted ? axWindow(for: window) : nil
        var result = layout == .front ? "Switched to \(window.appName)" : "\(layout.title): \(window.appName)"
        if layout != .front {
            guard let element else { return "Couldn't find that window" }
            if let target = targetFrame(for: layout, window: window) {
                let actual = setFrame(target, of: element, pid: window.pid)
                NSLog("[Orbit] layout %@ for %@: target %@ actual %@", layout.rawValue, window.appName,
                      NSStringFromRect(target), actual.map(NSStringFromRect) ?? "unreadable")
                if let actual, !actual.isClose(to: target) {
                    result = actual.origin.isClose(to: target.origin)
                        ? "\(window.appName) limits its window size"
                        : "\(window.appName) didn't allow the move"
                }
            }
        }
        if let element {
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }

        guard await bringForward(window) else { return "Couldn't switch to \(window.appName)" }
        return result
    }

    /// Activates the window's app through Launch Services, the same path the Apps segment
    /// uses to bring an already-running app forward.
    private func bringForward(_ window: OpenWindow) async -> Bool {
        guard let url = window.appURL else {
            return NSRunningApplication(processIdentifier: window.pid)?.activate() ?? false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return (try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) != nil
    }

    /// The window's new frame in top-left global coordinates, or nil to leave it where it is.
    private func targetFrame(for layout: WindowLayout, window: OpenWindow) -> CGRect? {
        guard layout != .front else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        // Find the screen holding most of the window (Cocoa coordinates are bottom-left).
        let cocoaFrame = CGRect(x: window.frame.minX, y: primaryHeight - window.frame.maxY,
                                width: window.frame.width, height: window.frame.height)
        let screen = NSScreen.screens.max { a, b in
            a.frame.intersection(cocoaFrame).area < b.frame.intersection(cocoaFrame).area
        } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return nil }

        var target: CGRect
        switch layout {
        case .center:
            let size = CGSize(width: min(window.frame.width, visible.width), height: min(window.frame.height, visible.height))
            target = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        default:
            let unit = layout.unitRect!
            target = CGRect(x: visible.minX + unit.minX * visible.width,
                            y: visible.maxY - unit.maxY * visible.height,
                            width: unit.width * visible.width,
                            height: unit.height * visible.height)
        }
        // Back to top-left coordinates for Accessibility.
        target.origin.y = primaryHeight - target.maxY
        return target.integral
    }

    /// Moves and resizes the window, then returns the frame the app actually accepted.
    private func setFrame(_ frame: CGRect, of element: AXUIElement, pid: pid_t) -> CGRect? {
        var origin = frame.origin
        var size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) else { return nil }

        // Chromium / Electron apps animate or ignore frame changes while "enhanced user
        // interface" is on; turn it off for the change and restore it afterwards.
        let app = AXUIElementCreateApplication(pid)
        let enhancedUI = "AXEnhancedUserInterface" as CFString
        var enhancedValue: CFTypeRef?
        let wasEnhanced = AXUIElementCopyAttributeValue(app, enhancedUI, &enhancedValue) == .success
            && (enhancedValue as? Bool) == true
        if wasEnhanced { AXUIElementSetAttributeValue(app, enhancedUI, kCFBooleanFalse) }
        defer { if wasEnhanced { AXUIElementSetAttributeValue(app, enhancedUI, kCFBooleanTrue) } }

        // Move, resize, then move again: some apps clamp the size against the old position.
        let moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        let resized = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        if moved != .success || resized != .success {
            NSLog("[Orbit] AX move=%d resize=%d", moved.rawValue, resized.rawValue)
        }
        return self.frame(of: element)
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    /// The Accessibility element for a window, matched by frame, then by title.
    private func axWindow(for window: OpenWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(window.pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return nil }

        func title(of element: AXUIElement) -> String? {
            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
            return titleRef as? String
        }

        if let match = elements.first(where: { element in
            guard let f = frame(of: element) else { return false }
            return abs(f.minX - window.frame.minX) < 4 && abs(f.minY - window.frame.minY) < 4
                && abs(f.width - window.frame.width) < 4 && abs(f.height - window.frame.height) < 4
        }) { return match }
        return elements.first { title(of: $0) == window.title } ?? elements.first
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    /// Within a few points, since apps round frames to their own grid (e.g. Terminal's character cells).
    func isClose(to other: CGRect) -> Bool {
        origin.isClose(to: other.origin) && abs(width - other.width) <= 24 && abs(height - other.height) <= 24
    }
}

private extension CGPoint {
    func isClose(to other: CGPoint) -> Bool { abs(x - other.x) <= 8 && abs(y - other.y) <= 8 }
}
