import SwiftUI

/// The Transit cards on the welcome screen: a small desktop where every window is full screen,
/// side by side in one line, with the icon strip at the bottom. Each card plays one way to move
/// along the line: a two-finger swipe, ⌥S, or a tile in Orbit's menu.
struct TransitDemo: View {
    let demo: Demo
    let isPlaying: Bool

    @State private var beat: Beat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(demo: Demo, isPlaying: Bool) {
        self.demo = demo
        self.isPlaying = isPlaying
        _beat = State(initialValue: Self.poster(demo))
    }

    /// One moment of a demo.
    struct Beat: Equatable {
        /// Which window is on screen; in between while sliding.
        var position: Double = 0
        /// Where two fingers are on the trackpad, as a fraction of the width from the centre.
        var fingers: CGFloat?
        var keys = false
        var keyDown = false
        var shift = false
        var menu = false
        var pointerTile: Int?
        var pressed = false
    }

    private static let apps: [(symbol: String, tint: Color)] = [
        ("safari", Color(red: 0.33, green: 0.52, blue: 0.90)),
        ("music.note", Color(red: 0.88, green: 0.48, blue: 0.62)),
        ("calendar", Color(red: 0.95, green: 0.60, blue: 0.36)),
        ("note.text", Color(red: 0.36, green: 0.72, blue: 0.58)),
    ]

    static func poster(_ demo: Demo) -> Beat {
        switch demo {
        case .transitSwipe: Beat(position: 0.45, fingers: -0.05)
        case .transitKey: Beat(position: 0, keys: true)
        default: Beat(position: 0, menu: true, pointerTile: 2)
        }
    }

