import AppKit
import SwiftUI

/// The Focus card in Orbit's panel: icon, title, what it's doing and a switch. When on, its
/// settings open below: the windows that stay sharp, the mode, the look and a timed session.
struct FocusSection: View {
    @ObservedObject var focus: FocusService
    @State private var hovered: CGWindowID?
    @State private var rowHover = false

    private static let columns = 4
    private static let maxTiles = 8

    var body: some View {
        VStack(spacing: 8) {
            header
            if focus.isOn {
                VStack(spacing: 8) {
                    windowsCard
                    if let layout = focus.layout {
                        layoutRow(layout)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                    modeRow
                    lookCard
                    sessionRow
                    Text("Click a blurred window to bring it forward sharp")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                }
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                                                    .combined(with: .offset(y: -8)),
                                        removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .top))))
            }
        }
    }

    private func toggle() {
        withAnimation(Glass.spring) { focus.toggle() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 11) {
            GlyphTile(symbol: "circle.lefthalf.filled", tint: Color(red: 0.45, green: 0.35, blue: 0.95), on: focus.isOn)
            VStack(alignment: .leading, spacing: 1) {
                Text("Focus").font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 6)
            GlassToggle(isOn: focus.isOn, action: toggle)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .glass(20, lit: rowHover)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { rowHover = h } }
        .onTapGesture { Glass.tap(.levelChange); toggle() }
    }

    private var subtitle: String {
        guard focus.isOn else { return "Blur everything but the window you're in" }
        if focus.windows.isEmpty { return "No windows to pick yet" }
        if !focus.isBlurring { return "Pick windows below to keep sharp" }
        if focus.isTiming { return "\(focus.mode.title) · \(OrbitIconView.clock(focus.remaining)) left" }
        return "\(focus.mode.title) · everything else is quiet"
    }

    // MARK: Windows

    /// The front-most windows, plus any picked one further back, in front-to-back order.
    private var tiles: [FocusService.Window] {
        var shown = Array(focus.windows.prefix(Self.maxTiles))
        for id in focus.picked where !shown.contains(where: { $0.id == id }) {
            if let w = focus.windows.first(where: { $0.id == id }) { shown.append(w) }
        }
        return shown
    }

    private var windowsCard: some View {
        let picked = focus.picked.filter { id in focus.windows.contains { $0.id == id } }
        let list = tiles
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Windows").font(.system(size: 12.5, weight: .semibold))
                    Text(list.isEmpty ? "None on screen. Open one, or bring back one you minimised or hid."
                         : picked.isEmpty ? "Pick the windows to keep sharp · nothing is blurred yet"
                         : "\(picked.count) picked · these stay sharp, plus the one you're in")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
                Spacer()
                Button {
                    Glass.tap()
                    withAnimation(Glass.spring) { focus.clearPicks() }
                } label: {
                    Text("Clear").font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10).frame(height: 22)
                        .glassCapsule()
                }
                .buttonStyle(GlassPress(scale: 0.92))
                .opacity(picked.isEmpty ? 0 : 1)
                .scaleEffect(picked.isEmpty ? 0.8 : 1)
                .disabled(picked.isEmpty)
                .animation(Glass.spring, value: picked.isEmpty)
            }
            if !list.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: Self.columns), spacing: 8) {
                    ForEach(list) { w in tile(w, in: list) }
                }
            }
        }
        .padding(12)
        .glass(20)
    }

    private func tile(_ w: FocusService.Window, in list: [FocusService.Window]) -> some View {
        let number = focus.picked.firstIndex(of: w.id).map { $0 + 1 }
        let isFront = focus.frontID == w.id
        let sameApp = list.filter { $0.pid == w.pid }
        let name = sameApp.count > 1 ? "\(w.appName) \((sameApp.firstIndex(of: w) ?? 0) + 1)" : w.appName
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Button {
            Glass.tap(.alignment)
            withAnimation(Glass.spring) { focus.togglePick(w.id) }
        } label: {
            VStack(spacing: 4) {
                if let url = w.appURL {
                    Image(nsImage: AppIconCache.icon(for: url)).resizable().frame(width: 26, height: 26)
                } else {
                    Image(systemName: "macwindow").font(.system(size: 16)).frame(width: 26, height: 26)
                }
                Text(name).font(.system(size: 9.5, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(number != nil ? Color.accentColor : Color.primary)
            }
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .glass(13, lit: number != nil || hovered == w.id)
            .overlay {
                if number != nil {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                } else if isFront {
                    shape.strokeBorder(Color.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                }
            }
            .overlay(alignment: .topTrailing) {
                if let number {
                    Text("\(number)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(Color.accentColor))
                        .offset(x: -4, y: 4)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(GlassPress(scale: 0.93))
        .onHover { h in withAnimation(Glass.snappy) { hovered = h ? w.id : (hovered == w.id ? nil : hovered) } }
        .help(w.title.isEmpty ? w.appName : "\(w.appName) — \(w.title)")
    }

    // MARK: Layout

    /// With two or more windows picked: how they share the screen, as small pictures to tap.
    private func layoutRow(_ current: FocusLayout) -> some View {
        let count = focus.livePicks.count
        return HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 13, weight: .semibold)).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Layout").font(.system(size: 12.5, weight: .medium))
                Text(current.title).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                ForEach(FocusLayout.options(for: count)) { option in
                    let on = option == current
                    Button {
                        Glass.tap(.alignment)
                        withAnimation(Glass.spring) { focus.setLayout(option) }
                    } label: {
                        LayoutPicture(layout: option, count: count, on: on)
                            .frame(width: 34, height: 24)
                            .padding(5)
                            .background {
                                if on { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.clear).glass(10, lit: true) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPress(scale: 0.9))
                    .help(option.title)
                }
            }
            .padding(2)
            .well(12)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glass(22)
        .animation(Glass.spring, value: current)
    }

    // MARK: Mode

    private var modeRow: some View {
        Button { popModeMenu() } label: {
            HStack(spacing: 10) {
                Image(systemName: modeSymbol(focus.mode))
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 22)
                    .contentTransition(.symbolEffect(.replace))
                Text("Mode").font(.system(size: 12.5, weight: .medium))
                Spacer()
                Text(focus.mode.title).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassCapsule()
            .contentShape(Capsule())
        }
        .buttonStyle(GlassPress(scale: 0.98))
    }

    private func modeSymbol(_ m: FocusService.Mode) -> String {
        switch m {
        case .soft: "circle.dotted"
        case .deep: "circle.fill"
        case .dark: "moon.fill"
        }
    }

    private func popModeMenu() {
        let menu = NSMenu()
        for m in FocusService.Mode.allCases {
            let item = ClosureMenuItem(title: m.title, keyEquivalent: "") { [focus] in
                Glass.tap(.alignment)
                withAnimation(Glass.spring) { focus.mode = m }
            }
            item.state = focus.mode == m ? .on : .off
            item.image = NSImage(systemSymbolName: modeSymbol(m), accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: Look

    private var lookCard: some View {
        VStack(spacing: 12) {
            slider("drop.fill", "Blur", value: $focus.blur, in: 0...30)
            slider("moon.fill", "Dim", value: $focus.dim, in: 0...0.8)
            slider("aqi.medium", "Grain", value: $focus.grain, in: 0...1)
            HStack(spacing: 10) {
                Circle()
                    .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                    .frame(width: 15, height: 15)
                    .frame(width: 22)
                Text("Tint").font(.system(size: 12.5, weight: .medium)).frame(width: 42, alignment: .leading)
                HStack(spacing: 9) {
                    ForEach(FocusService.Tint.allCases) { t in
                        Button {
                            Glass.tap(.alignment)
                            withAnimation(Glass.spring) { focus.tint = t }
                        } label: { swatch(t) }
                        .buttonStyle(GlassPress(scale: 0.85))
                        .help(t.rawValue.capitalized)
                    }
                }
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .glass(22)
    }

    private func slider(_ symbol: String, _ label: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.primary).frame(width: 22)
            Text(label).font(.system(size: 12.5, weight: .medium)).frame(width: 42, alignment: .leading)
            GlassSlider(value: value, range: range)
        }
    }

    private func swatch(_ t: FocusService.Tint) -> some View {
        let on = focus.tint == t
        return ZStack {
            if let c = t.color {
                Circle().fill(Color(nsColor: c.withAlphaComponent(1)))
            } else {
                Circle().fill(Color.white)
                Rectangle().fill(Color.red.opacity(0.8)).frame(width: 1.5, height: 22).rotationEffect(.degrees(45))
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
        .padding(3)
        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2).opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.7))
        .animation(Glass.spring, value: on)
    }

    // MARK: Session

    private var sessionRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "timer").font(.system(size: 14, weight: .semibold)).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Session").font(.system(size: 12.5, weight: .medium))
                Text(focus.isTiming ? "\(OrbitIconView.clock(focus.remaining)) left" : "Ring on the icon")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            GlassChips(options: [(0, "Off"), (25, "25m"), (50, "50m")],
                       selected: focus.isTiming ? focus.sessionMinutes : 0) { m in
                withAnimation(Glass.spring) {
                    if m == 0 { focus.stopSession() } else { focus.startSession(minutes: m) }
                }
            }
            .frame(width: 138)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 50)
        .glassCapsule()
    }
}

// MARK: The Orbit icon

/// How near the pointer is to the Orbit icon (0 far … 1 on it) and which way it leans.
final class OrbitIconModel: ObservableObject {
    @Published var near: CGFloat = 0
    @Published var lean: CGFloat = 0
    /// Counts up each time a copy lands in the icon, which swells for a moment.
    @Published var gulps = 0
}

/// Lets clicks fall through to the status item button underneath.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Orbit's menu bar icon: it leans toward the pointer, swells and glows as the pointer comes near.
/// During a Focus session a ring fills around it and the time left shows beside it.
struct OrbitIconView: View {
    @ObservedObject var model: OrbitIconModel
    @ObservedObject var focus: FocusService

    static let iconWidth: CGFloat = 30
    static let timerWidth: CGFloat = 44

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 22, height: 22)
                    .blur(radius: 6)
                    .opacity(0.7 * model.near + (focus.isOn ? 0.15 : 0))
                if focus.isTiming {
                    Circle().stroke(Color.primary.opacity(0.2), lineWidth: 1.6).frame(width: 20, height: 20)
                    Circle()
                        .trim(from: 0, to: focus.progress)
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 20, height: 20)
                        .animation(.linear(duration: 1), value: focus.progress)
                }
                Image(systemName: "circle.hexagongrid.circle")
                    .font(.system(size: focus.isTiming ? 12 : 15, weight: .regular))
                    .foregroundStyle(.primary)
            }
            .frame(width: 22, height: 22)
            .scaleEffect(1 + 0.16 * model.near)
            .offset(x: model.lean)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: model.near)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: model.lean)
            .keyframeAnimator(initialValue: 1.0, trigger: model.gulps) { icon, scale in
                icon.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(1.35, duration: 0.14)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy)
            }

            if focus.isTiming {
                Text(Self.clock(focus.remaining))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

#if DEBUG
extension FocusService {
    /// Sample windows for pictures of the menu.
    func loadPreview(on: Bool) {
        let apps: [(String, String, String)] = [
            ("Safari", "/Applications/Safari.app", "orbit.app — Docs"),
            ("Notes", "/System/Applications/Notes.app", "Ideas"),
            ("Terminal", "/System/Applications/Utilities/Terminal.app", "~/orbit — zsh"),
            ("Safari", "/Applications/Safari.app", "GitHub"),
            ("Mail", "/System/Applications/Mail.app", "Inbox"),
        ]
        setPreview(windows: apps.enumerated().map { i, a in
            Window(id: CGWindowID(100 + i), pid: a.0 == "Safari" ? 1 : pid_t(2 + i), appName: a.0, title: a.2,
                   bounds: CGRect(x: 0, y: 0, width: 800, height: 600), appURL: URL(fileURLWithPath: a.1))
        }, picked: on ? [101, 100] : [], isOn: on)
    }

    /// `-focusRender <folder>`: pictures of the Focus part of Orbit's menu, the ring and the icon.
    static func renderSamples(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for on in [false, true] {
            for dark in [false, true] {
                let focus = FocusService()
                focus.loadPreview(on: on)
                if on { focus.previewSession(minutes: 25, left: 23 * 60 + 29) }
                let transit = TransitService(shortcuts: ShortcutManager())
                if on { transit.loadPreview() }
                let clips = ClipStore(pasteboard: .withUniqueName(), folder: folder)
                clips.loadPreview(ClipStore.samples)
                let model = OrbitPanelModel()
                model.shown = true
                let view = OrbitPanelView(model: model, clips: clips, transit: transit, focus: focus, actions: .init(
                    close: {}, clips: {}, openRing: {}, settings: {}, welcome: {}, updates: {}, quit: {}), scrolls: false)
                    .padding(30)
                    .background(LinearGradient(colors: dark ? [Color(white: 0.12), Color(white: 0.2)]
                                                            : [Color(red: 0.86, green: 0.88, blue: 0.92), Color(red: 0.95, green: 0.95, blue: 0.97)],
                                               startPoint: .top, endPoint: .bottom))
                    .environment(\.colorScheme, dark ? .dark : .light)
                write(view, to: folder.appendingPathComponent("panel-\(on ? "on" : "off")-\(dark ? "dark" : "light").png"))
            }
        }
        let ringState = AppState()
        ringState.isPresented = true
        ringState.selected = .focus
        write(RadialMenuView(state: ringState).background(Color(red: 0.33, green: 0.4, blue: 0.48)),
              to: folder.appendingPathComponent("ring-focus.png"))
        ringState.selected = .clips
        write(RadialMenuView(state: ringState).background(Color(red: 0.33, green: 0.4, blue: 0.48)),
              to: folder.appendingPathComponent("ring-clips.png"))
        for (name, near, timing) in [("icon-rest", 0.0, false), ("icon-near", 1.0, false), ("icon-session", 0.4, true)] {
            let focus = FocusService()
            focus.loadPreview(on: timing)
            if timing { focus.previewSession(minutes: 25, left: 15 * 60) }
            let model = OrbitIconModel()
            model.near = near
            model.lean = near * 2
            let view = OrbitIconView(model: model, focus: focus)
                .frame(width: OrbitIconView.iconWidth + (timing ? OrbitIconView.timerWidth : 0), height: 24)
                .padding(8)
                .background(Color(white: 0.9))
            write(view, to: folder.appendingPathComponent("\(name).png"))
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

/// A tiny picture of a layout: the screen with each window's place, numbered by pick order.
struct LayoutPicture: View {
    let layout: FocusLayout
    let count: Int
    let on: Bool

    var body: some View {
        GeometryReader { geo in
            ForEach(Array(layout.units(count: count).enumerated()), id: \.offset) { i, u in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(on ? Color.accentColor.opacity(i == 0 ? 1 : 0.55) : Color.primary.opacity(i == 0 ? 0.45 : 0.25))
                    .frame(width: u.width * geo.size.width - 2, height: u.height * geo.size.height - 2)
                    .position(x: u.midX * geo.size.width, y: u.midY * geo.size.height)
            }
        }
    }
}
