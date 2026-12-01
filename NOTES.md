# Swell — Working Notes

Surf crowd-monitoring menubar app for Santa Cruz. **Shipping on `main`** — builds,
runs, warning-free; 56 deterministic tests green.

---

## Status — 2026-12-01

**Detector: YOLO11n → YOLO26n** (FP16, NMS-free one-to-one head). `YOLODetector`
now decodes the raw `[1, 300, 6]` array itself, undoes its own letterbox pad, reads
the input size from the model, and runs on `.cpuAndNeuralEngine` (3.1 ms/tile vs
9.4 ms CPU-only). The padded tile is now capped at `maxTilePx`.

**Detector self-test** — `Resources/bondi-lineup.jpg` (CC BY 2.0, credit shown in
the app) is a positive control for the question the Santa Cruz cams can never
answer: a `count=0` there is usually *correct*, because every lineup person those
cams show is 6–17 px tall and the measured floor at the 0.25 cutoff is ~22 px. The
control reads 10 people at avg conf 0.83 whole-frame, 10 at a 0.45 cutoff, and 0 on
an open-water strip. Headless in `Tests/DetectorSelfCheckTests.swift` (4 tests); by
eye in the cam viewer under **Diagnostics → Detector self-test**. It is not a spot
— no sampling, no storage, and `DetectorSelfCheck.selectionID` is excluded from
`viewableSpots`.

**Verified in the running UI** — captured the cam viewer over the self-test: pass
badge, "crowd 10 surfers, avg conf 0.83 · empty strip 0", boxes on the surfers, the
dashed strip, and the credit line all render; the Diagnostics section is in the
sidebar; picking a spot still loads its live frame and polygon, so the
`@Observable` selection rewrite did not disturb the spot path.

### Deferred from the 2026-12-01 ML survey
- **FoundationModels image input** (`Attachment(_ cgImage:)`) is macOS 27-only, so a
  VLM counting route needs a raised deployment target — deferred.
- **MLX-LM is two majors behind**: `mlx-swift-lm` pinned at revision `2.31.3` vs
  `3.33.0`; 3.x adds `MLXVLM`. Left alone — the title generator is text-only.
- **Steamer Lane is not live**: `bNLy-XXYxcw` reports `isLiveNow: false` and
  `maxresdefault_live.jpg` serves a byte-identical 2017 poster, so the sampler can
  record it as a live crowd count. Needs a real live-stream id or a guard.

---
## Status — 2026-06-25 (previous session)

App is well past MVP. On `main` now:

**Core (initial build):** MenuBarExtra UI, GRDB history, SpotRegistry (10 spots),
YOLO CoreML crowd counting, NDBC/NOAA/NWS conditions, SolarClock daylight gate,
launch-at-login, onboarding window.

**This session's work (PRs #2–#4 merged):**
- **Calendar "Surf Escape"** — Settings popover (gear icon): calendar picker,
  LLM title-backend selector (Static / MLX), "Test" button. Persists last-used
  duration (T14). Permission-denied state with "Open Settings" button + duration
  in the success toast (T13). Full-width "Go Surf" button, even footer spacing.
- **Conditions fixes** — Tide and Wind were blank. Tide now uses station **9413450**
  (Monterey) + `date=today`, picking the prediction nearest *now* (9413745 has no
  predictions; `begin_date=today` was invalid). Wind now parses the real
  `/forecast/hourly` shape (string speed + compass `windDirection` → degrees).
