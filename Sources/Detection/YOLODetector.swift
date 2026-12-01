import CoreGraphics
import CoreML
import Foundation
import Vision

/// Counts people inside a cam's water region using the bundled YOLO26n Core ML
/// model (COCO `person` class), exported with the NMS-free one-to-one head
/// (`nms=False`, FP16). The model returns raw rows instead of Vision
/// observations, so the boxes are decoded here.
struct YOLODetector: SurferDetector {
    private let model: VNCoreMLModel
    /// The model's fixed image-input size, read from its description so the
    /// letterbox undo never assumes 640.
    private let modelInputSize: CGSize

    init() throws {
        let config = MLModelConfiguration()
        // Measured on this machine: 9.4 ms per 640px tile on the CPU alone, 3.1 ms
        // with the Neural Engine. The previous FP32 yolo11n export gained the same
        // (10.9 ms -> 2.9 ms), so the ANE is worth enabling at either precision.
        config.computeUnits = .cpuAndNeuralEngine
        let mlModel = try SurferYOLO(configuration: config).model
        model = try VNCoreMLModel(for: mlModel)
        let constraint = mlModel.modelDescription.inputDescriptionsByName["image"]?.imageConstraint
        modelInputSize = CGSize(width: constraint?.pixelsWide ?? 640,
                                height: constraint?.pixelsHigh ?? 640)
    }

    // MARK: - Tuning

    /// Cap on a tile's side in pixels, *including* the overlap padding — the padded
    /// tile is the crop the model receives, so bounding it keeps every crop inside
    /// the model's own input instead of being minified to fit. Keeping tiles near
    /// the input size means distant surfers aren't shrunk below what the model can
    /// find.
    static let maxTilePx: CGFloat = 640
    /// Fractional overlap between tiles, so a surfer on a seam still appears
    /// whole in at least one tile.
    static let tileOverlap: CGFloat = 0.2
    /// IoU above which two boxes (e.g. the same surfer caught in two overlapping
    /// tiles) are treated as duplicates when merging.
    static let mergeIoU = 0.45
    /// Minimum `person` confidence to keep a detection.
    static let minConfidence: Float = 0.25
    /// COCO class id for `person`, the only class this detector counts.
    static let personClassID = 0

    /// A detection box (full-frame normalized, top-left origin) with its score.
    struct ScoredBox: Equatable {
        var rect: CGRect
        var score: Float
    }

    func count(in frame: CGImage, region: WaterRegion) throws -> Detection {
        try count(in: frame, region: region, minConfidence: Self.minConfidence)
    }

    /// Same as `count(in:region:)` but with an explicit score cutoff, so tuning
    /// and diagnostics can sweep the threshold without touching the default.
    func count(in frame: CGImage, region: WaterRegion, minConfidence: Float) throws -> Detection {
        let regionRect = Self.regionRectPx(frame, region: region)
        let imageBounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let tiles = Self.tiles(in: regionRect, maxTile: Self.maxTilePx,
                               overlap: Self.tileOverlap, imageBounds: imageBounds)

        // Detect within each tile (so distant surfers fill more of the 640px
        // input), then merge across tiles with NMS so a surfer caught in two
        // overlapping tiles is only counted once.
        var scored: [ScoredBox] = []
        for tile in tiles {
            scored += try detect(in: frame, tile: tile, minConfidence: minConfidence)
        }
        let merged = Self.nonMaxSuppress(scored, iouThreshold: Self.mergeIoU)

        // Tile overlap padding can extend tiles outside the region boundary, so
        // drop any box whose center landed outside the region after mapping back
        // to full-frame coordinates.
        let w = CGFloat(frame.width), h = CGFloat(frame.height)
        let regionNorm = CGRect(x: regionRect.minX / w, y: regionRect.minY / h,
                                width: regionRect.width / w, height: regionRect.height / h)
        let inRegion = merged.filter {
            regionNorm.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
        }

        let conf = inRegion.isEmpty ? 0
            : inRegion.map { Double($0.score) }.reduce(0, +) / Double(inRegion.count)
        return Detection(count: inRegion.count, confidence: conf, boxes: inRegion.map { $0.rect })
    }

