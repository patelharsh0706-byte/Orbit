import SwiftUI

/// Plays a short script on a welcome card: a still while stopped, then one beat after another in a loop.
struct ScriptedDemo<Beat: Equatable, Content: View>: View {
    let poster: Beat
    let beats: [(beat: Beat, hold: Double)]
    let isPlaying: Bool
    @ViewBuilder let content: (Beat, CGSize) -> Content

    @State private var beat: Beat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                content(beat ?? poster, geometry.size)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: beat)
        .accessibilityHidden(true)
        .task(id: isPlaying && !reduceMotion) {
            guard isPlaying, !reduceMotion else {
                beat = nil
                return
            }
            while !Task.isCancelled {
                for step in beats {
                    beat = step.beat
                    try? await Task.sleep(for: .seconds(step.hold))
                    if Task.isCancelled { return }
                }
            }
        }
    }
}

// MARK: - Pieces both pages use

private enum Mock {
    static let blue = Color(red: 0.33, green: 0.52, blue: 0.90)
    static let orange = Color(red: 0.95, green: 0.60, blue: 0.36)
    static let green = Color(red: 0.36, green: 0.72, blue: 0.58)
    static let purple = Color(red: 0.66, green: 0.50, blue: 0.88)

    static var wallpaper: some View {
        LinearGradient(colors: [Color(red: 0.15, green: 0.17, blue: 0.30), Color(red: 0.09, green: 0.24, blue: 0.28)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The menu bar, with Orbit's icon at the right.
    static func menuBar(width: CGFloat, glowing: Bool) -> some View {
        HStack {
            Spacer()
            Image(systemName: "circle.hexagongrid.circle")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(glowing ? OnboardingOptions.accent : .white)
                .scaleEffect(glowing ? 1.25 : 1)
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: 13)
        .background(.black.opacity(0.35))
    }

    static func window(_ symbol: String, _ tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return VStack(spacing: 0) {
            titleBar
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(shape.fill(tint))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }

    static var titleBar: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { _ in Circle().fill(.white.opacity(0.6)).frame(width: 3.5, height: 3.5) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .frame(height: 10)
        .background(.black.opacity(0.18))
    }

    static func pointer(at point: CGPoint, pressed: Bool) -> some View {
        Image(systemName: "cursorarrow")
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 1.5)
            .scaleEffect(pressed ? 0.8 : 1, anchor: .topLeading)
            .offset(x: point.x, y: point.y)
    }

    static func keycaps(_ keys: [String], down: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.black.opacity(0.8))
                    .padding(.horizontal, 7)
                    .frame(minWidth: 26, minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(down ? OnboardingOptions.accent : .white.opacity(0.92)))
                    .shadow(color: .black.opacity(0.35), radius: down ? 1 : 3, y: down ? 0 : 2)
                    .scaleEffect(down ? 0.92 : 1)
            }
        }
    }

    static func glass(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(Color(white: 0.16).opacity(0.96))
            .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
    }
}

// MARK: - Focus

/// The Focus cards: turn it on in Orbit's menu, pick windows, turn it off again.
struct FocusDemo: View {
    let demo: Demo
    let isPlaying: Bool

    struct Beat: Equatable {
        var isOn = false
        var picked: [Int] = []
        var menu = false
        /// What the pointer is on in Orbit's menu.
        var target: Target?
        var pressed = false
    }
    enum Target: Equatable { case toggle, tile(Int) }

    private static let apps: [(symbol: String, tint: Color)] = [
        ("safari", Mock.blue), ("music.note", Mock.orange), ("note.text", Mock.green), ("calendar", Mock.purple),
    ]
    /// Where the windows are before Focus, and after it's turned off, as fractions of the desktop.
    private static let scattered = [
        CGRect(x: 0.04, y: 0.08, width: 0.44, height: 0.54), CGRect(x: 0.50, y: 0.10, width: 0.42, height: 0.48),
        CGRect(x: 0.20, y: 0.36, width: 0.42, height: 0.56), CGRect(x: 0.58, y: 0.46, width: 0.38, height: 0.48),
    ]
    private static let sides = [
        CGRect(x: 0.14, y: 0.22, width: 0.35, height: 0.58), CGRect(x: 0.51, y: 0.22, width: 0.35, height: 0.58),
    ]

