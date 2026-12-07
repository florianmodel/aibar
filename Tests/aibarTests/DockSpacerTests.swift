import XCTest
@testable import aibar

/// Pure tile-list logic only: nothing here touches com.apple.dock or the Dock process.
final class DockSpacerTests: XCTestCase {
    func app(_ name: String) -> [String: Any] { ["tile-type": "file-tile", "tile-data": ["file-label": name]] }
    func ours() -> [String: Any] { ["tile-type": "spacer-tile", "tile-data": ["aibar": 1]] }
    func foreign() -> [String: Any] { ["tile-type": "spacer-tile", "tile-data": [String: Any]()] }
    func small() -> [String: Any] { ["tile-type": "small-spacer-tile", "tile-data": ["aibar": 1]] }

    func kinds(_ t: [[String: Any]]) -> [String] {
        t.map { tile in
            if DockSpacer.isOurs(tile) { return "ours" }
            if (tile["tile-type"] as? String)?.hasSuffix("spacer-tile") == true { return "spacer" }
            return (tile["tile-data"] as? [String: Any])?["file-label"] as? String ?? "?"
        }
    }

    func testIsOurs() {
        XCTAssertTrue(DockSpacer.isOurs(ours()))
        XCTAssertTrue(DockSpacer.isOurs(small()))
        XCTAssertFalse(DockSpacer.isOurs(foreign()))
        XCTAssertFalse(DockSpacer.isOurs(app("A")))
        // marker on a non-spacer tile does not count
        XCTAssertFalse(DockSpacer.isOurs(["tile-type": "file-tile", "tile-data": ["aibar": 1]]))
    }

    func testInstallAppendsAtEnd() {
        let out = DockSpacer.tilesByInstalling(2, into: [app("A"), app("B")])
        XCTAssertEqual(kinds(out), ["A", "B", "ours", "ours"])
        XCTAssertEqual(out[2]["tile-type"] as? String, "spacer-tile")
    }

    func testInstallReplacesPreviousOursButKeepsForeignSpacers() {
        let out = DockSpacer.tilesByInstalling(1, into: [app("A"), ours(), ours(), foreign(), app("B")])
        XCTAssertEqual(kinds(out), ["A", "spacer", "B", "ours"])
    }

    func testInstallZeroAndNegative() {
        XCTAssertEqual(kinds(DockSpacer.tilesByInstalling(0, into: [app("A"), ours()])), ["A"])
        XCTAssertEqual(kinds(DockSpacer.tilesByInstalling(-3, into: [app("A")])), ["A"])
        XCTAssertTrue(DockSpacer.tilesByInstalling(2, into: []).count == 2)
    }

    func testRemoveByMarkerIgnoresInstalledCount() {
        let tiles = [app("A"), ours(), app("B"), ours(), foreign()]
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 0)), ["A", "B", "spacer"])
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 99)), ["A", "B", "spacer"])
    }

    func testRemoveFallbackDropsTrailingSpacersUpToCount() {
        let tiles = [app("A"), foreign(), app("B"), foreign(), foreign(), foreign()]
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 2)), ["A", "spacer", "B", "spacer"])
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 3)), ["A", "spacer", "B"])
        // never past a non-spacer tile, even if the count is larger
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 50)), ["A", "spacer", "B"])
    }

    func testRemoveFallbackWithZeroCountOrNoTrailingSpacerChangesNothing() {
        let tiles = [app("A"), foreign(), app("B")]
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 0)), ["A", "spacer", "B"])
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: tiles, installedCount: 2)), ["A", "spacer", "B"])
        XCTAssertTrue(DockSpacer.tilesByRemoving(from: [], installedCount: 2).isEmpty)
    }

    func testVerifiedCount() {
        // marker present: unchanged, even if it differs from what is there
        XCTAssertEqual(DockSpacer.verifiedCount(3, tiles: [app("A"), ours()]), 3)
        // nothing installed: unchanged, whatever the Dock holds
        XCTAssertEqual(DockSpacer.verifiedCount(0, tiles: [app("A"), foreign(), foreign()]), 0)
        // marker stripped: count trailing spacers
        XCTAssertEqual(DockSpacer.verifiedCount(3, tiles: [app("A"), foreign(), app("B"), foreign(), foreign()]), 2)
        XCTAssertEqual(DockSpacer.verifiedCount(3, tiles: [app("A"), foreign(), app("B")]), 0)
        XCTAssertEqual(DockSpacer.verifiedCount(2, tiles: []), 0)
    }

    func testInstallThenRemoveRoundTrips() {
        let original = [app("A"), app("B")]
        let installed = DockSpacer.tilesByInstalling(3, into: original)
        XCTAssertEqual(kinds(DockSpacer.tilesByRemoving(from: installed, installedCount: 3)), ["A", "B"])
    }
}
