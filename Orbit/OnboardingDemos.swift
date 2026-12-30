import AppKit
import SwiftUI

/// The small demos on the onboarding cards. The ring ones drive the real `RadialMenuView`
/// through a short script; the tiling ones move mock windows around a mock desktop.
enum Demo: String, Identifiable {
    case intro
    case volume, brightness, apps, media, windows, settings
    case tileLayout, pickSlots, untile, cleanSpace
    case transitSwipe, transitKey, transitMenu
    case focusOn, focusPick, focusOff
    case clipsCopy, clipsOpen, clipsPaste

    var id: String { rawValue }

    static let everyday: [Demo] = [.volume, .brightness, .apps, .media, .windows, .settings]
    static let tiling: [Demo] = [.tileLayout, .pickSlots, .untile, .cleanSpace]
    static let transit: [Demo] = [.transitSwipe, .transitKey, .transitMenu]

    static let focus: [Demo] = [.focusOn, .focusPick, .focusOff]
    static let clips: [Demo] = [.clipsCopy, .clipsOpen, .clipsPaste]

    var usesRing: Bool { self == .intro || Self.everyday.contains(self) }

    /// Width of the fan that opens beside the ring, so the ring and fan can be centred together.
    var fanWidth: CGFloat {
        switch self {
        case .apps, .settings: FanLayout.gap + FanLayout.compact.pillWidth
        case .windows: FanLayout.gap + FanLayout.thumbnails.pillWidth
        default: 0
        }
    }
}

// MARK: - Ring demos

/// One beat of a ring demo: change the ring's state, then hold.
struct RingStep {
    let hold: Double
    let change: @MainActor (AppState) -> Void

    init(_ hold: Double, _ change: @escaping @MainActor (AppState) -> Void) {
        self.hold = hold
        self.change = change
    }
}

@MainActor
enum RingScript {
    /// The still each demo shows while it isn't playing: the feature mid-use.
    static func poster(_ demo: Demo, _ state: AppState) {
        switch demo {
        case .intro: browse(state, .volume)
        case .volume: adjust(state, .volume, 0.6)
        case .brightness: adjust(state, .brightness, 0.6)
        case .apps: openFan(state, .apps, apps, index: 2)
        case .windows: openFan(state, .windows, windows, index: 1, thumbnails: true)
        case .settings: openFan(state, .settings, settings, index: 0)
        case .media: play(state, songs[0])
        default: break
        }
    }

    static func posterState(_ demo: Demo) -> AppState {
        let state = AppState()
        poster(demo, state)
        return state
    }

    static func steps(_ demo: Demo) -> [RingStep] {
        switch demo {
        case .intro:
            return Segment.allCases.map { segment in RingStep(0.75) { browse($0, segment) } }
        case .volume:
            return levelSteps(.volume)
        case .brightness:
            return levelSteps(.brightness)
        case .apps:
            return [
                RingStep(0.45) { browse($0, .volume) },
                RingStep(0.3) { $0.selected = .brightness },
                RingStep(0.5) { $0.selected = .apps },
                RingStep(0.55) { openFan($0, .apps, apps, index: 0) },
                RingStep(0.45) { $0.optionIndex = 1 },
                RingStep(0.6) { $0.optionIndex = 2 },
                RingStep(1.0) { $0.status = "Opened Notes" },
            ]
        case .windows:
            return [
                RingStep(0.6) { browse($0, .windows) },
                RingStep(0.6) { openFan($0, .windows, windows, index: 0, thumbnails: true) },
                RingStep(0.5) { $0.optionIndex = 1 },
                RingStep(0.5) { $0.optionIndex = 2 },
                RingStep(0.9) { $0.optionIndex = 1 },
            ]
        case .settings:
            return [
                RingStep(0.6) { browse($0, .settings) },
                RingStep(0.7) { openFan($0, .settings, settings, index: 0) },
                RingStep(0.45) { filter($0, "s") },
                RingStep(0.7) { filter($0, "so") },
                RingStep(1.0) { $0.status = "Opened Sound" },
            ]
        case .media:
            return [
                RingStep(0.6) { browse($0, .media) },
                RingStep(1.2) { play($0, songs[0]) },
                RingStep(0.5) { $0.playerControl = .next },
                RingStep(1.2) { $0.nowPlaying = songs[1] },
                RingStep(0.5) { $0.playerControl = .playPause },
                RingStep(0.9) { $0.nowPlaying?.isPlaying = false },
                RingStep(0.9) { $0.nowPlaying?.isPlaying = true },
            ]
        default:
            return []
        }
    }

    private static func levelSteps(_ segment: Segment) -> [RingStep] {
        let scroll = [0.4, 0.5, 0.6, 0.7, 0.8, 0.8, 0.7, 0.6, 0.5]
        return [RingStep(0.7) { browse($0, segment) }, RingStep(0.5) { adjust($0, segment, 0.3) }]
            + scroll.map { level in RingStep(0.18) { $0.level = level } }
            + [RingStep(0.8) { $0.level = 0.5 }]
    }

