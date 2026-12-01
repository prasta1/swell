import Testing
import CoreGraphics
import CoreML
@testable import Swell

/// Tests the coordinate transform for the NMS-free model output: rows arrive as
/// `x1 y1 x2 y2 score class_id` in letterboxed model-input pixels, so getting
/// frame pixels back means removing the pad and dividing by the scaled content
/// extent — never by the canvas size.
@Suite("Detection geometry")
struct DetectionGeometryTests {

    private static let modelSize = CGSize(width: 640, height: 640)

    /// Builds a `[1, rows, 6]` float array and runs it through the decode, the
    /// way `detect` does for one tile.
    private func decode(_ rows: [[Float]], tile: CGRect, tilePx: CGSize,
                        frame: CGSize, minConfidence: Float = 0) throws -> [YOLODetector.ScoredBox] {
        let array = try MLMultiArray(shape: [1, NSNumber(value: rows.count), 6] as [NSNumber],
                                     dataType: .float32)
        // A fresh multi-array is uninitialized; clear it so unset rows stay empty.
        for index in 0..<array.count { array[index] = NSNumber(value: Float.zero) }
        for (row, fields) in rows.enumerated() where fields.count == 6 {
            for (column, value) in fields.enumerated() {
                array[row * 6 + column] = NSNumber(value: value)
            }
        }
        return YOLODetector.personBoxes(
            in: array, tileRectPx: tile, tilePx: tilePx, imageSize: frame,
            letterbox: YOLODetector.letterbox(imageSize: tilePx, modelSize: Self.modelSize),
            minConfidence: minConfidence)
    }

    @Test("A tile that already matches the model needs no padding")
    func squareTileHasNoPad() {
        let box = YOLODetector.letterbox(imageSize: CGSize(width: 640, height: 640), modelSize: Self.modelSize)
        #expect(box.gain == 1)
        #expect(box.padX == 0)
        #expect(box.padY == 0)
    }

    @Test("A tile 640 wide pads only vertically")
    func wideTilePadsOnlyVertically() {
        // 640×180: the height sets the scale, so content fills the canvas width
        // and there is no horizontal pad to undo.
        let box = YOLODetector.letterbox(imageSize: CGSize(width: 640, height: 180), modelSize: Self.modelSize)
        #expect(box.gain == 1)
        #expect(box.padX == 0)
        #expect(box.padY == 230)
    }

    @Test("A tile wider than the model shrinks to the model's width")
    func landscapeTileScalesByWidth() {
        let box = YOLODetector.letterbox(imageSize: CGSize(width: 800, height: 200), modelSize: Self.modelSize)
        #expect(box.gain == 0.8)
        #expect(box.padX == 0)
        #expect(box.padY == 240)
    }

    @Test("A box over the whole content spans the whole tile")
    func contentExtentIsWholeTile() {
        let tilePx = CGSize(width: 800, height: 200)
        let box = YOLODetector.letterbox(imageSize: tilePx, modelSize: Self.modelSize)
        let content = CGRect(x: box.padX, y: box.padY,
                             width: tilePx.width * box.gain, height: tilePx.height * box.gain)
        let norm = YOLODetector.normalizedRect(fromModelRect: content, tilePx: tilePx, letterbox: box)
        #expect(norm.minX == 0)
        #expect(norm.minY == 0)
        #expect(norm.width == 1)
        #expect(norm.height == 1)
    }

    @Test("Boxes stay top-left origin")
    func topLeftOriginIsKept() throws {
        // A box near the top of the tile must land at a small normalized y. The
        // Vision-observation path this replaces flipped y; the array decode must not.
        let square = CGSize(width: 640, height: 640)
        let found = try decode([[100, 20, 160, 80, 0.9, 0]], tile: CGRect(origin: .zero, size: square),
                               tilePx: square, frame: square)
        #expect(found.count == 1)
        // gain 1 and no pad, so model pixels divide straight by 640. Cast the
        // CGFloat rects to Double — `==` across the two types does not compare
        // equal in #expect even when the values print identically.
        #expect(Double(found[0].rect.minX) == 100.0 / 640.0)
        #expect(Double(found[0].rect.minY) == 20.0 / 640.0)
        #expect(Double(found[0].rect.width) == 60.0 / 640.0)
        #expect(Double(found[0].rect.height) == 60.0 / 640.0)
    }

    @Test("Only person rows above the cutoff survive")
    func filtersClassAndScore() throws {
        let square = CGSize(width: 640, height: 640)
        let found = try decode([
            [10, 10, 20, 20, 0.90, 0],   // person, kept
            [30, 30, 40, 40, 0.10, 0],   // person, under the cutoff
            [50, 50, 60, 60, 0.90, 1],   // bicycle, not a person
            [70, 70, 60, 80, 0.90, 0]    // x2 < x1: inverted, dropped
        ], tile: CGRect(origin: .zero, size: square), tilePx: square, frame: square, minConfidence: 0.25)
        #expect(found.count == 1, "got \(found.map { ($0.rect, $0.score) })")
        #expect(found[0].score == 0.90)
        #expect(Double(found[0].rect.minX) == 10.0 / 640.0)
        #expect(Double(found[0].rect.minY) == 10.0 / 640.0)
        #expect(Double(found[0].rect.width) == 10.0 / 640.0)
        #expect(Double(found[0].rect.height) == 10.0 / 640.0)
    }