    static func beats(_ demo: Demo) -> [(beat: Beat, hold: Double)] {
        switch demo {
        case .transitSwipe:
            return [
                (Beat(position: 0), 0.6),
                (Beat(position: 0, fingers: 0.16), 0.3),
                (Beat(position: 1, fingers: -0.16), 0.9),
                (Beat(position: 1), 0.4),
                (Beat(position: 1, fingers: 0.16), 0.3),
                (Beat(position: 2, fingers: -0.16), 0.9),
                (Beat(position: 2), 0.4),
                (Beat(position: 2, fingers: -0.16), 0.3),
                (Beat(position: 1, fingers: 0.16), 0.9),
                (Beat(position: 1), 0.3),
            ]
        case .transitKey:
            let press: (Double, Bool) -> [(beat: Beat, hold: Double)] = { to, shift in [
                (Beat(position: to, keys: true, keyDown: true, shift: shift), 0.18),
                (Beat(position: to, keys: true, shift: shift), 0.8),
            ] }
            return [(Beat(position: 0, keys: true), 0.6)]
                + press(1, false) + press(2, false) + [(Beat(position: 2, keys: true, shift: true), 0.4)]
                + press(1, true) + press(0, true)
        default:
            return [
                (Beat(position: 0), 0.7),
                (Beat(position: 0, menu: true), 0.6),
                (Beat(position: 0, menu: true, pointerTile: 2), 0.6),
                (Beat(position: 0, menu: true, pointerTile: 2, pressed: true), 0.18),
                (Beat(position: 2), 1.3),
                (Beat(position: 2, menu: true), 0.6),
                (Beat(position: 2, menu: true, pointerTile: 0), 0.6),
                (Beat(position: 2, menu: true, pointerTile: 0, pressed: true), 0.18),
                (Beat(position: 0), 1.0),
            ]
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.15, green: 0.17, blue: 0.30), Color(red: 0.09, green: 0.24, blue: 0.28)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                line(in: size)
                strip(in: size)
                if beat.keys { keys(in: size) }
                if let fingers = beat.fingers { fingersView(fingers, in: size) }
                if beat.menu { menu(in: size).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))) }
            }
            .clipped()
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: beat)
        .task(id: isPlaying && !reduceMotion) {
            guard isPlaying, !reduceMotion else {
                beat = Self.poster(demo)
                return
            }
            let beats = Self.beats(demo)
            while !Task.isCancelled {
                for step in beats {
                    beat = step.beat
                    try? await Task.sleep(for: .seconds(step.hold))
                    if Task.isCancelled { return }
                }
            }
        }
    }

    // MARK: Pieces

    /// The windows, full screen, side by side with a little wallpaper between them.
    private func line(in size: CGSize) -> some View {
        let inset: CGFloat = 5, gap: CGFloat = 7
        let width = size.width - inset * 2
        let height = size.height - inset * 2
        return ForEach(Self.apps.indices, id: \.self) { i in
            let app = Self.apps[i]
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            VStack(spacing: 0) {
                HStack(spacing: 2.5) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.6)).frame(width: 3.5, height: 3.5) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5)
                .frame(height: 10)
                .background(Color.black.opacity(0.18))
                Image(systemName: app.symbol)
                    .font(.system(size: size.height * 0.2, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: width, height: height)
            .background(shape.fill(app.tint))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
            .offset(x: inset + (CGFloat(i) - beat.position) * (width + gap), y: inset)
        }
    }

    /// The icon strip at the bottom, moving with each switch.
    private func strip(in size: CGSize) -> some View {
        let pitch: CGFloat = 19
        return ZStack {
            Capsule().fill(.black.opacity(0.45)).frame(width: pitch * 4 + 12, height: 22)
            ForEach(Self.apps.indices, id: \.self) { i in
                let current = abs(Double(i) - beat.position) < 0.5
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(Self.apps[i].tint)
                    .overlay(Image(systemName: Self.apps[i].symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(.white))
                    .frame(width: 14, height: 14)
                    .scaleEffect(current ? 1.18 : 0.9)
                    .opacity(current ? 1 : 0.6)
                    .offset(x: (CGFloat(i) - 1.5) * pitch)
            }
        }
        .frame(width: size.width)
        .offset(y: size.height - 30)
    }

    private func fingersView(_ fingers: CGFloat, in size: CGSize) -> some View {
        HStack(spacing: 7) {
            ForEach(0..<2, id: \.self) { _ in
                Circle()
                    .fill(.white.opacity(0.85))
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.4), radius: 3)
            }
        }
        .frame(width: size.width)
        .offset(x: fingers * size.width, y: size.height * 0.42)
    }

    private func keys(in size: CGSize) -> some View {
        HStack(spacing: 5) {
            keycap("⌥")
            if beat.shift { keycap("⇧") }
            keycap("S")
        }
        .frame(width: size.width)
        .offset(y: size.height * 0.2)
    }

    private func keycap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.black.opacity(0.8))
            .frame(width: 26, height: 24)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(beat.keyDown ? OnboardingOptions.accent : Color.white.opacity(0.92)))
            .shadow(color: .black.opacity(0.35), radius: beat.keyDown ? 1 : 3, y: beat.keyDown ? 0 : 2)
            .scaleEffect(beat.keyDown ? 0.92 : 1)
    }

    /// Orbit's menu, small: the Transit header, lines, and the apps as tiles.
    private func menu(in size: CGSize) -> some View {
        let width = size.width * 0.5
        let tile = (width - 16 - 9) / 4
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Transit").font(.system(size: 8, weight: .semibold))
                Spacer()
                Capsule().fill(OnboardingOptions.accent).frame(width: 16, height: 9)
                    .overlay(Circle().fill(.white).frame(width: 7).offset(x: 3.5))
            }
            HStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { l in
                    Text("\(l + 1)")
                        .font(.system(size: 7, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 12)
                        .background(RoundedRectangle(cornerRadius: 3).fill(l == 0 ? OnboardingOptions.accent.opacity(0.85) : .white.opacity(0.12)))
                }
                Image(systemName: "plus").font(.system(size: 6, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 12)
                    .background(RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.12)))
            }
            HStack(spacing: 3) {
                ForEach(Self.apps.indices, id: \.self) { i in
                    let current = abs(Double(i) - beat.position) < 0.5
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(.white.opacity(beat.pressed && beat.pointerTile == i ? 0.25 : 0.1))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(current ? OnboardingOptions.accent : .white.opacity(0.15), lineWidth: current ? 1.2 : 0.5))
                        .overlay(RoundedRectangle(cornerRadius: 2.5).fill(Self.apps[i].tint).frame(width: 10, height: 10)
                            .overlay(Image(systemName: Self.apps[i].symbol).font(.system(size: 5.5, weight: .bold)).foregroundStyle(.white)))
                        .frame(width: tile, height: 18)
                        .overlay(alignment: .bottomTrailing) {
                            if beat.pointerTile == i {
                                Image(systemName: "cursorarrow")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black.opacity(0.6), radius: 1)
                                    .offset(x: 2, y: 6)
                            }
                        }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.16).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
        .offset(x: size.width - width - 8, y: 8)
    }
}