    private static func browse(_ state: AppState, _ segment: Segment) {
        state.reset()
        state.level = nil
        state.nowPlaying = nil
        state.playerControl = .playPause
        state.selected = segment
        state.isPresented = true
    }

    private static func adjust(_ state: AppState, _ segment: Segment, _ level: Double) {
        browse(state, segment)
        state.mode = .adjusting(segment)
        state.level = level
    }

    private static func openFan(_ state: AppState, _ segment: Segment, _ options: [MenuOption], index: Int,
                                thumbnails: Bool = false) {
        browse(state, segment)
        state.fanUsesThumbnails = thumbnails
        state.options = options
        state.optionIndex = index
        state.mode = .picking(segment)
    }

    private static func filter(_ state: AppState, _ query: String) {
        state.query = query
        state.options = settings.filter { $0.title.localizedCaseInsensitiveContains(query) }
        state.optionIndex = 0
    }

    private static func play(_ state: AppState, _ song: NowPlaying) {
        browse(state, .media)
        state.nowPlaying = song
        state.mode = .player
    }

    // Made-up content: real app icons from this Mac, invented window and song names.

    private static func app(_ bundleID: String, _ name: String, window: String? = nil) -> MenuOption {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        return MenuOption(id: bundleID, title: window ?? name, symbol: "app.fill", appURL: url,
                          subtitle: window == nil ? nil : name)
    }

    private static let apps = [
        app("com.apple.Safari", "Safari"), app("com.apple.mail", "Mail"), app("com.apple.Notes", "Notes"),
        app("com.apple.Music", "Music"), app("com.apple.iCal", "Calendar"), app("com.apple.finder", "Finder"),
    ]

    private static let windows = [
        app("com.apple.Safari", "Safari", window: "Weekend trains"),
        app("com.apple.Notes", "Notes", window: "Packing list"),
        app("com.apple.finder", "Finder", window: "Downloads"),
        app("com.apple.mail", "Mail", window: "Inbox"),
    ]

    private static let settings = [
        MenuOption(id: "displays", title: "Displays", symbol: "display"),
        MenuOption(id: "sound", title: "Sound", symbol: "speaker.wave.2.fill"),
        MenuOption(id: "wifi", title: "Wi-Fi", symbol: "wifi"),
        MenuOption(id: "battery", title: "Battery", symbol: "battery.75percent"),
        MenuOption(id: "keyboard", title: "Keyboard", symbol: "keyboard"),
        MenuOption(id: "focus", title: "Focus", symbol: "moon.fill"),
    ]

    private static let songs = [
        NowPlaying(player: .spotify, title: "Slow Orbit", artist: "Night Signal", isPlaying: true,
                   shuffle: false, repeatMode: .off, tint: NSColor(srgbRed: 0.85, green: 0.45, blue: 0.25, alpha: 1)),
        NowPlaying(player: .spotify, title: "Perihelion", artist: "Night Signal", isPlaying: true,
                   shuffle: false, repeatMode: .off, tint: NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1)),
    ]
}

/// The real ring, scaled down and driven by a script. Loops while `isPlaying`.
struct RingDemo: View {
    let demo: Demo
    let isPlaying: Bool
    let scale: CGFloat

    @StateObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(demo: Demo, isPlaying: Bool, scale: CGFloat) {
        self.demo = demo
        self.isPlaying = isPlaying
        self.scale = scale
        _state = StateObject(wrappedValue: RingScript.posterState(demo))
    }

    var body: some View {
        // The ring keeps its full-size layout when scaled, so it rides on an overlay
        // and takes whatever space the card gives it.
        Color.clear
            .overlay {
                RadialMenuView(state: state)
                    .scaleEffect(scale)
                    .offset(x: -demo.fanWidth / 2 * scale)
            }
            .allowsHitTesting(false)
            .task(id: isPlaying && !reduceMotion) {
                guard isPlaying, !reduceMotion else {
                    RingScript.poster(demo, state)
                    return
                }
                let steps = RingScript.steps(demo)
                while !Task.isCancelled {
                    for step in steps {
                        step.change(state)
                        try? await Task.sleep(for: .seconds(step.hold))
                        if Task.isCancelled { return }
                    }
                }
            }
    }
}

// MARK: - Tiling demos

struct MockWindow: Identifiable, Equatable {
    let id: Int
    /// Fraction of the mock screen, top-left origin.
    var frame: CGRect
    var isHidden = false
}

struct DesktopScene: Equatable {
    var windows: [MockWindow]
    /// Numbered outlines drawn under the windows (Pick slots).
    var slots: [CGRect] = []
}

