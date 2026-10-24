import AppKit
import SwiftUI

/// Geometry of the option fan that opens beside the ring. Shared with the controller for hit-testing.
struct FanLayout {
    let pillWidth: CGFloat
    let pillHeight: CGFloat
    /// Angle between neighbouring pills along the arc.
    let stepDegrees: Double
    /// Pills drawn on each side of the selected one.
    let visibleRange: Int

    static let compact = FanLayout(pillWidth: 200, pillHeight: 40, stepDegrees: 13, visibleRange: 3)
    static let thumbnails = FanLayout(pillWidth: 250, pillHeight: 76, stepDegrees: 22, visibleRange: 2)

    /// Space between the ring's edge and the near end of the pills.
    static let gap: CGFloat = 34

    /// Distance from the ring centre to each pill's centre.
    var radius: CGFloat { RadialMenuView.outerRadius + Self.gap + pillWidth / 2 }

    /// How far the outermost, most-tilted pills reach above / below the ring centre.
    var verticalReach: CGFloat {
        let outermost = Double(visibleRange) * stepDegrees * .pi / 180
        return (radius + pillWidth / 2) * sin(outermost) + pillHeight
    }

    /// Arc angle (degrees clockwise from 3 o'clock) of the pill `offset` steps from the selection.
    /// Later options sit below the selection on either side.
    func angle(forOffset offset: Int, onRight: Bool) -> Double {
        onRight ? Double(offset) * stepDegrees : 180 - Double(offset) * stepDegrees
    }
}

extension AppState {
    var fanLayout: FanLayout { fanUsesThumbnails ? .thumbnails : .compact }
}

/// The circular menu: six annular segments around a centre label, plus a fanned
/// option list beside the ring while a segment's options are open.
struct RadialMenuView: View {
    @ObservedObject var state: AppState

    static let outerRadius: CGFloat = 150
    static let innerRadius: CGFloat = 64
    /// Half-extent of the ring area, used to keep the ring on screen.
    static let ringExtent: CGFloat = outerRadius + 20
    private static let fans = [FanLayout.compact, .thumbnails]
    /// The panel leaves room for the widest fan on both sides of the ring.
    static let panelWidth: CGFloat = 2 * (outerRadius + FanLayout.gap + fans.map(\.pillWidth).max()! + 24)
    /// Tall enough for the outermost, most-tilted pills of either fan.
    static let panelHeight: CGFloat = 2 * fans.map(\.verticalReach).max()!

    private let highlight = Animation.spring(response: 0.25, dampingFraction: 0.8)

    var body: some View {
        ZStack {
            ZStack {
                background

                ForEach(Segment.allCases) { segment in
                    SegmentView(
                        segment: segment,
                        isSelected: segment == state.selected,
                        isDimmed: state.mode != .browsing && segment != state.selected
                    )
                }

                if case .adjusting = state.mode, let level = state.level {
                    LevelArc(level: level)
                }

                CenterLabel(state: state)
                    .frame(width: 2 * Self.innerRadius - 16)
            }
            .frame(width: 2 * Self.outerRadius, height: 2 * Self.outerRadius)

            if case .picking = state.mode {
                OptionFan(state: state)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(highlight, value: state.selected)
        .animation(highlight, value: state.mode)
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: state.optionIndex)
        .animation(.easeOut(duration: 0.15), value: state.cancelArmed)
        .animation(.easeOut(duration: 0.12), value: state.level)
        .scaleEffect(state.isPresented ? 1 : 0.6)
        .opacity(state.isPresented ? 1 : 0)
        .frame(width: Self.panelWidth, height: Self.panelHeight)
    }

    private var background: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color.black.opacity(0.45))
            Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            Circle()
                .fill(Color.black.opacity(0.35))
                .frame(width: 2 * Self.innerRadius - 6, height: 2 * Self.innerRadius - 6)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

private struct SegmentView: View {
    let segment: Segment
    let isSelected: Bool
    let isDimmed: Bool

    private static let gap = 1.5 // degrees between segments

