import Foundation

// Where windows go, as plain maths: no AppKit and no real windows, so OrbitTests can check it
// without launching Orbit.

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

/// How Window Tile arranges the windows on one screen.
enum TileLayout: Codable, Hashable {
    case columns(Int)
    case grid2x2

    var slotCount: Int {
        switch self {
        case .columns(let count): count
        case .grid2x2: 4
        }
    }

    var title: String {
        switch self {
        case .columns(let count): "\(count) Columns"
        case .grid2x2: "Grid 2×2"
        }
    }

    /// Each slot's area on the screen, as fractions (top-left origin), in slot order.
    var unitRects: [CGRect] {
        switch self {
        case .columns(let count):
            (0..<count).map { CGRect(x: Double($0) / Double(count), y: 0, width: 1 / Double(count), height: 1) }
        case .grid2x2:
            [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
             CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        }
    }
}

/// How picked windows share the screen in Focus. One picked window just comes forward at its own
/// size; two or more are tiled. Each count has a few layouts; the first is the default.
enum FocusLayout: String, CaseIterable, Identifiable {
    case halves, stacked, bigLeft, columns, rows, grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .halves: "Side by side"
        case .stacked: "Top and bottom"
        case .bigLeft: "One big, two stacked"
        case .columns: "Columns"
        case .rows: "Rows"
        case .grid: "Grid"
        }
    }

    static func options(for count: Int) -> [FocusLayout] {
        switch count {
        case ..<2: []
        case 2: [.halves, .stacked]
        case 3: [.bigLeft, .columns, .rows]
        default: [.grid, .columns]
        }
    }

    /// Each window's place as a fraction of the screen (top-left origin), in pick order.
    func units(count n: Int) -> [CGRect] {
        guard n > 0 else { return [] }
        switch self {
        case .halves:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]
        case .stacked:
            return [CGRect(x: 0, y: 0, width: 1, height: 0.5), CGRect(x: 0, y: 0.5, width: 1, height: 0.5)]
        case .bigLeft:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1),
                    CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                    CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        case .columns:
            return (0..<n).map { CGRect(x: CGFloat($0) / CGFloat(n), y: 0, width: 1 / CGFloat(n), height: 1) }
        case .rows:
            return (0..<n).map { CGRect(x: 0, y: CGFloat($0) / CGFloat(n), width: 1, height: 1 / CGFloat(n)) }
        case .grid:
            let cols = Int(ceil(sqrt(Double(n))))
            let rows = Int(ceil(Double(n) / Double(cols)))
            return (0..<n).map { i in
                CGRect(x: CGFloat(i % cols) / CGFloat(cols), y: CGFloat(i / cols) / CGFloat(rows),
                       width: 1 / CGFloat(cols), height: 1 / CGFloat(rows))
            }
        }
    }

    /// The frames in an area (top-left global coordinates), with a small gap between windows.
    func frames(count n: Int, in area: CGRect, gap: CGFloat = 8) -> [CGRect] {
        units(count: n).map { u in
            CGRect(x: area.minX + u.minX * area.width, y: area.minY + u.minY * area.height,
                   width: u.width * area.width, height: u.height * area.height)
                .insetBy(dx: gap / 2, dy: gap / 2)
                .integral
        }
    }
}