    var body: some View {
        ScriptedDemo(poster: Self.poster(demo), beats: Self.beats(demo), isPlaying: isPlaying) { beat, size in
            desktop(beat, in: size)
            Mock.menuBar(width: size.width, glowing: beat.menu)
            if beat.menu {
                menu(beat)
                    .offset(x: size.width - Self.menuWidth - 8, y: 17)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
            }
        }
    }

    static func poster(_ demo: Demo) -> Beat {
        switch demo {
        case .focusOn: Beat(isOn: true, menu: true, target: .toggle)
        case .focusPick: Beat(isOn: true, picked: [0, 2])
        default: Beat(menu: true, target: .toggle)
        }
    }

    static func beats(_ demo: Demo) -> [(beat: Beat, hold: Double)] {
        switch demo {
        case .focusOn:
            return [
                (Beat(), 0.7),
                (Beat(menu: true), 0.6),
                (Beat(menu: true, target: .toggle), 0.7),
                (Beat(isOn: true, menu: true, target: .toggle, pressed: true), 0.18),
                (Beat(isOn: true, menu: true, target: .toggle), 1.6),
            ]
        case .focusPick:
            return [
                (Beat(isOn: true, menu: true), 0.7),
                (Beat(isOn: true, menu: true, target: .tile(0)), 0.6),
                (Beat(isOn: true, picked: [0], menu: true, target: .tile(0), pressed: true), 0.18),
                (Beat(isOn: true, picked: [0], menu: true, target: .tile(0)), 0.8),
                (Beat(isOn: true, picked: [0], menu: true, target: .tile(2)), 0.6),
                (Beat(isOn: true, picked: [0, 2], menu: true, target: .tile(2), pressed: true), 0.18),
                (Beat(isOn: true, picked: [0, 2], menu: true, target: .tile(2)), 0.7),
                (Beat(isOn: true, picked: [0, 2]), 2.0),
            ]
        default:
            return [
                (Beat(isOn: true, picked: [0, 2]), 1.0),
                (Beat(isOn: true, picked: [0, 2], menu: true), 0.6),
                (Beat(isOn: true, picked: [0, 2], menu: true, target: .toggle), 0.7),
                (Beat(menu: true, target: .toggle, pressed: true), 0.18),
                (Beat(menu: true, target: .toggle), 0.8),
                (Beat(), 1.4),
            ]
        }
    }

    private func desktop(_ beat: Beat, in size: CGSize) -> some View {
        let blurring = !beat.picked.isEmpty
        return ZStack(alignment: .topLeading) {
            Mock.wallpaper
            ForEach(Self.apps.indices, id: \.self) { i in
                let place = beat.picked.firstIndex(of: i)
                let unit = place.flatMap { beat.picked.count > 1 ? Self.sides[$0] : nil } ?? Self.scattered[i]
                let quiet = blurring && place == nil
                Mock.window(Self.apps[i].symbol, Self.apps[i].tint)
                    .frame(width: unit.width * size.width, height: unit.height * (size.height - 13))
                    .blur(radius: quiet ? 5 : 0)
                    .brightness(quiet ? -0.22 : 0)
                    .saturation(quiet ? 0.6 : 1)
                    .offset(x: unit.minX * size.width, y: 13 + unit.minY * (size.height - 13))
                    .zIndex(place == nil ? 0 : 1)
            }
        }
    }

    private static let menuWidth: CGFloat = 140