enum DesktopScript {
    static let scattered = [
        CGRect(x: 0.05, y: 0.10, width: 0.42, height: 0.50), CGRect(x: 0.30, y: 0.30, width: 0.40, height: 0.56),
        CGRect(x: 0.54, y: 0.07, width: 0.40, height: 0.46), CGRect(x: 0.12, y: 0.46, width: 0.34, height: 0.46),
        CGRect(x: 0.60, y: 0.44, width: 0.34, height: 0.48),
    ]

    private static let columns = TileLayout.columns(3).unitRects
    private static let grid = TileLayout.grid2x2.unitRects
    private static let halves = TileLayout.columns(2).unitRects

    static func poster(_ demo: Demo) -> DesktopScene {
        switch demo {
        case .tileLayout: scene(columns)
        case .pickSlots: scene([columns[1], scattered[1], columns[0]], slots: columns)
        case .untile: scene(Array(scattered.prefix(4)))
        case .cleanSpace: scene(halves + scattered.suffix(3), hidden: [2, 3, 4])
        default: scene(scattered)
        }
    }

    /// Each scene and how long it holds before the next.
    static func scenes(_ demo: Demo) -> [(scene: DesktopScene, hold: Double)] {
        let three = Array(scattered.prefix(3))
        switch demo {
        case .tileLayout:
            return [(scene(three), 1.0), (scene(columns), 1.7)]
        case .pickSlots:
            return [
                (scene(three, slots: columns), 0.9),
                (scene([three[0], three[1], columns[0]], slots: columns), 0.8),
                (scene([columns[1], three[1], columns[0]], slots: columns), 0.8),
                (scene([columns[1], columns[2], columns[0]], slots: columns), 1.5),
            ]
        case .untile:
            return [(scene(grid), 1.4), (scene(Array(scattered.prefix(4))), 1.5)]
        case .cleanSpace:
            let frames = halves + scattered.suffix(3)
            return [(scene(frames), 1.2), (scene(frames, hidden: [2, 3, 4]), 1.7)]
        default:
            return []
        }
    }

    private static func scene(_ frames: [CGRect], hidden: Set<Int> = [], slots: [CGRect] = []) -> DesktopScene {
        let windows = frames.enumerated().map { MockWindow(id: $0.offset, frame: $0.element, isHidden: hidden.contains($0.offset)) }
        return DesktopScene(windows: windows, slots: slots)
    }
}

/// A small desktop: wallpaper, numbered slot outlines, and plain coloured windows.
struct MockDesktop: View {
    let scene: DesktopScene

    private static let tints = [
        Color(red: 0.33, green: 0.52, blue: 0.90), Color(red: 0.95, green: 0.60, blue: 0.36),
        Color(red: 0.36, green: 0.72, blue: 0.58), Color(red: 0.66, green: 0.50, blue: 0.88),
        Color(red: 0.88, green: 0.48, blue: 0.62),
    ]
    private static let gap: CGFloat = 2.5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.15, green: 0.17, blue: 0.30), Color(red: 0.09, green: 0.24, blue: 0.28)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(Array(scene.slots.enumerated()), id: \.offset) { index, slot in
                    slotOutline(index, in: rect(slot, in: geometry.size))
                }
                ForEach(scene.windows) { window in
                    windowView(window, in: rect(window.frame, in: geometry.size))
                }
            }
        }
    }

    private func rect(_ unit: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
               width: unit.width * size.width, height: unit.height * size.height)
            .insetBy(dx: Self.gap, dy: Self.gap)
    }

    private func slotOutline(_ index: Int, in rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .overlay(Text("\(index + 1)").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.55)))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    private func windowView(_ window: MockWindow, in rect: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.white.opacity(0.6)).frame(width: 3.5, height: 3.5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .frame(height: 10)
            .background(Color.black.opacity(0.18))
            Spacer(minLength: 0)
        }
        .frame(width: rect.width, height: rect.height)
        .background(shape.fill(Self.tints[window.id % Self.tints.count]))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
        .scaleEffect(window.isHidden ? 0.92 : 1)
        .opacity(window.isHidden ? 0 : 1)
        .offset(x: rect.minX, y: rect.minY)
    }
}

/// A mock desktop whose windows move through a script. Loops while `isPlaying`.
struct DesktopDemo: View {
    let demo: Demo
    let isPlaying: Bool

    @State private var scene: DesktopScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(demo: Demo, isPlaying: Bool) {
        self.demo = demo
        self.isPlaying = isPlaying
        _scene = State(initialValue: DesktopScript.poster(demo))
    }

    var body: some View {
        MockDesktop(scene: scene)
            .animation(.spring(response: 0.45, dampingFraction: 0.82), value: scene)
            .task(id: isPlaying && !reduceMotion) {
                guard isPlaying, !reduceMotion else {
                    scene = DesktopScript.poster(demo)
                    return
                }
                let scenes = DesktopScript.scenes(demo)
                while !Task.isCancelled {
                    for step in scenes {
                        scene = step.scene
                        try? await Task.sleep(for: .seconds(step.hold))
                        if Task.isCancelled { return }
                    }
                }
            }
    }
}