    var body: some View {
        let shape = AnnularSector(
            startAngle: .degrees(segment.centerAngle - Segment.sweep / 2 + Self.gap),
            endAngle: .degrees(segment.centerAngle + Segment.sweep / 2 - Self.gap),
            innerRatio: RadialMenuView.innerRadius / RadialMenuView.outerRadius
        )
        let iconRadius = (RadialMenuView.outerRadius + RadialMenuView.innerRadius) / 2
        let radians = segment.centerAngle * .pi / 180

        ZStack {
            shape
                .fill(isSelected ? AnyShapeStyle(Color.accentColor.gradient.opacity(0.85)) : AnyShapeStyle(Color.white.opacity(0.04)))
            shape
                .stroke(Color.white.opacity(isSelected ? 0.35 : 0.06), lineWidth: 1)

            VStack(spacing: 4) {
                Image(systemName: segment.symbol)
                    .font(.system(size: 22, weight: .semibold))
                Text(segment.title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.75))
            .offset(x: cos(radians) * iconRadius, y: sin(radians) * iconRadius)
        }
        .scaleEffect(isSelected ? 1.04 : 1)
        .opacity(isDimmed ? 0.3 : 1)
    }
}

/// Options laid out along an arc beside the ring, like a wheel: the selected one
/// sits level with the ring's centre, the rest tilt and fade with distance.
private struct OptionFan: View {
    @ObservedObject var state: AppState

    var body: some View {
        let onRight = state.fanOnRight
        let fan = state.fanLayout
        let lower = max(0, state.optionIndex - fan.visibleRange)
        let upper = min(state.options.count - 1, state.optionIndex + fan.visibleRange)

        ZStack {
            connector(onRight: onRight)

            if upper >= lower {
                ForEach(state.options[lower...upper]) { option in
                    let offset = state.options.firstIndex(of: option)! - state.optionIndex
                    pill(option, offset: offset, onRight: onRight, fan: fan)
                        .transition(.opacity)
                }
            }
        }
    }

    /// Short line tying the open segment to the selected pill.
    private func connector(onRight: Bool) -> some View {
        let length = FanLayout.gap - 8
        return Capsule()
            .fill(Color.white.opacity(0.35))
            .frame(width: length, height: 1.5)
            .offset(x: (onRight ? 1 : -1) * (RadialMenuView.outerRadius + 4 + length / 2))
    }

    private func pill(_ option: MenuOption, offset: Int, onRight: Bool, fan: FanLayout) -> some View {
        let isSelected = offset == 0
        let angle = fan.angle(forOffset: offset, onRight: onRight)
        let radians = angle * .pi / 180
        let opacities = [1.0, 0.6, 0.35, 0.15]
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        return HStack(spacing: 10) {
            if option.thumbnail != nil || state.fanUsesThumbnails {
                WindowThumbnail(option: option)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        OptionIcon(option: option, size: 14)
                        Text(option.subtitle ?? "")
                            .font(.system(size: 10, weight: .semibold))
                            .opacity(0.7)
                            .lineLimit(1)
                    }
                    Text(option.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            } else {
                OptionIcon(option: option, size: 22)
                Text(option.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if let subtitle = option.subtitle, option.thumbnail == nil, !state.fanUsesThumbnails {
                Text(subtitle)
                    .font(.system(size: 9, weight: .medium))
                    .opacity(0.5)
            }
            if isSelected {
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.45)
            }
        }
        .foregroundStyle(.white.opacity(isSelected ? 1 : 0.8))
        .padding(.horizontal, state.fanUsesThumbnails ? 8 : 12)
        .frame(width: fan.pillWidth, height: fan.pillHeight)
        .background(shape.fill(Color.black.opacity(isSelected ? 0.8 : 0.35)))
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(isSelected ? 0.28 : 0.1), lineWidth: 1))
        .shadow(color: .black.opacity(isSelected ? 0.35 : 0), radius: 10, y: 4)
        // On the left the icon still faces the ring.
        .environment(\.layoutDirection, onRight ? .leftToRight : .rightToLeft)
        .scaleEffect(isSelected ? 1 : 0.92)
        .opacity(opacities[min(abs(offset), opacities.count - 1)] * (option.isDisabled ? 0.4 : 1))
        .rotationEffect(.degrees(onRight ? angle : angle - 180))
        .offset(x: cos(radians) * fan.radius, y: sin(radians) * fan.radius)
    }
}