    /// Runs the model on one tile and returns its `person` boxes in full-frame
    /// normalized coordinates.
    private func detect(in frame: CGImage, tile: CGRect, minConfidence: Float) throws -> [ScoredBox] {
        guard let cropped = frame.cropping(to: tile) else { return [] }
        let lb = Self.letterbox(imageSize: CGSize(width: cropped.width, height: cropped.height),
                                modelSize: modelInputSize)
        guard let input = Self.letterboxed(cropped, letterbox: lb, modelSize: modelInputSize) else { return [] }
        let request = VNCoreMLRequest(model: model)
        // The input is already the model's own letterbox, so `.scaleFit` maps it
        // 1:1 and Vision's padding placement never enters into it — raw-array
        // outputs get no coordinate mapping from Vision, so the decode below
        // undoes the pad we control instead of one we would have to guess.
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(cgImage: input, options: [:]).perform([request])
        guard let array = (request.results as? [VNCoreMLFeatureValueObservation])?
            .first?.featureValue.multiArrayValue else { return [] }
        return Self.personBoxes(in: array, tileRectPx: tile, tilePx: CGSize(width: cropped.width, height: cropped.height),
                                imageSize: CGSize(width: frame.width, height: frame.height),
                                letterbox: lb, minConfidence: minConfidence)
    }