- **Cam Viewer window** (PR #2) — `NavigationSplitView`: sidebar of spots + the
  selected feed. Live HLS via `AVPlayer`; snapshot stills auto-refresh. Opened
  from a right-click row context menu (**View Live Cam** / **Open Cam in Browser**).
- **Detection overlay** (PR #3) — **Live / Detections** toggle in the window.
  Detections mode shows a frozen analyzed frame with the water-region polygon +
  per-surfer boxes + count, and a **Re-analyze** button.
- **Tiled detection / recall fix** (PR #4) — region is split into overlapping
  tiles capped at `maxTilePx`, detected per tile, merged with NMS. The
  "1 → 16 detections" figure was measured with the old yolo11n export before the
  padded tile was capped; on today's frames the water regions are empty, so the
  count is 0 from both models. Detection runs off the main actor (sampler +
  overlay). Tunables in `YOLODetector`: `maxTilePx`, `tileOverlap`, `mergeIoU`,
  `minConfidence`.

**This session's work (2026-06-25, on `main`):**
- **YouTubeSource** — new `FrameSource` impl that fetches the live thumbnail at
  `i.ytimg.com/vi/{ID}/maxresdefault_live.jpg` (updates ~30s, no API key needed).
  Throws `unreachable` only when *every* suffix 404s. **Corrected 2026-12-01:** the
  Steamer Lane video (`bNLy-XXYxcw`) reports `isLiveNow: false` (a 2017 recording),
  yet `maxresdefault_live.jpg` answers 200 with a **static poster** that never
  changes (byte-identical 45s apart), so the sampler can record a 2017 frame as a
  live crowd count. Either point the spot at a real live-stream id, or have the
  sampler refuse YouTube frames whose stream is offline.
- **Steamer Lane unlocked** — `spots.json` updated with Surfline's public YouTube
  live stream (`bNLy-XXYxcw`; publicly viewable without a Surfline account).
  `surfValue` changed `locked → good`; rough water region set (needs tuning).
  Pleasure Point / The Hook / Capitola remain locked — no non-Surfline public cam
  exists for them after exhaustive search.
- **CamViewerView** — YouTube spots with real URLs now appear in the cam-viewer
  sidebar (`play.rectangle` icon); Live/Detections toggle enabled; `YouTubeFeedView`
  shows the refreshing thumbnail; Re-analyze and "Open in Browser" both work.
- **Login-item guard** — `SMAppService.mainApp.register()` now gated behind
  `#if !DEBUG` so DerivedData builds stop registering as login items.

---

## ▶ Next steps (resume here)

1. **Steamer Lane cam source.** Verified visually 2026-12-01 (GUI capture over the
   detector self-test: pass badge, boxes on the lineup, dashed empty strip, credit
   line, Diagnostics in the sidebar; a spot selection still loads its live frame and
   polygon). What is left is the `isLiveNow: false` static-poster problem.
2. **Steamer Lane water region tuning.** The current region
   `[[0.05,0.35],[0.95,0.35],[0.95,0.82],[0.05,0.82]]` is a rough estimate. Open
   the cam viewer → Steamer Lane → Detections → Re-analyze on a real daytime frame
   and adjust the polygon to exclude cliff/sky, focus on the lineup.
3. **Surfer-specific detector tuning — needs a lineup frame.** On 2026-12-01 both
   Dream Inn cams (Cowells c2, Main Beach c1) show an empty lineup at 1.8 ft @ 9 s
   and `count=0` is correct, not a detector failure; the strongest hit in the
   Cowells water region was a foreground seagull (COCO class 14), rejected by the
   `person` filter. The Steamer Lane YouTube endpoint serves a **static poster**,
   not a ~30s thumbnail, so it can't be used for live counts — it did work as a
   positive control (people on the rock: yolo26n finds 2 merged at 0.25). If a
   future frame with a real lineup still under-detects, sweep `maxTilePx` down (the
   guide has the measured curve) and `minConfidence` with it — but the floor is
   target size, not model capacity: ~22 px at the 0.25 cutoff versus the 6–17 px
   these cams deliver, so a bigger model cannot fix it (`yolo26s` with
   `yolo export model=yolo26s.pt format=coreml nms=False imgsz=640 half=True` needs
   no code change, since the input size is read from the model, but the pixels are
   simply not there). See "The Real Limit" in the guide; the cheap win is
   fine-tuning `yolo26n` on a few hundred labelled frames from these cams, which
   keeps every flag and the decode path intact.
4. **HD Relay cam #7** location still unconfirmed; not bundled.
5. **Housekeeping** — plan-doc checkboxes in `docs/superpowers/plans/` are stale
   (work done); `CHANGELOG.md` has duplicate `0.6969-beta` / `1.0.0` entries.

---

## Dev workflow (tribal knowledge)

- **Build:** `xcodebuild build -project Swell.xcodeproj -scheme Swell -destination 'platform=macOS'`
- **Deterministic tests** (skip the live-cam/network integration suites):
  ```
  xcodebuild test -project Swell.xcodeproj -scheme Swell -destination 'platform=macOS' \
    -skip-testing:SwellTests/FrameSourceIntegrationTests \
    -skip-testing:SwellTests/CowellsImageCaptureTests \
    -skip-testing:SwellTests/CowellsInferenceTests \
    -skip-testing:SwellTests/ForcedDaylightSamplerTests
  ```
  Those four hit live cams and fail offline; the other 56 are deterministic.
- **New source/test files require `xcodegen generate`** (`project.yml` → the
  generated `Swell.xcodeproj`, which is gitignored). Editing existing files does not.
- Swift 5.9 mode; build is currently **warning-free** (keep it that way).

---

## Reference

### Decisions locked in
| Question | Decision |
|---|---|
| Core mode | Continuous monitoring + history (trends, "busier than usual") |
| Monitor host | Always-on Mac (no NAS, no cloud) |
| Interface | macOS menubar app; iOS maybe later |
| Cam sources | Strictly public cams only. Surfline direct API excluded. YouTube Live now included via public thumbnail endpoint (no auth needed). |
| "Busy" metric | Surfers in the water (count in a per-cam water region) |
| Counting engine | Local YOLO via Core ML, tiled inference over the water region |

### Cam list (bundled in `Resources/spots.json`)
| Spot | Type | Surf value |
|---|---|---|
| **Cowells** (Dream Inn cam2) | JPEG snapshot | **GOOD — real lineup** |
| Main Beach · Wharf (Dream Inn cam1) | JPEG snapshot | low signal (mostly beach) |
| **Seacliff · Aptos** | HLS | OK beachbreak |
| SC Wharf | HLS | low signal |
| Walton Lighthouse · Seabright | HLS | low signal |
| **Pajaro Dunes** | HLS (HD Relay) | OK beachbreak |
| **Steamer Lane** | YouTube live thumbnail (`bNLy-XXYxcw`) | **GOOD — point break lineup**; stream was offline 2026-12-01, endpoint serves a static poster |
| Pleasure Point / The Hook / Capitola | — | **locked, no public cam** |

### ⚠️ Coverage gap
Pleasure Point, The Hook, and Capitola have no publicly accessible cam outside
Surfline's paid service. No community YouTube streams found after exhaustive search.
Steamer Lane is now covered via Surfline's public YouTube channel (no subscription
required). Water region for Steamer Lane needs real-world tuning. As of 2026-12-01
that video is not live, so the cam yields a static 2017 poster instead of a current
frame — see the YouTubeSource note above.

### Specs / plans
- Design spec: `docs/superpowers/specs/2026-06-17-swell-design.md`
- Initial plan: `docs/superpowers/plans/2026-06-17-swell.md`
- Calendar Surf Escape plan: `docs/superpowers/plans/2026-06-18-calendar-surf-escape.md`

## CV/ML landscape survey — 2026-12-01

Answered when the detector was still YOLO11n; the switch to YOLO26n is now done.

- **Ultralytics**: YOLO26 (announced Jan 2026) supersedes YOLO11 — NMS-free
  end-to-end head, no box decode, DFL removed, lighter than YOLOv12; that is the
  switch this session made. v8.4.131 added `format="coreai"` (`.aimodel`, FP32 +
  optional FP16) for YOLO26, but it is unusable here: `CoreAI.framework` in the
  macOS 27 SDK targets `arm64e-apple-macos27.0` and lists `allowable-clients`
  (BNNS, CoreAI*, MetalPerformanceShadersGraph), so a third-party app on a 14.0
  deployment target cannot link it. `format="coreml"` stays the correct path.
  Latest lib is ~8.4.224.
- **Vision (macOS 27 SDK, Xcode 27)**: no new detector. 54 headers, and the
  WWDC26 object-detection demo still builds on `VNDetectHumanRectanglesRequest`
  plus the instance-mask requests we already have — `VNGeneratePersonInstanceMask
  Request` is `macos(14.0)`, `VNGeneratePersonSegmentationRequest` `macos(12.0)`.
  Nothing text-prompted ships locally (`FromText`/`TextPrompt` appear in no
  header); `_Vision_FoundationModels` exposes only `BarcodeReaderTool` and
  `OCRTool` as model tools. So open-vocabulary "surfer" stays third-party.
- **FoundationModels**: `Attachment(_ cgImage:)` etc. is `macOS 27.0+` only — the
  deployment target is 14.0, so a `@Generable` "count the surfers" prompt is not
  available without raising it. That would also drop the AGPL model entirely.
- **MLX**: `mlx-swift` `from:"0.20.0"` resolves to **0.33.0**; `mlx-swift-lm`
  revision `2.31.3` is **two majors** behind `3.33.0` (Nov 17). 3.x adds
  `MLXVLM` vision models (Qwen3.8 VLM) — a second on-device counting route that
  would take a cam frame as input. Untouched here: the title generator only
  needs text and the pin works.
- **Alternatives if the COCO `person` class stays weak**: RF-DETR (ICLR 2026,
  DINOv2 backbone, fine-tunes well on a small custom "surfer" set), Grounding
  DINO 1.5 / DINO-X and SAM3 (Oct 2025, text-promptable) for open-vocabulary
  "surfer"/"surfboard" — all heavier than yolo26n and none of them CoreML
  friendly at cam-frame cadence. A fine-tuned YOLO26n on labelled Santa Cruz cam
  frames is the cheap win; AGPL still applies to Ultralytics weights.
- **GRDB**: `from:"7.0.0"` resolves to 7.12.1 (Nov 30) — no action.