/// A window's live picture, or its app icon while the picture loads.
private struct WindowThumbnail: View {
    let option: MenuOption

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape.fill(Color.white.opacity(0.08))
            if let thumbnail = option.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                OptionIcon(option: option, size: 26).opacity(0.6)
            }
        }
        .frame(width: 96, height: 60)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
    }
}

/// A small screen with the area the window will take filled in.
private struct LayoutGlyph: View {
    let layout: WindowLayout
    let size: CGFloat

    var body: some View {
        let width = size * 1.5, height = size
        let inset: CGFloat = 2.5
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3.5)
                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1.3)
            if let unit = layout.unitRect {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .frame(width: unit.width * (width - 2 * inset), height: unit.height * (height - 2 * inset))
                    .offset(x: inset + unit.minX * (width - 2 * inset), y: inset + unit.minY * (height - 2 * inset))
            } else {
                // Bring to Front: two overlapping windows, the front one solid.
                RoundedRectangle(cornerRadius: 1.5)
                    .strokeBorder(Color.white.opacity(0.6), lineWidth: 1)
                    .frame(width: width * 0.45, height: height * 0.45)
                    .offset(x: width * 0.15, y: height * 0.18)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .frame(width: width * 0.45, height: height * 0.45)
                    .offset(x: width * 0.38, y: height * 0.38)
            }
        }
        .frame(width: width, height: height)
    }
}

/// A small screen split into a tile layout's slots.
private struct TileGlyph: View {
    let layout: TileLayout
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3.5)
                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1.3)
            ForEach(Array(layout.unitRects.enumerated()), id: \.offset) { _, unit in
                slot(unit)
            }
        }
        .frame(width: size * 1.5, height: size)
    }

    private func slot(_ unit: CGRect) -> some View {
        let inset: CGFloat = 2.5, gap: CGFloat = 1.2
        let inner = CGSize(width: size * 1.5 - 2 * inset, height: size - 2 * inset)
        let width: CGFloat = max(1, unit.width * inner.width - gap)
        let height: CGFloat = max(1, unit.height * inner.height - gap)
        let x: CGFloat = inset + unit.minX * inner.width + gap / 2
        let y: CGFloat = inset + unit.minY * inner.height + gap / 2
        return RoundedRectangle(cornerRadius: 1)
            .fill(Color.white)
            .frame(width: width, height: height)
            .offset(x: x, y: y)
    }
}

/// The centre's picture of a tile layout: numbered slots, each showing the app that will fill it.
/// Slots chosen by hand are bright; the rest show the frontmost windows that fill in by default.
private struct SlotPreview: View {
    let layout: TileLayout
    let windows: [OpenWindow]
    let picked: Int

    private static let size = CGSize(width: 84, height: 52)
    private static let gap: CGFloat = 3

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.unitRects.enumerated()), id: \.offset) { index, unit in
                cell(index, unit)
            }
        }
        // Top-leading, so the offset cells line up from the preview's corner.
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }

    private func cell(_ index: Int, _ unit: CGRect) -> some View {
        let window = windows.indices.contains(index) ? windows[index] : nil
        let isPicked = index < picked
        let shape = RoundedRectangle(cornerRadius: 3)
        return VStack(spacing: 1) {
            if let url = window?.appURL {
                Image(nsImage: AppIconCache.icon(for: url)).resizable().frame(width: 14, height: 14)
            }
            Text("\(index + 1)").font(.system(size: 8, weight: .bold, design: .rounded))
        }
        .frame(width: unit.width * Self.size.width - Self.gap, height: unit.height * Self.size.height - Self.gap)
        .background(shape.fill(Color.white.opacity(isPicked ? 0.32 : 0.1)))
        .overlay(shape.strokeBorder(Color.white.opacity(isPicked ? 0.6 : 0.2), lineWidth: 0.8))
        .opacity(window == nil ? 0.5 : 1)
        .offset(x: unit.minX * Self.size.width + Self.gap / 2, y: unit.minY * Self.size.height + Self.gap / 2)
    }
}

private struct OptionIcon: View {
    let option: MenuOption
    let size: CGFloat

    var body: some View {
        if let layout = option.layout {
            LayoutGlyph(layout: layout, size: size)
        } else if let tile = option.tile {
            TileGlyph(layout: tile, size: size)
        } else if let url = option.appURL {
            Image(nsImage: AppIconCache.icon(for: url))
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: option.symbol)
                .font(.system(size: size * 0.7, weight: .semibold))
                .frame(width: size, height: size)
        }
    }
}

