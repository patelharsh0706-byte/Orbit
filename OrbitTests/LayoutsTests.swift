import XCTest

/// Checks where windows are placed. A mistake here puts someone's windows on top of each other
/// or off the screen.
final class LayoutsTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)

    // MARK: Focus

    func testFocusOffersLayoutsThatFitTheNumberOfWindows() {
        XCTAssertEqual(FocusLayout.options(for: 0), [])
        XCTAssertEqual(FocusLayout.options(for: 1), [])
        XCTAssertEqual(FocusLayout.options(for: 2), [.halves, .stacked])
        XCTAssertEqual(FocusLayout.options(for: 3), [.bigLeft, .columns, .rows])
        XCTAssertEqual(FocusLayout.options(for: 7), [.grid, .columns])
    }

    func testEveryFocusLayoutPlacesEachWindowOnScreenWithoutOverlap() {
        for count in 2...9 {
            for layout in FocusLayout.options(for: count) {
                let units = layout.units(count: count)
                XCTAssertEqual(units.count, count, "\(layout) with \(count) windows")
                assertTidy(units, "\(layout) with \(count) windows")
            }
        }
    }

    func testFocusLayoutsFillTheScreenExceptUnevenGrids() {
        for count in 2...9 {
            for layout in FocusLayout.options(for: count) where layout != .grid {
                XCTAssertEqual(coverage(layout.units(count: count)), 1, accuracy: 0.0001, "\(layout) with \(count)")
            }
        }
        XCTAssertEqual(coverage(FocusLayout.grid.units(count: 4)), 1, accuracy: 0.0001)
        XCTAssertEqual(coverage(FocusLayout.grid.units(count: 5)), 5.0 / 6, accuracy: 0.0001)
    }

    func testFocusFramesStayInsideTheScreenWithAGapBetweenThem() {
        for count in 2...6 {
            for layout in FocusLayout.options(for: count) {
                let frames = layout.frames(count: count, in: screen)
                for (i, a) in frames.enumerated() {
                    XCTAssertTrue(screen.contains(a), "\(layout) with \(count): \(a) leaves the screen")
                    for b in frames.dropFirst(i + 1) {
                        XCTAssertFalse(a.insetBy(dx: -2, dy: -2).intersects(b), "\(layout) with \(count): no gap")
                    }
                }
            }
        }
    }

    func testFocusLayoutsFollowAScreenThatIsNotAtTheOrigin() {
        let second = CGRect(x: -1920, y: 200, width: 1920, height: 1055)
        for frame in FocusLayout.halves.frames(count: 2, in: second) {
            XCTAssertTrue(second.contains(frame), "\(frame)")
        }
    }

    // MARK: Window Tile and the ring's window options

    func testTileLayoutsFillTheScreenWithoutOverlap() {
        for layout in [TileLayout.columns(2), .columns(3), .columns(4), .grid2x2] {
            XCTAssertEqual(layout.unitRects.count, layout.slotCount, layout.title)
            assertTidy(layout.unitRects, layout.title)
            XCTAssertEqual(coverage(layout.unitRects), 1, accuracy: 0.0001, layout.title)
        }
    }

    func testLeftAndRightHalvesMeetInTheMiddle() throws {
        let left = try XCTUnwrap(WindowLayout.left.unitRect), right = try XCTUnwrap(WindowLayout.right.unitRect)
        XCTAssertEqual(left.maxX, right.minX)
        XCTAssertEqual(coverage([left, right]), 1, accuracy: 0.0001)
        XCTAssertNil(WindowLayout.front.unitRect, "Bring to Front must not move the window")
    }

    // MARK: Helpers

    /// Every rect is on the screen (0...1 both ways), has a size, and none overlaps another.
    private func assertTidy(_ rects: [CGRect], _ name: String, line: UInt = #line) {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -0.0001, dy: -0.0001)
        for (i, a) in rects.enumerated() {
            XCTAssertTrue(whole.contains(a), "\(name): window \(i + 1) leaves the screen", line: line)
            XCTAssertGreaterThan(a.width * a.height, 0, "\(name): window \(i + 1) has no size", line: line)
            for (j, b) in rects.enumerated().dropFirst(i + 1) {
                let shared = a.intersection(b)
                XCTAssertTrue(shared.isNull || shared.width * shared.height < 0.0001,
                              "\(name): windows \(i + 1) and \(j + 1) overlap", line: line)
            }
        }
    }

    private func coverage(_ rects: [CGRect]) -> Double { rects.reduce(0) { $0 + $1.width * $1.height } }
}
