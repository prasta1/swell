import CoreGraphics
import Foundation
import ImageIO

/// A bundled positive control for the detector, so "does the model actually find
/// people?" can be answered without a cam.
///
/// The Santa Cruz cams cannot answer it: every lineup person they show measures
/// 6–17 px tall, and this model's floor is roughly 22 px, so a *correct* detector
/// reads 0 on them. The reference frame here is a genuinely packed lineup shot
/// from close enough that surfers are 80–225 px, which puts the model well inside
/// its comfort zone. It ships in the bundle and is never sampled — it is not a
/// spot, so it adds no rows to the menu and no samples to history.
///
/// The check is two-way on purpose. Reading a crowd only proves the model fires;
/// reading zero on a strip of the same frame that has no people in it also proves
/// the water-region filter works and that the count is not just "everything scores".
enum DetectorSelfCheck {
    /// Identity for the sidebar entry that opens this view, deliberately not a
    /// `Spot` id so nothing in the registry, sampler, or history can pick it up.
    static let selectionID = "detector-self-test"
    static let rowName = "Detector self-test"

    static let referenceResource = "bondi-lineup"

    /// Measured with the shipped model at the app's default 0.25 cutoff:
    /// the crowd region reads 10 people at avg confidence 0.83. These bounds sit
    /// far under that so the check stays stable across a macOS/Vision update,
    /// while still being impossible to hit without real detection.
    static let minCrowdCount = 8
    static let minCrowdConfidence = 0.6

    /// The whole frame; every surfer in the reference sits inside it.
    static let crowdRegion = WaterRegion(points: [
        NormalizedPoint(x: 0, y: 0), NormalizedPoint(x: 1, y: 0),
        NormalizedPoint(x: 1, y: 1), NormalizedPoint(x: 0, y: 1)
    ])

    /// Attribution for the bundled reference frame. It ships in the app, so the
    /// CC-BY credit has to be visible somewhere users will see it rather than only
    /// in a repository file. Source: Commons file 30926927634.
    static let referenceCredit =
        "Reference frame: “Surfers Bondi Beach” © Tony Hisgett, CC BY 2.0 — commons.wikimedia.org/wiki/File:Surfers_Bondi_Beach_(30926927634).jpg"

    /// The open water across the top 12% of the frame — no people anywhere in it.
    static let emptyRegion = WaterRegion(points: [
        NormalizedPoint(x: 0, y: 0), NormalizedPoint(x: 1, y: 0),
        NormalizedPoint(x: 1, y: 0.12), NormalizedPoint(x: 0, y: 0.12)
    ])

    enum Failure: Error, CustomStringConvertible {
        case referenceFrameMissing

        var description: String {
            switch self {
            case .referenceFrameMissing:
                return "The reference frame \(referenceResource).jpg is not in the app bundle."
            }
        }
    }

    struct Outcome: Equatable {
        var crowd: Detection
        var empty: Detection
        var passed: Bool
    }

    static var referenceURL: URL? {
        Bundle.main.url(forResource: referenceResource, withExtension: "jpg")
    }

    static func referenceFrame() throws -> CGImage {
        guard let url = referenceURL,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw Failure.referenceFrameMissing
        }
        return img
    }

    /// Runs both passes on `detector`. Throws `Failure` or whatever the detector
    /// itself throws, so a broken model surfaces as an error rather than a quiet 0.
    static func run(on detector: SurferDetector) throws -> Outcome {
        let frame = try referenceFrame()
        let crowd = try detector.count(in: frame, region: crowdRegion)
        let empty = try detector.count(in: frame, region: emptyRegion)
        return Outcome(crowd: crowd, empty: empty,
                       passed: (crowd.count ?? 0) >= minCrowdCount
                            && crowd.confidence >= minCrowdConfidence
                            && (empty.count ?? 0) == 0)
    }
}