@MainActor
private enum AppIconCache {
    private static var icons: [URL: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        if let cached = icons[url] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[url] = icon
        return icon
    }
}

private struct LevelArc: View {
    let level: Double

    var body: some View {
        let diameter = 2 * RadialMenuView.outerRadius - 6
        ZStack {
            Circle().stroke(Color.white.opacity(0.10), lineWidth: 4)
            Circle()
                .trim(from: 0, to: level)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
        .transition(.opacity)
    }
}

private struct CenterLabel: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 3) {
            if let status = state.status {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 22))
                Text(status).font(.system(size: 11, weight: .semibold))
            } else if state.cancelArmed {
                Image(systemName: "xmark.circle.fill").font(.system(size: 22))
                Text("Release to cancel").font(.system(size: 11, weight: .semibold))
            } else {
                switch state.mode {
                case .browsing:
                    Image(systemName: state.selected.symbol).font(.system(size: 22, weight: .semibold))
                    Text(state.selected.title).font(.system(size: 13, weight: .semibold))
                    hint("Click to open")
                case .adjusting(let segment):
                    Image(systemName: segment.symbol).font(.system(size: 18, weight: .semibold))
                    if let level = state.level {
                        Text("\(Int((level * 100).rounded()))%")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .contentTransition(.numericText())
                    } else {
                        Text(segment.title).font(.system(size: 13, weight: .semibold))
                    }
                    hint("Scroll to adjust")
                case .picking(let segment):
                    if let step = state.tileStep {
                        switch step {
                        case .layouts:
                            Image(systemName: "rectangle.split.3x1").font(.system(size: 18, weight: .semibold))
                            Text("Window Tile").font(.system(size: 13, weight: .semibold))
                            hint("Fits \(state.tileFitColumns) column\(state.tileFitColumns == 1 ? "" : "s")")
                        case .slots(let layout, let windows, let picked):
                            SlotPreview(layout: layout, windows: windows, picked: picked)
                            hint(picked == 0 ? "Pick slot 1, or ↩ Tile now"
                                 : picked < min(layout.slotCount, windows.count) ? "Pick slot \(picked + 1)" : "Ready")
                        }
                    } else if let window = state.pickedWindow {
                        Image(systemName: "macwindow").font(.system(size: 18, weight: .semibold))
                        Text(window.appName).font(.system(size: 12, weight: .semibold))
                        hint("Choose a layout")
                    } else if segment == .settings {
                        Image(systemName: state.query.isEmpty ? segment.symbol : "magnifyingglass")
                            .font(.system(size: 20, weight: .semibold))
                        Text(state.query.isEmpty ? segment.title : state.query)
                            .font(.system(size: 13, weight: .semibold))
                        hint(state.options.isEmpty ? "No matching setting"
                             : state.query.isEmpty ? "Type to filter" : "\(state.optionIndex + 1) of \(state.options.count)")
                    } else {
                        Image(systemName: segment.symbol).font(.system(size: 20, weight: .semibold))
                        Text(segment.title).font(.system(size: 13, weight: .semibold))
                        hint(state.options.isEmpty ? "Loading…" : "\(state.optionIndex + 1) of \(state.options.count)")
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.7)
        .id(contentID)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    /// Changing identity per item lets the label cross-fade between selections.
    private var contentID: String {
        if let status = state.status { return "status-\(status)" }
        if state.cancelArmed { return "cancel" }
        switch state.mode {
        case .browsing: return "browse-\(state.selected.rawValue)"
        case .adjusting(let segment): return "adjust-\(segment.rawValue)"
        case .picking(let segment):
            let tile = switch state.tileStep {
            case nil: ""
            case .layouts: "layouts"
            case .slots(let layout, _, let picked): "slots-\(layout.title)-\(picked)"
            }
            return "pick-\(segment.rawValue)-\(state.pickedWindow?.id ?? 0)-\(state.query)-\(tile)"
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
    }
}

/// A ring slice between two angles (degrees clockwise from 3 o'clock).
struct AnnularSector: Shape {
    var startAngle: Angle
    var endAngle: Angle
    var innerRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.addArc(center: center, radius: outer * innerRatio, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        path.closeSubpath()
        return path
    }
}
