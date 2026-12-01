import XCTest
import CoreGraphics
@testable import Swell

/// Tests the pure tiling + merge math behind the recall improvement: IoU,
/// non-max suppression, and tile-grid generation.
final class TilingTests: XCTestCase {

    // MARK: - IoU

    func testIoUIdentical() {
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(YOLODetector.iou(r, r), 1.0, accuracy: 0.0001)
    }

    func testIoUDisjoint() {
        XCTAssertEqual(YOLODetector.iou(CGRect(x: 0, y: 0, width: 10, height: 10),
                                        CGRect(x: 100, y: 100, width: 10, height: 10)), 0)
    }

    func testIoUHalfOverlap() {
        // Two 10×10 boxes sharing a 5×10 strip → inter 50, union 150 → 1/3.
        let a = CGRect(x: 0, y: 0, width: 10, height: 10)
        let b = CGRect(x: 5, y: 0, width: 10, height: 10)
        XCTAssertEqual(YOLODetector.iou(a, b), 1.0 / 3.0, accuracy: 0.0001)
    }

    // MARK: - Non-max suppression

    func testNMSDropsOverlappingLowerScore() {
        let a = YOLODetector.ScoredBox(rect: CGRect(x: 0, y: 0, width: 10, height: 10), score: 0.9)
        let b = YOLODetector.ScoredBox(rect: CGRect(x: 1, y: 1, width: 10, height: 10), score: 0.6)
        let kept = YOLODetector.nonMaxSuppress([a, b], iouThreshold: 0.45)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?.score, 0.9)   // keeps the stronger box
    }

    func testNMSKeepsDisjointAndSortsByScore() {
        let a = YOLODetector.ScoredBox(rect: CGRect(x: 0, y: 0, width: 10, height: 10), score: 0.5)
        let b = YOLODetector.ScoredBox(rect: CGRect(x: 100, y: 100, width: 10, height: 10), score: 0.9)
        let kept = YOLODetector.nonMaxSuppress([a, b], iouThreshold: 0.45)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept.first?.score, 0.9)
    }

    // MARK: - Tile generation

    func testSmallRegionIsOneTile() {
        let tiles = YOLODetector.tiles(in: CGRect(x: 0, y: 0, width: 400, height: 300),
                                       maxTile: 640, overlap: 0.2,
                                       imageBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(tiles.count, 1)
    }

    func testWideRegionGridCount() {
        // 2000×700, maxTile 640 with 0.2 overlap → the padded tile is capped at
        // 640, so the cell stride is 640/1.4 ≈ 457: cols ceil(2000/457)=5,
        // rows ceil(700/457)=2 → 10.
        let tiles = YOLODetector.tiles(in: CGRect(x: 0, y: 0, width: 2000, height: 700),
                                       maxTile: 640, overlap: 0.2,
                                       imageBounds: CGRect(x: 0, y: 0, width: 2000, height: 2000))
        XCTAssertEqual(tiles.count, 10)
    }

    /// The padded tile is what gets letterboxed into the model input; a tile
    /// wider than that cap minifies its content and shrinks distant surfers past
    /// what the detector can find, so `maxTile` bounds the padded dimension.
    func testPaddedTileNeverExceedsMaxTile() {
        let tiles = YOLODetector.tiles(in: CGRect(x: 0, y: 0, width: 2203, height: 819),
                                       maxTile: 640, overlap: 0.2,
                                       imageBounds: CGRect(x: 0, y: 0, width: 2448, height: 2048))
        XCTAssertFalse(tiles.isEmpty)
        for tile in tiles {
            XCTAssertLessThanOrEqual(tile.width, 640.001, "tile \(tile) overflows the model input")
            XCTAssertLessThanOrEqual(tile.height, 640.001, "tile \(tile) overflows the model input")
        }
    }

    func testHigherOverlapShrinksTheStride() {
        let region = CGRect(x: 0, y: 0, width: 2000, height: 700)
        let bounds = CGRect(x: 0, y: 0, width: 2000, height: 2000)
        let wideOverlap = YOLODetector.tiles(in: region, maxTile: 640, overlap: 0.3, imageBounds: bounds)
        let narrowOverlap = YOLODetector.tiles(in: region, maxTile: 640, overlap: 0.2, imageBounds: bounds)
        XCTAssertGreaterThanOrEqual(wideOverlap.count, narrowOverlap.count)
        for tile in wideOverlap {
            XCTAssertLessThanOrEqual(tile.width, 640.001)
            XCTAssertLessThanOrEqual(tile.height, 640.001)
        }
    }

    func testTilesAreClampedToImage() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let tiles = YOLODetector.tiles(in: bounds, maxTile: 640, overlap: 0.2, imageBounds: bounds)
        for tile in tiles {
            XCTAssertGreaterThanOrEqual(tile.minX, -0.001)
            XCTAssertGreaterThanOrEqual(tile.minY, -0.001)
            XCTAssertLessThanOrEqual(tile.maxX, 1000.001)
            XCTAssertLessThanOrEqual(tile.maxY, 1000.001)
        }
    }

    func testAdjacentTilesOverlap() {
        // 1000×400 → cols ceil(1000/457)=3, rows 1 → three tiles in one row, each
        // neighbour pair overlapping so a surfer on a seam appears whole in at
        // least one tile.
        let tiles = YOLODetector.tiles(in: CGRect(x: 0, y: 0, width: 1000, height: 400),
                                       maxTile: 640, overlap: 0.2,
                                       imageBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(tiles.count, 3)
        for index in 0..<(tiles.count - 1) {
            XCTAssertGreaterThan(tiles[index].maxX, tiles[index + 1].minX,
                                 "tiles \(index) and \(index + 1) do not overlap")
        }
    }
}
