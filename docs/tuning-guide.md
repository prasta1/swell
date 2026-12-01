# Swell Detection Tuning Guide

This document explains how to tune the YOLO detector for better surfer detection.

## Quick Start

### 1. Analyze Current Setup
```bash
# Report the measured frame size, water-region crop and tile grid for a spot
./scripts/tune-detection.swift cowells

# Omit the spot id to walk every unlocked spot
./scripts/tune-detection.swift
```

Snapshot cams only — HLS and YouTube spots are skipped, since pulling a frame from
those needs the app's `HLSSource` / `YouTubeSource`. If `swift` on your PATH is older
than 5.5 (a swiftly toolchain can shadow Xcode's), run it as `xcrun swift
scripts/tune-detection.swift` instead.

### 2. Run the App and Test Visually
1. Build and run Swell
2. Right-click a spot → "View Live Cam"
3. Click "Detections" in the toolbar
4. Click "Re-analyze" to see current detection
5. Click "Edit Region" to adjust water region polygon
6. Click "Save Region" when satisfied

## Detector Parameters (in YOLODetector.swift)

| Parameter | Current | Description | Tuning Tips |
|---|---|---|---|
| `maxTilePx` | 640 | Cap on a tile *including* the overlap padding — this is the crop the model sees | Lower it so each crop covers less of the frame and people fill more of the input |
| `tileOverlap` | 0.2 | Overlap between adjacent tiles | Increase if surfers are missed at tile boundaries |
| `mergeIoU` | 0.45 | IoU threshold for duplicate removal | Decrease if same surfer counted multiple times |
| `minConfidence` | 0.25 | Default minimum score to keep a detection | Decrease to catch more borderline detections. Overridable per call — see below |

## Water Region Analysis

### Cowells (2448×2048)
- **Current region**: `[[0.05,0.45],[0.95,0.40],[0.95,0.75],[0.05,0.80]]`
- **Crop size**: 2203×819 pixels (large!)
- **Tiles**: 5×2 = 10 tiles at the 640 cap (was 8 when the cap only bounded the cell)
- **Issue**: Wide crop may include too much beach area

### Steamer Lane (1280×720)
- **Current region**: `[[0.05,0.35],[0.95,0.35],[0.95,0.82],[0.05,0.82]]`
- **Crop size**: 1152×338 pixels
- **Tiles**: 3×1 = 3 tiles at the 640 cap
- **Status**: The region covers the rock where the lineup sits; on the live thumbnail
  (people visible on the rock) yolo26n finds 2 of them at the 0.25 default.

## Tuning Recommendations

### For Surfers in Lineup (smaller/distant)
If detections are missing surfers in the water:

1. **Try a lower confidence threshold.** This one is a parameter, not just a constant —
   pass it per call without touching the default:

   ```swift
   try detector.count(in: frame, region: region, minConfidence: 0.15)
   ```

   To see the whole curve at once, run the sweep in `DetectionDiagnosticsTests`:

   ```bash
   xcodebuild test -project Swell.xcodeproj -scheme Swell -destination 'platform=macOS' \
     -only-testing:SwellTests/DetectionDiagnosticsTests
   ```

   If the count is flat across the sweep, the threshold is not your bottleneck — the water
   region or tile size is. Change `YOLODetector.minConfidence` only once a sweep shows a
   value you want as the new default.

2. **Lower `maxTilePx`.** A tile is letterboxed *down* to the model's 640px input,
   so any tile wider than that cap minifies its content and shrinks a distant
   surfer past what the detector can find. `tiles(in:maxTile:overlap:)` caps the
   **padded** tile — the crop the model actually receives — so at the default 640
   with 0.2 overlap the cell stride is `640 / 1.4 ≈ 457`. Until that cap was
   enforced the same defaults handed the model 755×473 Steamer tiles, scaled down
   to 640×401, a further ~1.18× shrink on every person.

   Steamer Lane frame (1280×720, region 1152×338, cutoff 0.25, yolo26n against the
   previous yolo11n export, merged then filtered to the water region). `cap` is
   `maxTilePx`; the last row is the pre-fix grid, where `maxTilePx` bounded only
   the bare cell:

   | cap | tiles | tile size | yolo26n people | yolo11n people |
   |---|---|---|---|---|
   | 640 (default) | 3 | 537×473 | 2 (avg 0.44) | 0 |
   | 512 | 4 | 403×473 | 1 (avg 0.56) | 2 (avg 0.99) |
   | 448 | 8 | 403×236 | 2 (avg 0.47) | 1 (avg 0.81) |
   | 320 | 12 | 268×236 | 2 (avg 0.31) | 0 |
   | 640 cell, pre-fix | 2 | 755×473 | 0 | 0 |

   ```swift
   static let maxTilePx: CGFloat = 448  // Default: 640
   ```

   Cost is inference per frame: 8 tiles instead of 3. Going below 448 buys more
   tiles, not more recall — the 320 cap keeps the same 2 people at lower scores.
   Pair a lower cap with a lower `minConfidence` when the crops are small: at 0.15
   the same frame recovers 3 people at a 448 cap (avg 0.38).

3. **Widen overlap** if surfers are missed at boundaries:
   ```swift
   static let tileOverlap: CGFloat = 0.3  // Default: 0.2
   ```

### For Beach Cams (low signal)
If you see false positives from beachgoers:

1. **Narrow the water region** to focus on water only
2. **Keep confidence at 0.25** to filter false positives
3. **Consider marking as `lowSignal`** in spots.json if consistently poor

## The Real Limit: Target Size, Not the Model

Before tuning any knob, be sure the model is even able to see the people. It is.
Measured on a crowded lineup where surfers are 80–225 px tall, the shipped
`yolo26n` finds 10 people at avg confidence 0.83 at the default 0.25 cutoff, and
still 10 at 0.45. The same model on the Santa Cruz cams reads 0 — and that is
correct, because those cams put everyone in the water at 6–17 px tall.

Person height in the **source frame**, at the default cutoff:

| Height | Result |
|---|---|
| under ~18 px | nothing reliable; the best hits score 0.3–0.4 |
| ~22 px and up | 0.7–0.9 — the model is comfortable |
| 80 px and up | 0.8–0.96, and the count holds even at a 0.45 cutoff |

So the ~22 px floor, not `minConfidence` and not `maxTilePx`, is what limits these
cams. Dropping the threshold to 0.15 buys a few noise boxes and still misses most
of the lineup; a bigger model (`yolo26s`) does not change the floor either, because
the input is still 640 px and the pixels simply are not there.

The two levers that actually matter for small targets:

1. **A closer camera.** Nothing else makes 6 px people detectable.
2. **A fine-tuned model.** COCO `person` was labelled on upright people at normal
   focal lengths, not on a seated surfer on a board seen from 200 m. Fine-tuning
   `yolo26n` on a few hundred labelled frames from these cams keeps every flag and
   this decode path intact.

### Confirming the Model Without a Cam

`Resources/bondi-lineup.jpg` is a bundled reference frame of a packed lineup, and
`Sources/Detection/DetectorSelfCheck.swift` runs the shipped detector over it twice:
the whole frame, which must read ≥ 8 people at ≥ 0.6 avg confidence, and the top 12%
strip of open water, which must read 0. Passing both proves the model fires *and*
that the water-region filter is what excludes beach and cliff people.

It is in the cam viewer under **Diagnostics → Detector self-test**, so it is
checkable by eye: boxes over the surfers, a dashed outline over the empty strip, and
the credit line for the photo. The same assertions run headless in
`Tests/DetectorSelfCheckTests.swift` — 4 deterministic tests, no network, no cam
dependency. The frame is not a spot, so it never enters `spots.json`, the menu, or
history.

## Alternative Models

The bundled model is `yolo26n` — Ultralytics YOLO26 nano, COCO-pretrained, exported
for Core ML with the NMS-free one-to-one head (`nms=False`) and FP16 weights. It
outputs raw `[1, 300, 6]` rows (`x1 y1 x2 y2 score class`), which `YOLODetector`
decodes itself; there is no NMS-pipeline head and no Vision object-detection
output.

If it consistently under-detects:

1. **Try `yolo26s`** (larger, more accurate but slower)
2. **Try `yolo26m`** (even larger, best accuracy)
3. Keep the same export flags, so the decode in `YOLODetector` still applies:
   ```bash
   yolo export model=yolo26s.pt format=coreml nms=False imgsz=640 half=True
   ```
   The image input size is read from the model description, not hardcoded, so a
   different `imgsz` needs no code change.

A bigger model is not the main lever: `person` is a COCO class, and a seated surfer
 on a board seen from a cam 200 metres away is not what that class was labelled on.
 Fine-tuning `yolo26n` on a few hundred labelled frames from these cams is the cheap
 win, and it keeps every flag and this decode path intact.

Open-vocabulary detectors (RF-DETR, Grounding DINO 1.5, SAM3) can be prompted with
"surfer" or "surfboard" instead, but none of them run at cam-frame cadence through
Core ML on a 14.0 deployment target, and Ultralytics weights keep the repo AGPL.

## Testing Changes

```bash
# Run all tests
xcodebuild test -project Swell.xcodeproj -scheme Swell -destination 'platform=macOS' \
  -skip-testing:SwellTests/FrameSourceIntegrationTests \
  -skip-testing:SwellTests/CowellsImageCaptureTests \
  -skip-testing:SwellTests/CowellsInferenceTests \
  -skip-testing:SwellTests/ForcedDaylightSamplerTests

# Run detector-specific tests
xcodebuild test -project Swell.xcodeproj -scheme Swell -destination 'platform=macOS' -only-testing:SwellTests/TilingTests
```

## Save Water Region Changes

When tuning via the Cam Viewer:
1. Edit region in the UI
2. Click "Save Region"
3. For permanent changes, copy the points into `Resources/spots.json`

The saved regions are stored in UserDefaults under `com.peregrine.Swell.waterRegionOverrides`.