    /// Orbit's menu, small: the Focus switch and, once it's on, the windows to pick.
    private func menu(_ beat: Beat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(beat.isOn ? Color(red: 0.45, green: 0.35, blue: 0.95) : .white.opacity(0.14))
                    .overlay(Image(systemName: "circle.lefthalf.filled").font(.system(size: 9, weight: .semibold)))
                    .frame(width: 18, height: 18)
                Text("Focus").font(.system(size: 10, weight: .semibold))
                Spacer(minLength: 0)
                Capsule()
                    .fill(beat.isOn ? OnboardingOptions.accent : .white.opacity(0.2))
                    .frame(width: 24, height: 14)
                    .overlay(Circle().fill(.white).frame(width: 11).offset(x: beat.isOn ? 5 : -5))
                    .overlay(alignment: .center) { pointer(beat, on: .toggle) }
            }
            if beat.isOn {
                HStack(spacing: 5) {
                    ForEach(Self.apps.indices, id: \.self) { i in tile(i, beat) }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(9)
        .frame(width: Self.menuWidth)
        .background(Mock.glass(10))
    }

    private func tile(_ i: Int, _ beat: Beat) -> some View {
        let number = beat.picked.firstIndex(of: i).map { $0 + 1 }
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return shape
            .fill(.white.opacity(number == nil ? 0.1 : 0.2))
            .overlay(shape.strokeBorder(number == nil ? .white.opacity(0.15) : OnboardingOptions.accent, lineWidth: number == nil ? 0.5 : 1.5))
            .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Self.apps[i].tint).frame(width: 15, height: 15)
                .overlay(Image(systemName: Self.apps[i].symbol).font(.system(size: 8, weight: .bold))))
            .overlay(alignment: .topTrailing) {
                if let number {
                    Text("\(number)").font(.system(size: 7, weight: .bold)).foregroundStyle(.black.opacity(0.85))
                        .frame(width: 11, height: 11)
                        .background(Circle().fill(OnboardingOptions.accent))
                        .offset(x: 3, y: -3)
                }
            }
            .frame(height: 27)
            .overlay { pointer(beat, on: .tile(i)) }
    }

    @ViewBuilder private func pointer(_ beat: Beat, on target: Target) -> some View {
        if beat.target == target { Mock.pointer(at: CGPoint(x: 5, y: 8), pressed: beat.pressed) }
    }
}

// MARK: - Clips

/// The Clips cards: copy as usual, open the panel with its shortcut, click a clip to paste it.
struct ClipsDemo: View {
    let demo: Demo
    let isPlaying: Bool
    /// The keys that open the panel, as set in Settings; nil when they don't work.
    let shortcut: KeyCombo?

    struct Beat: Equatable {
        var selected = false
        var keys: Keys?
        var keyDown = false
        /// Where the copy is on its way to Orbit's icon: 0 leaves the text, 1 has arrived.
        var flight: CGFloat?
        var panel = false
        var pointerOn: Int?
        var pressed = false
        var pasted = false
    }
    enum Keys { case copy, open }

    private static let panelWidth: CGFloat = 104
    private static let clips: [(symbol: String, tint: Color)] = [
        ("text.alignleft", Mock.blue), ("photo", Mock.orange), ("link", Mock.green),
    ]

    var body: some View {
        ScriptedDemo(poster: Self.poster(demo), beats: Self.beats(demo), isPlaying: isPlaying) { beat, size in
            Mock.wallpaper
            document(beat)
                .frame(width: size.width * 0.52, height: size.height - 33)
                .offset(x: 12, y: 23)
            Mock.menuBar(width: size.width, glowing: beat.flight == 1)
            if let flight = beat.flight, flight < 1 { copy(at: flight, in: size) }
            panel(beat)
                .frame(width: Self.panelWidth, height: size.height - 25)
                .offset(x: beat.panel ? size.width - Self.panelWidth - 6 : size.width + 12, y: 19)
            if let keys = beat.keys == .copy ? ["⌘", "C"] : beat.keys == .open ? shortcut?.keys : nil {
                Mock.keycaps(keys, down: beat.keyDown)
                    .frame(width: size.width * 0.52)
                    .offset(x: 12, y: size.height - 42)
                    .transition(.opacity)
            }
        }
    }

    static func poster(_ demo: Demo) -> Beat {
        switch demo {
        case .clipsCopy: Beat(selected: true, keys: .copy, flight: 0.55)
        case .clipsOpen: Beat(keys: .open, panel: true)
        default: Beat(panel: true, pointerOn: 1)
        }
    }

