import AppKit
import SwiftUI

/// Orbit's menu bar icon and menu. Transit sits on top as custom pieces (a header with a switch,
/// line buttons and a row of app tiles); the usual items (Open Orbit, Settings, Updates, Quit)
/// follow as normal menu items. The menu is rebuilt each time it opens.
@MainActor
final class OrbitMenu: NSObject, NSMenuDelegate {
    private let controller: RadialMenuController
    private let onboarding: OnboardingWindowController
    private let shortcuts: ShortcutManager
    private let updates: Updates
    private let transit: TransitService
    private var item: NSStatusItem?
    private let menu = NSMenu()

    init(controller: RadialMenuController, onboarding: OnboardingWindowController, shortcuts: ShortcutManager,
         updates: Updates, transit: TransitService) {
        self.controller = controller
        self.onboarding = onboarding
        self.shortcuts = shortcuts
        self.updates = updates
        self.transit = transit
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "circle.hexagongrid.circle", accessibilityDescription: "Orbit")
        image?.isTemplate = true
        item.button?.image = image
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(viewItem(TransitMenuView(transit: transit, close: { [weak menu] in menu?.cancelTracking() })))
        if transit.isOn {
            menu.addItem(addAppItem())
            if transit.currentLine > 0 {
                menu.addItem(action("Close Line \(transit.currentLine + 1)") { [transit] in transit.deleteLine(transit.currentLine) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(action("Open Orbit  (\(shortcuts.combo.displayString))") { [controller] in controller.toggle() })
        menu.addItem(.separator())
        menu.addItem(action("Settings…", key: ",") { [controller] in controller.showSettings() })
        menu.addItem(action("Show Welcome…") { [onboarding] in onboarding.show() })
        let check = action("Check for Updates…") { [updates] in updates.checkNow() }
        check.isEnabled = updates.canCheck
        menu.addItem(check)
        menu.addItem(.separator())
        menu.addItem(action("Quit Orbit", key: "q") { NSApp.terminate(nil) })
    }

    // MARK: Items

    private func viewItem(_ view: some View) -> NSMenuItem {
        let host = NSHostingView(rootView: view.frame(width: TransitMenuView.width))
        host.frame.size = host.fittingSize
        let item = NSMenuItem()
        item.view = host
        return item
    }

    private func addAppItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Add App", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: nil)
        let sub = NSMenu()
        if transit.addable.isEmpty {
            let none = NSMenuItem(title: "Every open window is in a line", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for stop in transit.addable {
            let title = stop.title == stop.appName ? stop.appName : "\(stop.appName) · \(stop.title)"
            let add = action(title) { [transit] in transit.add(stop) }
            if let url = stop.appURL { add.image = Self.small(AppIconCache.icon(for: url)) }
            sub.addItem(add)
        }
        item.submenu = sub
        return item
    }

    private func action(_ title: String, key: String = "", _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, keyEquivalent: key, run: run)
        item.isEnabled = true
        return item
    }

    private static func small(_ icon: NSImage) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
    }
}

/// A menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, keyEquivalent: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { MainActor.assumeIsolated { run() } }
}

/// The Transit part at the top of Orbit's menu, after the Lanes-style reference: title, what
/// it's doing and an on/off switch; then the lines as buttons with their window counts and
/// + New; then the apps in this line as tiles in swipe order (click to go there, drag to reorder,
/// × to take out).
struct TransitMenuView: View {
    @ObservedObject var transit: TransitService
    let close: () -> Void
    @State private var hovered: Int?
    /// While a tile is being dragged: which one, where the pointer is, and the order so far.
    @State private var dragged: UInt?
    @State private var dragPoint: CGPoint = .zero
    @State private var dragOrder: [UInt]?

    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if transit.isOn {
                lines
                tiles
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var line: TransitService.Line {
        transit.lines.indices.contains(transit.currentLine) ? transit.lines[transit.currentLine] : TransitService.Line()
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Transit").font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { transit.isOn }, set: { _ in transit.toggle(); close() }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private var subtitle: String {
        guard transit.isOn else { return "Every window full screen, in one line" }
        let count = line.stops.count
        return "Line \(transit.currentLine + 1) · \(count) window\(count == 1 ? "" : "s") · swipe or ⌥S"
    }

    // MARK: Lines

    private var lines: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Lines").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(transit.lines.indices, id: \.self) { l in
                    let current = l == transit.currentLine
                    let count = transit.lines[l].stops.count
                    Button { transit.switchLine(to: l); close() } label: {
                        VStack(spacing: 0) {
                            Text("\(l + 1)").font(.system(size: 15, weight: .semibold))
                            Text("\(count) window\(count == 1 ? "" : "s")").font(.system(size: 10))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .foregroundStyle(current ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(current ? Color.accentColor : Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                if transit.lines.count < TransitService.maxLines {
                    Button { transit.newLine(); close() } label: {
                        VStack(spacing: 0) {
                            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                            Text("New").font(.system(size: 10))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: App tiles

    private static let columns = 4
    private static let spacing: CGFloat = 6
    private static let tileHeight: CGFloat = 44
    private static var tileWidth: CGFloat {
        (width - 28 - spacing * CGFloat(columns - 1)) / CGFloat(columns)
    }

    /// Where slot `i` sits (its centre), four per row in swipe order.
    private static func center(of i: Int) -> CGPoint {
        CGPoint(x: CGFloat(i % columns) * (tileWidth + spacing) + tileWidth / 2,
                y: CGFloat(i / columns) * (tileHeight + spacing) + tileHeight / 2)
    }

    /// The slot nearest to a point, among `count` slots.
    private static func slot(at p: CGPoint, count: Int) -> Int {
        let col = min(max(Int(p.x / (tileWidth + spacing)), 0), columns - 1)
        let row = max(Int(p.y / (tileHeight + spacing)), 0)
        return min(row * columns + col, count - 1)
    }

    private var tiles: some View {
        let items = TransitStripController.items(for: line.stops)
        // Each tile is known by its window, not its place, so a reorder moves tiles instead of
        // swapping what they show.
        let keys = line.stops.map { UInt(CFHash($0.element)) }
        let order = dragOrder ?? keys
        let rows = (items.count + Self.columns - 1) / Self.columns
        return Group {
            if items.isEmpty {
                Text("No apps in this line yet. Use Add App below.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                // Four per row, in swipe order. Drag a tile to change the order.
                ZStack(alignment: .topLeading) {
                    ForEach(Array(zip(keys, items)), id: \.0) { key, item in
                        let slot = order.firstIndex(of: key) ?? item.id
                        let lifted = dragged == key
                        tile(item, isCurrent: item.id == line.index, lifted: lifted)
                            .frame(width: Self.tileWidth, height: Self.tileHeight)
                            .position(lifted ? dragPoint : Self.center(of: slot))
                            .zIndex(lifted ? 1 : 0)
                            .gesture(reorder(key, item, keys: keys))
                    }
                }
                .frame(width: Self.width - 28,
                       height: CGFloat(rows) * Self.tileHeight + CGFloat(rows - 1) * Self.spacing,
                       alignment: .topLeading)
                .coordinateSpace(name: "tiles")
            }
        }
    }

    private static let settle = Animation.spring(response: 0.28, dampingFraction: 0.86)

    /// Press and drag a tile to move it; a press without moving goes to that app. The dragged
    /// tile follows the pointer exactly; only the others animate out of its way.
    private func reorder(_ key: UInt, _ item: TransitStripModel.Item, keys: [UInt]) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("tiles"))
            .onChanged { g in
                let moved = hypot(g.translation.width, g.translation.height)
                guard dragged == key || moved > 4 else { return }
                var noAnimation = Transaction()
                noAnimation.disablesAnimations = true
                withTransaction(noAnimation) {
                    if dragged == nil { dragged = key; dragOrder = keys; hovered = nil }
                    dragPoint = g.location
                }
                let target = Self.slot(at: g.location, count: keys.count)
                if var order = dragOrder, let from = order.firstIndex(of: key), from != target {
                    order.remove(at: from)
                    order.insert(key, at: target)
                    withAnimation(Self.settle) { dragOrder = order }
                }
            }
            .onEnded { _ in
                guard dragged == key else {
                    transit.jump(to: item.id)
                    close()
                    return
                }
                // Drop: the line takes the new order and the tile glides into its slot.
                let to = dragOrder?.firstIndex(of: key) ?? item.id
                withAnimation(Self.settle) {
                    if to != item.id { transit.move(from: item.id, to: to) }
                    dragged = nil
                    dragOrder = nil
                }
            }
    }

    private func tile(_ item: TransitStripModel.Item, isCurrent: Bool, lifted: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(isCurrent ? 0.12 : 0.07))
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)).opacity(lifted ? 1 : 0))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isCurrent ? 2 : 1))
                .overlay {
                    if let icon = item.icon { Image(nsImage: icon).resizable().frame(width: 26, height: 26) }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8))
            if let badge = item.badge {
                Text("\(badge)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Color.accentColor))
                    .offset(x: -4, y: 4)
                    .allowsHitTesting(false)
            }
            if hovered == item.id && dragged == nil {
                Button { transit.remove(at: item.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
                }
                .buttonStyle(.plain)
                .help("Take out of the line (the window stays open)")
                .offset(x: 4, y: -4)
            }
        }
        .scaleEffect(lifted ? 1.08 : 1)
        .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 6, y: 3)
        .help(item.name)
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
    }
}
