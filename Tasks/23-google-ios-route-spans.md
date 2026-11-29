# 23 Route span math and Google iOS color spans

[Back to TASKS.md](../TASKS.md)

Status: Implemented; `RouteSpansTest` passes on Windows. Google iOS build and simulator checks not run (no Mac).

## Objective

Draw `spans` on Google Maps for iOS. Add a dependency-free Swift helper `RouteSpans` that turns spans into color runs over coordinate-index positions. The wrapper rejects routes with both `spans` and `dashPattern` (task 20), so a line's `GMSPolyline.spans` holds either dashes or colors, never both.

## Non-goals

- MapKit (task 24) and Android (task 25), though MapKit reuses `RouteSpans.runs`.
- Gradients or color interpolation between spans.
- Spans in drag previews. Routes with spans use the simple preview (tasks 21 and 22).

## Read before editing

- `ios/GoogleMapPresenter.swift`: `applyRouteChanges` (task 21), `applyDashes`, `dashedRoutes`, `mapView(_:idleAt:)`.
- `ios/MapPresenter.swift`: `parseHexColor`, `MapRoute.lineColor`.
- `lab/test/DropTargetsTest.swift` for the standalone Swift test style.
- Google Maps iOS SDK 9.4 `GMSStyleSpan(style:segments:)` and `GMSPolyline.spans`.

## Current behavior to preserve

- Solid routes without spans set `strokeColor` and leave `spans` nil.
- Dashed routes keep screen-constant dashes recomputed on camera idle at the current `metersPerPoint`.

## Steps

1. `ios/RouteSpans.swift` (Foundation only, no generated types):
   - `struct ColorRun: Equatable { var start: Double; var end: Double; var color: Int }`. Positions are coordinate indexes. `color` is `-1` for the base `strokeColor`, otherwise the span index.
   - `static func runs(from starts: [Double], pointCount: Int) -> [ColorRun]`: return `[]` when `pointCount < 2`. `ColorRun.color` is always the span's original index in `starts`, even after earlier starts are dropped. Clamp each start to `0...Double(pointCount - 1)`, drop starts not greater than the previous one, emit a base run from 0 to the first start when the first start is above 0, then one run per span to the next start or the end. Drop zero-length runs. With no starts, return one base run.
2. `GoogleMapPresenter.swift`:
   - Replace `applyDashes` with `applyStyleSpans(_ spec: MapRoute, to line: GMSPolyline)`:
     - Neither: `line.spans = nil` and `strokeColor` as now.
     - Spans: `line.spans = runs.map { GMSStyleSpan(style: .solidColor(color(for: $0.color)), segments: $0.end - $0.start) }`.
     - Dashes: keep the current `GMSStyleSpans(path, styles, lengths, .rhumb)` call.
     - If both arrive anyway (only possible by bypassing the wrapper), draw the spans and ignore the dashes.
   - `dashedRoutes` keeps only dashed routes for idle recomputation. Span routes do not depend on zoom.
   - Call `applyStyleSpans` for every `geometry` entry (they carry the full style) and for `restyled` entries whose `strokeColor`, `dashPattern`, or `spans` changed.

## Rules

- Spans never change the path or `zIndex`.
- Run on the main thread, inside the presenter.
- Keep the Google import guard around everything that names `GMS*`. `RouteSpans.swift` has no guard and no SDK imports.

## Tests

Add `lab/test/RouteSpansTest.swift`, built with:

```powershell
swiftc ios/RouteSpans.swift lab/test/RouteSpansTest.swift -o lab/build/swift-tests/RouteSpansTest.exe; lab/build/swift-tests/RouteSpansTest.exe
```

Cases:

1. `runs([], 5)` is one base run 0 to 4.
2. `runs([2], 5)`: base 0 to 2, span 0 from 2 to 4.
3. `runs([0, 1.5], 4)`: span 0 from 0 to 1.5, span 1 from 1.5 to 3, no base run.
4. Out-of-order and out-of-range starts are clamped or dropped as specified, and `runs([1, 0.5, 2], 4)` gives spans with colors 0 and 2 (original indexes).
5. The run lengths of any result sum to `pointCount - 1`, and every run is longer than 0.
6. `runs([1], 1)` and `runs([], 0)` return `[]`.

`GMSStyleSpan` accepts fractional segment counts (iOS shapes guide, "Fractional segments"). Every span must have `segments > 0`, so drop zero-length runs and pieces before building spans. `strokeColor` is ignored while `spans` is set, so the base color must appear as explicit runs.

## Validation

- The Swift test passes on Windows with the local toolchain.
- `git diff --check`.
- Google-enabled iOS build and simulator check need a Mac: a purple route with `spans: [{ from: 2, strokeColor: '#007AFF' }]` turns blue at its third point; a span at 1.5 cuts mid-segment; switching the route between spans and dashes in place shows only one of them. Report as not run without a Mac.

## Completion criteria

- `RouteSpans` and its test exist and pass.
- Google iOS draws spans, and changing spans does not resend or reset the path.

## Commit

`feat(ios): draw route color spans on Google Maps`