    static func beats(_ demo: Demo) -> [(beat: Beat, hold: Double)] {
        switch demo {
        case .clipsCopy:
            return [
                (Beat(), 0.6),
                (Beat(selected: true), 0.6),
                (Beat(selected: true, keys: .copy), 0.5),
                (Beat(selected: true, keys: .copy, keyDown: true, flight: 0), 0.2),
                (Beat(selected: true, keys: .copy, flight: 0.97), 0.4),
                (Beat(selected: true, flight: 1), 0.5),
                (Beat(selected: true), 1.0),
            ]
        case .clipsOpen:
            return [
                (Beat(), 0.6),
                (Beat(keys: .open), 0.6),
                (Beat(keys: .open, keyDown: true, panel: true), 0.2),
                (Beat(keys: .open, panel: true), 1.8),
                (Beat(keys: .open, keyDown: true), 0.2),
                (Beat(keys: .open), 0.5),
            ]
        default:
            return [
                (Beat(panel: true), 0.7),
                (Beat(panel: true, pointerOn: 0), 0.5),
                (Beat(panel: true, pointerOn: 1), 0.6),
                (Beat(panel: true, pointerOn: 1, pressed: true), 0.18),
                (Beat(), 0.35),
                (Beat(pasted: true), 1.9),
            ]
        }
    }

    /// A page of text in the app you're in, with the picture once it's pasted.
    private func document(_ beat: Beat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Mock.titleBar.background(Color(white: 0.55))
            VStack(alignment: .leading, spacing: 6) {
                line(0.9)
                line(0.7)
                    .padding(.vertical, 2.5)
                    .background(RoundedRectangle(cornerRadius: 2).fill(OnboardingOptions.accent.opacity(beat.selected ? 0.6 : 0)))
                line(0.8)
                if beat.pasted {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Self.clips[1].tint)
                        .overlay(Image(systemName: Self.clips[1].symbol).font(.system(size: 14)).foregroundStyle(.white))
                        .frame(width: 62, height: 38)
                        .transition(.scale(scale: 0.7, anchor: .topLeading).combined(with: .opacity))
                }
            }
            .padding(10)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(Color(white: 0.93)))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(.black.opacity(0.32)).frame(width: 112 * width, height: 4)
    }

    /// The copy flying from the text to Orbit's icon, as the real one does.
    private func copy(at flight: CGFloat, in size: CGSize) -> some View {
        let start = CGPoint(x: 92, y: 46), end = CGPoint(x: size.width - 26, y: -2)
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color(red: 0.5, green: 0.38, blue: 0.97))
            .overlay(Image(systemName: "text.alignleft").font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
            .frame(width: 20, height: 20)
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .scaleEffect(1 - 0.4 * flight)
            .offset(x: start.x + (end.x - start.x) * flight, y: start.y + (end.y - start.y) * flight)
            .transition(.opacity)
    }

    /// The Clips panel, small: newest first.
    private func panel(_ beat: Beat) -> some View {
        VStack(spacing: 5) {
            Capsule().fill(.white.opacity(0.1)).frame(height: 13)
                .overlay(alignment: .leading) {
                    Text("Search").font(.system(size: 7)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 7)
                }
            ForEach(Self.clips.indices, id: \.self) { i in card(i, beat) }
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Mock.glass(10))
    }

    private func card(_ i: Int, _ beat: Beat) -> some View {
        let clip = Self.clips[i]
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(clip.tint)
                .overlay(Image(systemName: clip.symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(.white))
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(.white.opacity(0.65)).frame(width: 44, height: 3)
                Capsule().fill(.white.opacity(0.3)).frame(width: 30, height: 3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(shape.fill(.white.opacity(beat.pointerOn == i ? 0.2 : 0.08)))
        .overlay(shape.strokeBorder(OnboardingOptions.accent, lineWidth: 1.2).opacity(beat.pointerOn == i ? 1 : 0))
        .scaleEffect(beat.pointerOn == i && beat.pressed ? 0.95 : 1)
        .overlay {
            if beat.pointerOn == i { Mock.pointer(at: CGPoint(x: 22, y: 6), pressed: beat.pressed) }
        }
    }
}

private extension KeyCombo {
    /// The shortcut as separate keys: "⌥V" is ⌥ and V.
    var keys: [String] { modifierSymbols.map(String.init) + [keyLabel] }
}
