import SwiftUI

/// The radial segments, in clockwise order starting at the top.
enum Segment: Int, CaseIterable, Identifiable {
    case volume, brightness, apps, media, windows, tile, transit, focus, clips, settings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .apps: "Apps"
        case .media: "Media"
        case .windows: "Windows"
        case .tile: "Window Tile"
        case .transit: "Transit"
        case .focus: "Focus"
        case .clips: "Clips"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .volume: "speaker.wave.2.fill"
        case .brightness: "sun.max.fill"
        case .apps: "square.grid.2x2.fill"
        case .media: "playpause.fill"
        case .windows: "macwindow"
        case .tile: "rectangle.split.3x1"
        case .transit: "arrow.left.and.right.square"
        case .focus: "circle.lefthalf.filled"
        case .clips: "doc.on.clipboard.fill"
        case .settings: "gearshape.fill"
        }
    }

    /// Degrees each segment spans.
    static let sweep = 360 / Double(allCases.count)

    /// Angle of the slot's centre, in degrees, clockwise from 3 o'clock
    /// (SwiftUI's y-down convention). Slot 0 sits at 12 o'clock.
    static func centerAngle(ofSlot slot: Int) -> Double { -90 + Double(slot) * sweep }

    var centerAngle: Double { Self.centerAngle(ofSlot: rawValue) }
}

struct MenuOption: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    /// Set for apps and windows: the bundle whose real icon is drawn instead of `symbol`.
    var appURL: URL? = nil
    /// Second line under the title (a window's app name).
    var subtitle: String? = nil
    /// Live picture of a window.
    var thumbnail: NSImage? = nil
    /// Set for window layouts: drawn as a small screen picture.
    var layout: WindowLayout? = nil
    /// Set for tile layouts: drawn as the screen split into its slots.
    var tile: TileLayout? = nil
    /// Set for the Window Tile pills that do something other than pick a layout or window.
    var tileAction: TileAction? = nil
    /// Shown faded and does nothing (e.g. more columns than the screen fits).
    var isDisabled = false

    init(id: String, title: String, symbol: String, appURL: URL? = nil, subtitle: String? = nil,
         thumbnail: NSImage? = nil, layout: WindowLayout? = nil, tile: TileLayout? = nil,
         tileAction: TileAction? = nil, isDisabled: Bool = false) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.appURL = appURL
        self.subtitle = subtitle
        self.thumbnail = thumbnail
        self.layout = layout
        self.tile = tile
        self.tileAction = tileAction
        self.isDisabled = isDisabled
    }

    init(window: OpenWindow) {
        self.init(id: String(window.id), title: window.title, symbol: "macwindow",
                  appURL: window.appURL, subtitle: window.appName, thumbnail: window.thumbnail)
    }

    init(layout: WindowLayout) {
        self.init(id: layout.rawValue, title: layout.title, symbol: "macwindow.on.rectangle", layout: layout)
    }
}

enum TileAction: Equatable {
    /// Put the tiled windows back where they were before tiling.
    case untile
    /// Hide / restore the apps that aren't tiled.
    case cleanSpace
    /// Tile with the slots as they are now.
    case tileNow
}

/// Where the Window Tile fan is.
enum TileStep: Equatable {
    /// Choosing a layout.
    case layouts
    /// Choosing which window goes in each slot. `windows` fills the slots in order; the first
    /// `picked` were chosen by hand, the rest are the frontmost windows not yet chosen.
    case slots(TileLayout, windows: [OpenWindow], picked: Int)
}

enum MenuMode: Equatable {
    /// Hover / scroll moves between the six segments.
    case browsing
    /// Scroll changes a level (Volume, Brightness).
    case adjusting(Segment)
    /// A fanned list beside the ring shows the segment's options (Apps, Windows, Tile, Settings).
    case picking(Segment)
    /// Media: the ring becomes a record with the playing song and its controls.
    case player
}

@MainActor
final class AppState: ObservableObject {
    static let slotCount = Segment.allCases.count

    @Published var isPresented = false
    @Published var selected: Segment = .volume
    @Published var mode: MenuMode = .browsing
    /// 0...1, or nil when the real level can't be read (brightness).
    @Published var level: Double?
    @Published var options: [MenuOption] = []
    @Published var optionIndex = 0
    /// Which side of the ring the option fan opens on (flips near the right screen edge).
    @Published var fanOnRight = true
    /// Large thumbnail pills (window list) instead of compact ones.
    @Published var fanUsesThumbnails = false
    /// Windows step 2: the window whose layout is being chosen.
    @Published var pickedWindow: OpenWindow?
    /// Short feedback shown in the centre after an action ("Opened Safari").
    @Published var status: String?
    /// Hold mode: the pointer went out and came back to the centre, so letting go cancels.
    @Published var cancelArmed = false
    /// Letters typed to filter the Settings fan.
    @Published var query = ""
    /// Window Tile step; nil outside the Window Tile fan.
    @Published var tileStep: TileStep?
    /// Columns that fit the current screen, shown while choosing a tile layout.
    @Published var tileFitColumns = 0
    /// Media player: the song on the record, the highlighted button, and a note
    /// shown under the title (e.g. a permission to grant).
    @Published var nowPlaying: NowPlaying?
    @Published var playerControl: MediaControl = .playPause
    @Published var playerMessage: String?
    /// Whether Transit is on, so its segment says "turn on" or "turn off".
    @Published var transitOn = false
    /// Whether Focus is on, for the same reason.
    @Published var focusOn = false

    var currentOption: MenuOption? {
        options.indices.contains(optionIndex) ? options[optionIndex] : nil
    }

    func cycleSegment(by step: Int) {
        let count = Segment.allCases.count
        selected = Segment(rawValue: ((selected.rawValue + step) % count + count) % count)!
    }

    /// Moves through the fan, stopping at the ends (no wrap, so the fan never jumps).
    func moveOption(by step: Int) {
        guard !options.isEmpty else { return }
        optionIndex = min(max(optionIndex + step, 0), options.count - 1)
    }

    func reset() {
        mode = .browsing
        status = nil
        options = []
        optionIndex = 0
        fanUsesThumbnails = false
        pickedWindow = nil
        cancelArmed = false
        query = ""
        tileStep = nil
        playerMessage = nil
    }
}