    /// Pixel rect of the water-region bounding box; the whole image if the
    /// region is degenerate. Detection runs inside this rect so beach/cliff
    /// people are excluded.
    static func regionRectPx(_ image: CGImage, region: WaterRegion) -> CGRect {
        let w = Double(image.width), h = Double(image.height)
        let xs = region.points.map { $0.x * w }, ys = region.points.map { $0.y * h }
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max(), maxX > minX, maxY > minY else {
            return CGRect(x: 0, y: 0, width: w, height: h)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The Ultralytics letterbox of a tile: content scaled by `gain` and centered
    /// in the square model input, leaving `padX`/`padY` of gray padding.
    struct Letterbox: Equatable {
        var gain: CGFloat
        var padX: CGFloat
        var padY: CGFloat
    }

    /// Draws `tile` centered into a `modelSize` canvas padded with the gray the
    /// model was trained on, exactly the letterbox `letterbox(imageSize:modelSize:)`
    /// describes. The canvas keeps the tile's own color space so pixel values are
    /// not remapped on the way in, and the pad gray is built in that same space.
    static func letterboxed(_ tile: CGImage, letterbox box: Letterbox, modelSize: CGSize) -> CGImage? {
        guard box.gain > 0 else { return nil }
        let space = tile.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil,
                                  width: Int(modelSize.width), height: Int(modelSize.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The gray must be built in the context's own space: CGColor(red:green:blue:alpha:)
        // is device RGB, and filling an sRGB context with it gamma-converts the
        // value, so the pad would not be the 114 the model was trained on.
        let gray = CGFloat(114) / 255
        ctx.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: modelSize.width, height: modelSize.height))
        let contentW = CGFloat(tile.width) * box.gain, contentH = CGFloat(tile.height) * box.gain
        ctx.interpolationQuality = .high
        // A bitmap context is bottom-up, so the content's top edge (box.padY from
        // the top) sits at modelSize.height - padY - contentH.
        ctx.draw(tile, in: CGRect(x: box.padX, y: modelSize.height - box.padY - contentH,
                                  width: contentW, height: contentH))
        return ctx.makeImage()
    }

    static func letterbox(imageSize: CGSize, modelSize: CGSize) -> Letterbox {
        guard imageSize.width > 0, imageSize.height > 0,
              modelSize.width > 0, modelSize.height > 0 else {
            return Letterbox(gain: 1, padX: 0, padY: 0)
        }
        let gain = min(modelSize.width / imageSize.width, modelSize.height / imageSize.height)
        return Letterbox(gain: gain,
                         padX: (modelSize.width - imageSize.width * gain) / 2,
                         padY: (modelSize.height - imageSize.height * gain) / 2)
    }

    /// Maps a box in model-input pixels (top-left origin, letterboxed) to
    /// normalized coordinates inside the source tile. The content occupies
    /// `tilePx * gain` centered in the canvas, so that — not the canvas width — is
    /// what the padding has to be removed against.
    static func normalizedRect(fromModelRect rect: CGRect, tilePx: CGSize, letterbox lb: Letterbox) -> CGRect {
        let scaleX = tilePx.width * lb.gain, scaleY = tilePx.height * lb.gain
        guard scaleX > 0, scaleY > 0 else { return .zero }
        func x(_ v: CGFloat) -> CGFloat { min(max((v - lb.padX) / scaleX, 0), 1) }
        func y(_ v: CGFloat) -> CGFloat { min(max((v - lb.padY) / scaleY, 0), 1) }
        return CGRect(x: x(rect.minX), y: y(rect.minY),
                      width: x(rect.maxX) - x(rect.minX),
                      height: y(rect.maxY) - y(rect.minY))
    }

    /// Decodes the NMS-free `[1, max_det, 6]` output — rows of
    /// `x1 y1 x2 y2 score class_id` in letterboxed model-input pixels — keeping
    /// only `person` (COCO class 0) rows above `minConfidence`, mapped through
    /// the tile into full-frame normalized coordinates.
    static func personBoxes(in output: MLMultiArray, tileRectPx: CGRect, tilePx: CGSize,
                            imageSize: CGSize, letterbox lb: Letterbox,
                            minConfidence: Float) -> [ScoredBox] {
        let shape = output.shape.map { $0.intValue }
        guard shape.count == 3, shape[2] == 6, output.dataType == .float32 else { return [] }
        let detStride = output.strides[1].intValue
        let fieldStride = output.strides[2].intValue
        let frameW = imageSize.width, frameH = imageSize.height

        var boxes: [ScoredBox] = []
        output.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: Float.self).baseAddress else { return }
            for r in 0..<shape[1] {
                let row = base + r * detStride
                let score = row[4 * fieldStride]
                let cls = Int(row[5 * fieldStride])
                guard score > minConfidence, cls == personClassID else { continue }
                let x1 = CGFloat(row[0 * fieldStride]), y1 = CGFloat(row[1 * fieldStride])
                let x2 = CGFloat(row[2 * fieldStride]), y2 = CGFloat(row[3 * fieldStride])
                // CGRect standardizes a negative extent, so an inverted row would
                // otherwise survive as a valid-looking box. Reject it outright.
                guard x2 > x1, y2 > y1 else { continue }
                let modelRect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
                let norm = normalizedRect(fromModelRect: modelRect, tilePx: tilePx, letterbox: lb)
                // Tile-normalized → full-frame normalized, both top-left origin.
                boxes.append(ScoredBox(
                    rect: CGRect(x: (tileRectPx.minX + norm.minX * tileRectPx.width) / frameW,
                                 y: (tileRectPx.minY + norm.minY * tileRectPx.height) / frameH,
                                 width: norm.width * tileRectPx.width / frameW,
                                 height: norm.height * tileRectPx.height / frameH),
                    score: score))
            }
        }
        return boxes
    }

    /// Splits `region` into an overlapping grid of tiles, each ≤ `maxTile` on a
    /// side *including* the overlap padding, clamped to the image. The padded tile
    /// is what gets letterboxed into the model input, so capping it — not the bare
    /// cell — is what keeps a crop from being minified below native scale and
    /// shrinking distant surfers past what the detector can find. A tile measures
    /// `cell × (1 + 2×overlap)`, so the cell stride is `maxTile / (1 + 2×overlap)`.
    /// Wide-short water regions yield more columns than rows.
    static func tiles(in region: CGRect, maxTile: CGFloat, overlap: CGFloat, imageBounds: CGRect) -> [CGRect] {
        guard region.width > 0, region.height > 0 else { return [] }
        let stride = maxTile / max(1, 1 + 2 * overlap)
        let cols = max(1, Int(ceil(region.width / stride)))
        let rows = max(1, Int(ceil(region.height / stride)))
        let stepX = region.width / CGFloat(cols)
        let stepY = region.height / CGFloat(rows)
        let padX = stepX * overlap
        let padY = stepY * overlap
        var rects: [CGRect] = []
        for row in 0..<rows {
            for col in 0..<cols {
                let raw = CGRect(x: region.minX + CGFloat(col) * stepX - padX,
                                 y: region.minY + CGFloat(row) * stepY - padY,
                                 width: stepX + 2 * padX,
                                 height: stepY + 2 * padY)
                let clamped = raw.intersection(imageBounds)
                if !clamped.isNull, clamped.width > 1, clamped.height > 1 {
                    rects.append(clamped)
                }
            }
        }
        return rects
    }

    /// Intersection-over-union of two rects (0 when disjoint).
    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let union = Double(a.width * a.height + b.width * b.height) - interArea
        return union > 0 ? interArea / union : 0
    }

    /// Greedy non-maximum suppression: keep the highest-scoring box, drop any
    /// box overlapping it beyond `iouThreshold`, repeat.
    static func nonMaxSuppress(_ boxes: [ScoredBox], iouThreshold: Double) -> [ScoredBox] {
        var candidates = boxes.sorted { $0.score > $1.score }
        var kept: [ScoredBox] = []
        while !candidates.isEmpty {
            let best = candidates.removeFirst()
            kept.append(best)
            candidates.removeAll { iou(best.rect, $0.rect) > iouThreshold }
        }
        return kept
    }
}