    @Test("A box maps through its tile offset into full-frame coordinates")
    func tileOffsetApplies() throws {
        // The tile is the right half of a 1280×640 frame, and exactly 640 on a
        // side, so gain is 1 and no padding: the only transform left is the tile
        // offset plus per-axis normalization. The frame's width and height differ,
        // which catches a model that swaps the axes.
        let found = try decode([[160, 320, 320, 480, 0.8, 0]],
                               tile: CGRect(x: 640, y: 0, width: 640, height: 640),
                               tilePx: CGSize(width: 640, height: 640),
                               frame: CGSize(width: 1280, height: 640))
        #expect(found.count == 1)
        #expect(Double(found[0].rect.minX) == (640 + 160) / 1280.0)
        #expect(Double(found[0].rect.minY) == 320.0 / 640.0)
        #expect(Double(found[0].rect.width) == 160.0 / 1280.0)
        #expect(Double(found[0].rect.height) == 160.0 / 640.0)
    }

    @Test("A letterboxed tile gets its pad removed")
    func nonSquareTileUndoesPad() throws {
        // 1000×250 tile at y=500 in a 2000×1000 frame: gain 0.64, so the content
        // is 640×160 centered with padX 0 and padY 240. This box spans the whole
        // content vertically and its middle half horizontally.
        let found = try decode([[320, 240, 480, 400, 0.7, 0]],
                               tile: CGRect(x: 0, y: 500, width: 1000, height: 250),
                               tilePx: CGSize(width: 1000, height: 250),
                               frame: CGSize(width: 2000, height: 1000))
        #expect(found.count == 1)
        // x: (320-0)/(1000·0.64) = 0.5 of the tile → (0 + 0.5·1000)/2000
        #expect(Double(found[0].rect.minX) == 0.25)
        // y: 240 is the top of the content, so 0 of the tile → the tile's own top
        #expect(Double(found[0].rect.minY) == 0.5)
        // 160 model px wide = a quarter of the 640 content → 250 tile px, and the
        // whole 160 content height = the full 250px tile.
        #expect(Double(found[0].rect.width) == 250.0 / 2000.0)
        #expect(Double(found[0].rect.height) == 250.0 / 1000.0)
    }

    @Test("Letterboxing draws the tile centered on a gray canvas")
    func letterboxCanvas() throws {
        let tile = whiteTile(width: 400, height: 100)
        let box = YOLODetector.letterbox(imageSize: CGSize(width: 400, height: 100), modelSize: Self.modelSize)
        let canvas = try #require(YOLODetector.letterboxed(tile, letterbox: box, modelSize: Self.modelSize))
        #expect(canvas.width == 640)
        #expect(canvas.height == 640)
        // gain 1.6 → content 640×160, so padding is vertical only: (640-160)/2.
        #expect(box.padX == 0)
        #expect(box.padY == 240)
        let pixels = rgba(canvas)
        // The canvas bottom is pad, so the first buffer row is letterbox gray.
        #expect(pixels[0] == [114, 114, 114, 255])
        // The content's top edge sits at the pad line, and its bottom edge too.
        #expect(pixels[topLeft(y: 240, x: 0, height: 640)] == [255, 255, 255, 255])
        #expect(pixels[topLeft(y: 399, x: 320, height: 640)] == [255, 255, 255, 255])
        // One row past the content is pad again.
        #expect(pixels[topLeft(y: 400, x: 320, height: 640)] == [114, 114, 114, 255])
    }

    @Test("A tile with no scale letterboxes to nothing")
    func zeroGainIsRejected() {
        let tile = whiteTile(width: 8, height: 8)
        #expect(YOLODetector.letterboxed(tile, letterbox: YOLODetector.Letterbox(gain: 0, padX: 0, padY: 0),
                                         modelSize: Self.modelSize) == nil)
    }

    @Test("Malformed output shape decodes to nothing")
    func rejectsUnexpectedShape() throws {
        let array = try MLMultiArray(shape: [1, 300, 84] as [NSNumber], dataType: .float32)
        let found = YOLODetector.personBoxes(in: array,
                                             tileRectPx: CGRect(x: 0, y: 0, width: 640, height: 640),
                                             tilePx: CGSize(width: 640, height: 640),
                                             imageSize: CGSize(width: 640, height: 640),
                                             letterbox: YOLODetector.Letterbox(gain: 1, padX: 0, padY: 0),
                                             minConfidence: 0)
        #expect(found.isEmpty)
    }
}

private func whiteTile(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// RGBA bytes of a premultiplied-last 8-bit image, one array per pixel.
private func rgba(_ image: CGImage) -> [[UInt8]] {
    let bytesPerRow = image.width * 4
    var buffer = [UInt8](repeating: 0, count: bytesPerRow * image.height)
    let ctx = CGContext(data: &buffer, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return stride(from: 0, to: buffer.count, by: 4).map { Array(buffer[$0..<$0 + 4]) }
}

/// Index of a pixel given in top-left coordinates. A bitmap context reads
/// bottom-up, so the row has to be flipped to line up with the letterbox.
private func topLeft(y: Int, x: Int, height: Int) -> Int { (height - 1 - y) * 640 + x }
