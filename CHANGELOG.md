# Changelog

All notable changes to Swell are documented here.

## [Unreleased]

### Added
- `Sources/Detection/DetectorSelfCheck.swift` and the cam viewer's
  **Detector self-test** screen: a bundled reference frame of a crowded lineup
  (`Resources/bondi-lineup.jpg`, CC BY 2.0) plus `Tests/DetectorSelfCheckTests.swift`
  (4 deterministic tests). The control reads 10 people at avg confidence 0.83 on
  the whole frame, still 10 at a 0.45 cutoff, and 0 on a strip of open water with
  nobody in it — so it proves both that the model fires and that the water-region
  filter is doing the excluding. It is not a spot: nothing is sampled or stored.
- Detection floor measured and written up in `docs/tuning-guide.md`: at the shipped
  0.25 cutoff a person needs ~22 px of height in the source frame before the model
  finds them reliably. The Santa Cruz cams put lineup people at 6–17 px, which is
  why `count=0` there is normally correct rather than a broken pipeline.
- Cam Viewer: the sidebar gained a **Diagnostics** section holding **Detector
  self-test**, which runs the same detector over the bundled reference frame and
  shows pass/fail, the crowd count, the boxes, the dashed empty strip, and the
  photo credit. Selecting it goes through `DetectorSelfCheck.selectionID` — no
  network fetch, and no sample or settings are stored. `selectedSpotID` is now the
  single selection source, so the self-test and the spots share one selection and
  the detail pane stops mutating view state during body evaluation.

### Changed
- Detector model: Ultralytics YOLO11n -> YOLO26n, exported for Core ML with the
  NMS-free one-to-one head (`nms=False`, FP16). The bundle path and class are
  unchanged (`Resources/SurferYOLO.mlpackage` / `SurferYOLO`).
- `YOLODetector` decodes the raw `[1, 300, 6]` output array itself instead of
  reading Vision object-detection observations, and undoes its own letterbox pad;
  the input size is read from the model description rather than hardcoded to 640.
- Compute units switched to `.cpuAndNeuralEngine`. Measured on a 640px input: the
  FP16 YOLO26n export runs 9.4 ms per tile on CPU alone and 3.1 ms with the Neural
  Engine (~3x). The earlier FP32 YOLO11n export gained the same (10.9 -> 2.9 ms),
  so this is a Core ML ANE win, not an FP16-specific one.
- Letterbox pad gray is now built in the canvas's own color space, so the padding
  is the 114 the model was trained on instead of a gamma-converted value.
- Added `Tests/DetectionGeometryTests.swift`: 11 deterministic tests for the
  letterbox math, the array decode, and the pad canvas.

### Fixed
- Tiling now caps the **padded** tile at `maxTilePx` — the crop the model actually
  receives. The grid used to cap only the bare cell and then add `tileOverlap` on
  both sides, so at the 640 / 0.2 defaults tiles measured ~771×573 and were then
  minified to ~475px tall to fit the 640px input, shrinking distant surfers below
  what the detector can find. On the Steamer Lane frame this took yolo26n from 0
  people to 2 at the shipped 0.25 cutoff, with 3 tiles instead of 8.

## [1.0.0] — 2026-06-18

### Added
- Menubar app showing live surf conditions for Santa Cruz, CA
- Crowd count via Ultralytics YOLO11n CoreML model (`SurferYOLO.mlpackage`, stock COCO `person` class) applied to live cam frames
- Swell height and period from NDBC buoy 46042
- Tide height and direction from NOAA CO-OPS
- Wind speed and offshore/onshore classification from NWS hourly forecast
- Trend chips showing whether conditions are emptier/busier than usual
- Solar clock daylight gate — sampling only runs during daylight hours
- Sample history stored locally in SQLite via GRDB
- "Sample Now" button for on-demand refresh
- Launch at login via `SMAppService`
- Surf Escape: one-click calendar block with LLM-generated meeting title (EventKit + on-device generation)
- Cam Viewer window with live feed and detection overlay
- Interactive water-region polygon editor for tuning each spot's detection area
- Tiled detection with non-maximum suppression for improved surfer recall
- YouTube live thumbnail support for Steamer Lane cam

### Fixed
- Tide station changed to 9413450 (Monterey) with `date=today` parameter; Santa Cruz station 9413745 has no predictions
- Wind parsing updated for NWS `/forecast/hourly` API response format
- Detection now runs off-main-actor to prevent UI freezing during analysis
