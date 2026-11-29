# 25 Android color spans

[Back to TASKS.md](../TASKS.md)

Status: Implemented with fractional `StyleSpan` segments. Gradle build, `RouteSpansTest`, and the device check of fractional cuts (step 4) not run.

## Objective

Draw `spans` on Android with `Polyline.spans` (`StyleSpan(color, segments)`, Maps SDK 19.1). Dashes stay on `Polyline.pattern`. Span routes are never dashed (task 20), so a line has either `spans` or `pattern`.

## Non-goals

- Changing how dashes are drawn.
- iOS.

## Read before editing

- `HybridMapSurface.kt`: `applyRouteDelta` (task 22), `parseHexColor`, `dashPattern`.
- `ios/RouteSpans.swift` `runs` for the run rules to mirror.
- Maps SDK `com.google.android.gms.maps.model.StyleSpan` and `Polyline.setSpans`.

## Current behavior to preserve

- `color`, `width`, `pattern`, and `zIndex` updates in place.

## Steps

1. `RouteSpans.kt`: `data class ColorRun(val start: Double, val end: Double, val color: Int)` and `fun colorRuns(starts: DoubleArray, pointCount: Int): List<ColorRun>`, with exactly the rules of the Swift `runs` (task 23): `pointCount < 2` returns an empty list, and `color` is the span's original index.
2. In `applyRouteDelta`, for `geometry` entries and for `restyled` entries whose `strokeColor` or `spans` changed:
   - No spans: `spans = emptyList()` when the previous route had spans, then set `color`.
   - Spans: `spans = runs.map { StyleSpan(colorOf(it), it.end - it.start) }`, where `colorOf` returns the parsed span color or the route color for `-1`. Also set `color` to the route color.
3. When a route switches from dashes to spans, set `pattern = null`; from spans to dashes, set `spans = emptyList()` before setting `pattern`.
4. Verify on a device that a fractional `segments` value cuts inside a segment (the Android docs do not say). If it does not, record it in this task's status and in `docs/api.md` (task 26), and fall back to whole-segment cuts by rounding each run boundary down.

## Rules

- UI thread only.
- Geometry changes reset spans on the new points, because spans are tied to the point list.

## Tests

- JVM test `android/src/test/.../RouteSpansTest.kt` with the same cases 1 to 6 as the Swift test in task 23.
- Device: the span checks listed in task 26.

## Validation

- `git diff --check`.
- Gradle unit tests and device checks only when the user asks; report otherwise.

## Completion criteria

- Android draws spans, switches between spans and dashes in place, and span changes do not reset points.

## Commit

`feat(android): draw route color spans`
