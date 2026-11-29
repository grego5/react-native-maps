# 24 MapKit color span renderer

[Back to TASKS.md](../TASKS.md)

Status: Implemented; `RouteSpansTest` passes on Windows. Apple-only iOS build and simulator checks not run (no Mac).

## Objective

Draw `spans` on MapKit with a small `MKOverlayPathRenderer` subclass that strokes each color run of the polyline in its own color, with the route's width. Span routes are never dashed (task 20). Use it only for routes with spans; routes without spans keep `MKPolylineRenderer`. Draw the same runs in snapshots.

## Non-goals

- `MKGradientPolylineRenderer`. Its locations are fractions of drawn length and it interpolates colors.
- Google iOS (task 23) and Android (task 25).

## Read before editing

- `ios/RouteSpans.swift`: `runs` (task 23).
- `ios/AppleMapPresenter.swift`: `applyRouteChanges` (task 21), `LineStyle`, `routeStyles`, `applyStyle`, `rendererFor`, `hideDraggedRoute` and `restoreDraggedRoute` (they set `renderer.alpha`), and the snapshot route drawing.

## Current behavior to preserve

- Round caps and joins, width in display points, dashes in display points.
- `hideDraggedRoute` hides by setting the renderer's alpha, for any renderer type.
- Overlay order at `.aboveRoads`.

## Steps

1. `ios/RouteSpanRenderer.swift`:
   - `final class RouteSpanRenderer: MKOverlayPathRenderer` with `init(polyline: MKPolyline, paint: SpanPaint)`.
   - MapKit calls `draw` on background tile threads, concurrently. So:
     - Convert the polyline points with `point(for:)` once in `init` into `private let points: [CGPoint]`. Never cache lazily in `draw`.
     - `struct SpanPaint { let runs: [ColorRun]; let colors: [CGColor] }` (index from `ColorRun.color`; `-1` uses the route color, stored in `SpanPaint` as `base: CGColor`). Keep it in a private var guarded by an `NSLock`. `func setPaint(_:)` replaces it under the lock on the main thread, then calls `setNeedsDisplay()`. `draw` copies it under the lock and uses the copy.
     - `draw` reads no other mutable state. Read `lineWidth` once at the top of `draw`; it is set only before the renderer is returned from `rendererFor` and on main-thread restyles that also call `setNeedsDisplay()`.
   - Override `draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext)`:
     - For each run, build a `CGMutablePath` from the interpolated point at `run.start` through every whole index inside the run to the interpolated point at `run.end`.
     - `applyStrokeProperties(to: context, atZoomScale: zoomScale)`, then `context.setLineCap(.butt)`, `setLineDash(phase: 0, lengths: [])`, and `setStrokeColor` for the run. Stroke.
     - Fill a circle of diameter `lineWidth / zoomScale` at the first point in the first run's color and at the last point in the last run's color, so the route ends stay round while run boundaries do not overlap.
2. `AppleMapPresenter.swift`:
   - Extend `LineStyle` (renamed in task 21) with `paint: SpanPaint?` (nil when no spans).
   - `rendererFor`: when the line's style has runs, create `RouteSpanRenderer`, else `MKPolylineRenderer`. Both get the same stroke, cap, join, and hidden-alpha setup. Change `applyStyle` to take `MKOverlayPathRenderer`.
   - Restyle with spans present before and after: call `setPaint` on the live renderer.
   - Restyle that adds or removes all spans: the renderer class changes, so replace the overlay in place with a new `MKPolyline` from the stored coordinates, using the existing replacement path (insert at the old index, remove the old).
   - Snapshot: for routes with runs, stroke each run's points in its color with butt caps, and draw the end circles, using the same run splitting. Routes without spans draw as now, and set `context.setLineCap(.round)` before stroking, so a preceding span route's butt cap does not leak.
3. Add `static func points(_ points: [CGPoint], in run: ColorRun) -> [CGPoint]` to `RouteSpans.swift` (Foundation provides `CGPoint` on Windows too) and use it in both the renderer and the snapshot. It interpolates the fractional ends and includes every whole index strictly inside the run.

## Rules

- Presenter code runs on the main thread. `RouteSpanRenderer.draw` runs on MapKit's background threads and touches only `points` and a locked copy of `SpanPaint`.
- No per-frame allocation beyond the run paths. Geometry changes create a new overlay and renderer, so `points` never changes.

## Tests

- Extend `lab/test/RouteSpansTest.swift`: points (0,0), (10,0), (20,0) with run 0.5 to 1.5 return (5,0), (10,0), (15,0); run 0 to 2 returns all three points; run 1 to 2 returns (10,0), (20,0).
- Mac simulator: a span route matches the width of a neighboring solid route; the color changes at the expected point at several zooms; switching a route between spans and dashes replaces the renderer and keeps the draw order; adding and removing all spans keeps the route at its draw order; a long-press drag on a span route hides and restores it; snapshots show the colors.

## Validation

- Swift test passes. `git diff --check`.
- Apple-only iOS build and simulator checks need a Mac. Report as not run without one.

## Completion criteria

- MapKit draws spans live and in snapshots, with round route ends.

## Commit

`feat(ios): draw route color spans on MapKit`
