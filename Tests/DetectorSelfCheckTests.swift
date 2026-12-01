import Testing
import Foundation
import CoreGraphics
@testable import Swell

/// The one test that proves the bundled model can detect people at all.
///
/// Every Santa Cruz cam reads 0 surfers because the people in their water are
/// 6–17 px tall, below this model's ~22 px floor — so a cam-based test can never
/// distinguish "pipeline broken" from "the water is genuinely empty". This control
/// uses a bundled reference frame of a packed lineup, with surfers 80–225 px, where
/// the model scores 10 detections at avg confidence 0.83 on the shipped defaults.
@Suite("Detector self-test on bundled control", .timeLimit(.minutes(2)))
struct DetectorSelfCheckTests {

    @Test("Reference frame ships in the bundle and decodes")
    func referenceFrameIsBundled() throws {
        let frame = try DetectorSelfCheck.referenceFrame()
        // Large enough that the lineup people stay well above the ~22 px floor.
        #expect(frame.width >= 1280)
        #expect(frame.height >= 1024)
    }

    @Test("Real detector counts the crowd and finds nothing in the empty strip")
    func detectorPassesBothPasses() async throws {
        let detector = try YOLODetector()
        // Tiled inference over a 1600px frame is several model calls.
        let outcome = try await Task.detached(priority: .userInitiated) {
            try DetectorSelfCheck.run(on: detector)
        }.value

        #expect((outcome.crowd.count ?? 0) >= DetectorSelfCheck.minCrowdCount,
                "only \(outcome.crowd.count ?? 0) people found on a frame that clearly shows them")
        #expect(outcome.crowd.confidence >= DetectorSelfCheck.minCrowdConfidence,
                "crowd avg confidence \(outcome.crowd.confidence) too low")
        #expect((outcome.empty.count ?? 0) == 0,
                "the empty strip found \(outcome.empty.count ?? 0) people, so the region filter is not working")
        #expect(outcome.passed)

        // Boxes the UI draws must match the count it reports.
        #expect(outcome.crowd.boxes.count == outcome.crowd.count)
        for box in outcome.crowd.boxes {
            #expect(box.width > 0 && box.height > 0)
            #expect(box.maxX <= 1.0 && box.maxY <= 1.0)
        }
    }

    @Test("Threshold sweep stays stable, so the pass is not a knife-edge")
    func crowdSurvivesHigherCutoffs() async throws {
        let detector = try YOLODetector()
        let frame = try DetectorSelfCheck.referenceFrame()
        var counts: [Int] = []
        for cutoff: Float in [0.25, 0.35, 0.45] {
            let detection = try await Task.detached(priority: .userInitiated) {
                try detector.count(in: frame, region: DetectorSelfCheck.crowdRegion,
                                   minConfidence: cutoff)
            }.value
            counts.append(detection.count ?? 0)
        }
        // Measured: 10 / 10 / 10. Requiring 7 still leaves real headroom.
        #expect(counts.allSatisfy { $0 >= 7 }, "counts dropped across cutoffs: \(counts)")
    }

    @Test("Shrinking the frame costs detections, which is the cam problem")
    func smallTargetsLoseDetections() async throws {
        let detector = try YOLODetector()
        let frame = try DetectorSelfCheck.referenceFrame()
        // Measured on the shipped model at the 0.25 default: the full 1600px frame
        // reads 10 people; the same scene at 400px wide, where surfers fall from
        // ~150 px to ~30-60 px, reads 6. Tiling upscales small regions so the loss
        // is partial rather than total, but it is the same mechanism that empties
        // the Santa Cruz cams, whose water people are 6-17 px.
        let shrunk = scaled(frame, toWidth: 400)
        let big = try detector.count(in: frame, region: DetectorSelfCheck.crowdRegion)
        let small = try detector.count(in: shrunk, region: DetectorSelfCheck.crowdRegion)
        #expect((big.count ?? 0) >= DetectorSelfCheck.minCrowdCount)
        #expect((small.count ?? 0) <= 7,
                "count should fall as people shrink, got \(small.count ?? 0) vs \(big.count ?? 0)")
    }

    /// Aspect-preserving resize to `targetWidth` — the kind of downscale a cam
    /// applies before the frame ever reaches the detector.
    private func scaled(_ image: CGImage, toWidth targetWidth: Int) -> CGImage {
        let width = targetWidth
        let height = Int((Double(image.height) * Double(targetWidth) / Double(image.width))
            .rounded())
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
