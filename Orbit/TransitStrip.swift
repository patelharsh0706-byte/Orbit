import AppKit
import SwiftUI

/// What the icon strip shows: every stop in the line, and where along it we are.
@MainActor
final class TransitStripModel: ObservableObject {
    struct Item: Identifiable {
        let id: Int
        let icon: NSImage?
        /// "Safari", or "Safari · Docs" when the app has more than one window in the line.
        let name: String
        /// 1, 2, … when the app has more than one window in the line.
        let badge: Int?
    }

    @Published var items: [Item] = []
    /// Fractional so the strip can slide smoothly between stops.
    @Published var position: Double = 0
    @Published var isVisible = false
}

/// The strip of app icons at the bottom of the screen while switching. The current window sits
/// in the middle, larger and outlined; the rest slide with it and fade towards the ends.
struct TransitStripView: View {
    @ObservedObject var model: TransitStripModel

    static let iconSize: CGFloat = 46
    static let pitch: CGFloat = 68
    static let width: CGFloat = pitch * 5 + 24
    static let height: CGFloat = 108

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let current = Int(model.position.rounded())
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.black.opacity(0.45))
            shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1)

            ZStack {
                ForEach(model.items) { item in
                    let distance = Double(item.id) - model.position
                    icon(item, isCurrent: item.id == current)
                        .scaleEffect(1 + 0.24 * max(0, 1 - abs(distance)))
                        .opacity(max(0.3, 1 - 0.3 * abs(distance)))
                        .offset(x: distance * Self.pitch, y: -12)
                }
            }
            .frame(width: Self.width, height: Self.height)
            .clipped()

            if model.items.indices.contains(current) {
                Text(model.items[current].name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: Self.width - 24)
                    .offset(y: 36)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .environment(\.colorScheme, .dark)
        .opacity(model.isVisible ? 1 : 0)
    }

    private func icon(_ item: TransitStripModel.Item, isCurrent: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = item.icon {
                    Image(nsImage: image).resizable()
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(Color.gray)
                }
            }
            .frame(width: Self.iconSize, height: Self.iconSize)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(isCurrent ? 0.9 : 0), lineWidth: 2)
                    .padding(-3)
            )
            if let badge = item.badge {
                Text("\(badge)")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white))
                    .offset(x: 5, y: -5)
            }
        }
    }
}

/// Shows the strip in a click-through panel at the bottom centre of the screen, and fades it
/// out a moment after the last switch.
@MainActor
final class TransitStripController {
    private let model = TransitStripModel()
    private var hideWork: DispatchWorkItem?
    /// Seconds the strip stays after the last switch.
    private let linger: TimeInterval = 1.4

    private lazy var panel: NSPanel = {
        let frame = NSRect(x: 0, y: 0, width: TransitStripView.width, height: TransitStripView.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true // resets `level`, so set the level after it
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let host = NSHostingView(rootView: TransitStripView(model: model))
        host.frame = frame
        panel.contentView = host
        return panel
    }()

    /// Follows the fingers during a swipe: `position` is fractional (2.4 = 40% of the way to stop 4).
    func track(stops: [TransitStop], position: Double, on screen: NSScreen) {
        if model.items.count != stops.count { model.items = Self.items(for: stops) }
        hideWork?.cancel()
        place(on: screen)
        model.isVisible = true
        model.position = position
    }

    func show(stops: [TransitStop], index: Int, on screen: NSScreen) {
        let wasHidden = !model.isVisible
        model.items = Self.items(for: stops)
        if wasHidden { model.position = Double(index) }

        place(on: screen)
        withAnimation(.easeOut(duration: 0.15)) { model.isVisible = true }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { model.position = Double(index) }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + linger, execute: work)
    }

    private func place(on screen: NSScreen) {
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.midX - TransitStripView.width / 2, y: visible.minY + 28))
        panel.orderFrontRegardless()
    }

    static func items(for stops: [TransitStop]) -> [TransitStripModel.Item] {
        stops.enumerated().map { i, stop in
            let sameApp = stops.filter { $0.appName == stop.appName }
            let several = sameApp.count > 1
            let place = sameApp.firstIndex { CFEqual($0.element, stop.element) } ?? 0
            let shortTitle = stop.title.components(separatedBy: " — ").first ?? stop.title
            return .init(id: i,
                         icon: stop.appURL.map { AppIconCache.icon(for: $0) },
                         name: several ? "\(stop.appName) · \(shortTitle)" : stop.appName,
                         badge: several ? place + 1 : nil)
        }
    }

    func hide() {
        hideWork?.cancel()
        model.isVisible = false
        panel.orderOut(nil)
    }

    private func fadeOut() {
        withAnimation(.easeIn(duration: 0.25)) { model.isVisible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.model.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }
}

#if DEBUG
extension TransitStripController {
    /// `-transitRender <folder>`: writes pictures of the icon strip (sample apps, two Safari
    /// windows) and of the ring with Transit selected, for checking without a live screen.
    static func renderSamples(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let apps: [(String, String)] = [("Safari", "/Applications/Safari.app"),
                                        ("Terminal", "/System/Applications/Utilities/Terminal.app"),
                                        ("Safari", "/Applications/Safari.app"),
                                        ("Notes", "/System/Applications/Notes.app"),
                                        ("Mail", "/System/Applications/Mail.app")]
        let names = ["Safari · Docs", "Terminal", "Safari · GitHub", "Notes", "Mail"]
        let badges: [Int?] = [1, nil, 2, nil, nil]
        let model = TransitStripModel()
        model.items = apps.enumerated().map { i, app in
            .init(id: i, icon: AppIconCache.icon(for: URL(fileURLWithPath: app.1)), name: names[i], badge: badges[i])
        }
        model.isVisible = true
        for position in [0.0, 2.0] {
            model.position = position
            let view = TransitStripView(model: model).padding(30).background(Color(red: 0.33, green: 0.4, blue: 0.48))
            write(view, to: folder.appendingPathComponent("strip-\(Int(position)).png"))
        }
        let state = AppState()
        state.isPresented = true
        state.selected = .transit
        let ring = RadialMenuView(state: state).background(Color(red: 0.33, green: 0.4, blue: 0.48))
        write(ring, to: folder.appendingPathComponent("ring-transit.png"))

        let service = TransitService(shortcuts: ShortcutManager())
        service.loadPreview()
        for dark in [false, true] {
            let menu = TransitMenuView(transit: service, close: {})
                .frame(width: TransitMenuView.width)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            write(menu, to: folder.appendingPathComponent("menu-\(dark ? "dark" : "light").png"))
        }

    }

    private static func write(_ view: some View, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            NSLog("[Orbit] render failed: %@", url.lastPathComponent); return
        }
        try? png.write(to: url)
    }
}
#endif
