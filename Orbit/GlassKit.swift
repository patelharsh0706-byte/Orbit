import AppKit
import SwiftUI

// The pieces Orbit's glass panel is made of: soft glass cards, a switch, a slider with tick dots,
// a sliding chip picker and the press feel they all share. Everything springs; the trackpad gives
// a light tap when something clicks into place.

enum Glass {
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.82)
    static let snappy = Animation.spring(response: 0.22, dampingFraction: 0.72)

    /// A light tap on a Force Touch trackpad.
    static func tap(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .generic) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: Surfaces

/// A soft glass surface: a milky fill, a bright rim that fades downward and a low shadow, so it
/// reads as a raised pane lying on the frosted panel.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    var raised = true
    var lit = false

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background {
                ZStack {
                    // One shadow, on one shape: a panel holds dozens of these.
                    shape.fill(dark ? Color.white.opacity(lit ? 0.13 : 0.08) : Color.white.opacity(lit ? 0.92 : 0.68))
                        .shadow(color: .black.opacity(raised ? (dark ? 0.35 : 0.09) : 0), radius: raised ? 7 : 0, y: raised ? 3 : 0)
                    shape.fill(LinearGradient(colors: [Color.white.opacity(dark ? 0.06 : 0.35), .clear],
                                              startPoint: .top, endPoint: .center))
                }
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.22 : 0.95),
                                                           Color.white.opacity(dark ? 0.04 : 0.25)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .overlay { shape.strokeBorder(Color.black.opacity(dark ? 0.3 : 0.045), lineWidth: 0.5).padding(-0.5) }
    }
}

/// A sunken well, for tracks and the strip under chips.
struct GlassWell<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background(shape.fill(dark ? Color.black.opacity(0.28) : Color.black.opacity(0.055)))
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.black.opacity(dark ? 0.35 : 0.08), Color.white.opacity(dark ? 0.06 : 0.6)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
    }
}

extension View {
    func glass(_ radius: CGFloat = 18, raised: Bool = true, lit: Bool = false) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), raised: raised, lit: lit))
    }

    func glassCapsule(raised: Bool = true, lit: Bool = false) -> some View {
        modifier(GlassSurface(shape: Capsule(style: .continuous), raised: raised, lit: lit))
    }

    func well(_ radius: CGFloat = 12) -> some View {
        modifier(GlassWell(shape: RoundedRectangle(cornerRadius: radius, style: .continuous)))
    }
}

/// The frosted panel behind everything (the real desktop blurred through it).
struct FrostedBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: Press feel

/// Sinks a touch and dims while pressed, and springs back.
struct GlassPress: ButtonStyle {
    var scale: CGFloat = 0.965

    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration, scale: scale)
    }

    private struct Pressable: View {
        let configuration: Configuration
        let scale: CGFloat

        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.85 : 1)
                .scaleEffect(configuration.isPressed ? scale : 1)
                .animation(Glass.snappy, value: configuration.isPressed)
        }
    }
}

// MARK: Switch

/// A glass switch: the knob stretches while held and springs across.
struct GlassToggle: View {
    let isOn: Bool
    let action: () -> Void
    @State private var held = false

    var body: some View {
        let width: CGFloat = 42, height: CGFloat = 25, knob: CGFloat = 21
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isOn ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor],
                                                          startPoint: .top, endPoint: .bottom))
                           : AnyShapeStyle(Color.primary.opacity(0.11)))
                .overlay(Capsule(style: .continuous).strokeBorder(Color.black.opacity(isOn ? 0.08 : 0.06), lineWidth: 0.5))
            Capsule(style: .continuous)
                .fill(Color.white)
                .frame(width: knob + (held ? 6 : 0), height: knob)
                .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.5)
                .shadow(color: .black.opacity(0.08), radius: 0.5)
                .padding(2)
        }
        .frame(width: width, height: height)
        .contentShape(Capsule())
        .animation(Glass.spring, value: isOn)
        .animation(Glass.snappy, value: held)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !held { held = true } }
            .onEnded { _ in held = false; Glass.tap(.levelChange); action() })
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

// MARK: Slider

/// A glass slider: a sunken track with tick dots, a tinted fill and a white knob that swells while
/// dragged. The trackpad taps as the knob passes each tick.
struct GlassSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var ticks = 10
    @State private var dragging = false
    @State private var lastTick = -1

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 18
            let span = geo.size.width - knob
            let t = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            let x = span * min(max(t, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.clear).frame(height: 5).well(2.5)
                Capsule()
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.7), Color.accentColor],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: x + knob / 2, height: 5)
                HStack(spacing: 0) {
                    ForEach(0...ticks, id: \.self) { i in
                        let on = CGFloat(i) / CGFloat(ticks) <= t
                        Circle()
                            .fill(on ? Color.white.opacity(0.75) : Color.primary.opacity(0.22))
                            .frame(width: 2, height: 2)
                        if i < ticks { Spacer(minLength: 0) }
                    }
                }
                .padding(.horizontal, knob / 2 - 1)
                .allowsHitTesting(false)
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
                    .scaleEffect(dragging ? 1.18 : 1)
                    .offset(x: x)
                    .animation(Glass.snappy, value: dragging)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    dragging = true
                    let f = min(max((g.location.x - knob / 2) / max(span, 1), 0), 1)
                    value = range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)
                    let tick = Int((f * CGFloat(ticks)).rounded())
                    if tick != lastTick, abs(f * CGFloat(ticks) - CGFloat(tick)) < 0.12 {
                        if lastTick >= 0 { Glass.tap(.alignment) }
                        lastTick = tick
                    }
                }
                .onEnded { _ in dragging = false; lastTick = -1 })
        }
        .frame(height: 22)
    }
}

// MARK: Chips

/// A row of chips in a sunken strip; the chosen one is a raised glass pill that slides across.
struct GlassChips<ID: Hashable>: View {
    let options: [(ID, String)]
    let selected: ID?
    let pick: (ID) -> Void
    @Namespace private var space

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { id, title in
                let on = id == selected
                Button { Glass.tap(.alignment); pick(id) } label: {
                    Text(title)
                        .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if on {
                                Capsule(style: .continuous).fill(.clear).glassCapsule(lit: true)
                                    .matchedGeometryEffect(id: "chip", in: space)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(GlassPress(scale: 0.94))
            }
        }
        .padding(2)
        .modifier(GlassWell(shape: Capsule(style: .continuous)))
        .animation(Glass.spring, value: selected)
    }
}

// MARK: Icon tile

/// A small rounded square with a tinted gradient and a white symbol, like a Settings row icon.
struct GlyphTile: View {
    let symbol: String
    let tint: Color
    var on = true
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(on ? AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .top, endPoint: .bottom))
                     : AnyShapeStyle(Color.primary.opacity(0.09)))
            .overlay(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .strokeBorder(Color.white.opacity(on ? 0.35 : 0.5), lineWidth: 0.5))
            .overlay(Image(systemName: symbol)
                .font(.system(size: size * 0.47, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.secondary))
            .frame(width: size, height: size)
            .shadow(color: tint.opacity(on ? 0.35 : 0), radius: 5, y: 2)
            .animation(Glass.spring, value: on)
    }
}
