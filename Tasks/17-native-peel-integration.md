# 17 Mobile flexible cord and progressive peel

[Back to TASKS.md](../TASKS.md)

Status: Implemented, provider runtime verification pending. See the [validation guide](../docs/validation.md#progressive-peel).

Complexity: High

The whole-route variant described in this original task was later retired. The current public option is `drag.preview.style: "peel"`.

## Objective

Ship the current whole-route flexible cord and reversible progressive peel on Google Maps Android, MapKit, and Google Maps iOS. Use the C++ model from [task 15](15-peel-cuts-and-release.md) after [task 16](16-rename-shared-core.md) moves it to `core/`. Restore the full route on every terminal path.

## Non-goals

- Sticky release, grip, fill, anchor limits, and tuning props. These belong to [tasks 18](18-sticky-grip-and-fill.md) and [19](19-native-sticky-integration.md).
- Curved previews on rotated or tilted views, geodesic routes, dashed routes, translucent routes, or standalone pin drags.
- Haptics, post-release animation, a custom GPU renderer, or React-driven frame updates.

## Read before editing

- [Architecture](../docs/architecture.md), [Android](../android/AGENTS.md), and [iOS](../ios/AGENTS.md) rules.
- [Nitro spec](../src/MapSurface.nitro.ts) `DragPreview` and `RouteDrag`, plus [public API](../src/index.tsx) `validatePreview`, `validateRoutes`, and `resolveRoutePreviews`.
- `core/PeelDrag.hpp` after task 16, the [release frame guide](../lab/peel-viewer/README.md#progressive-release), the [JNI adapter](../android/src/main/cpp/PeelDragJni.cpp), [Kotlin bridge](../android/src/main/java/com/margelo/nitro/mapssession/PeelDragBridge.kt), and [Swift bridge](../ios/PeelDragBridge.swift).
- [SurfaceDrag](../android/src/main/java/com/margelo/nitro/mapssession/SurfaceDrag.kt) `begin`, `dispatchTouch`, `draw`, and `finish`. [HybridMapSurface](../android/src/main/java/com/margelo/nitro/mapssession/HybridMapSurface.kt) `applyRoutes` and `SurfaceHost`.
- [MapDragGesture](../ios/MapDragGesture.swift) `handle`, `draw`, `finish`, and `close`. [MapPresenter](../ios/MapPresenter.swift) projection and camera methods. [AppleMapPresenter](../ios/AppleMapPresenter.swift) and [GoogleMapPresenter](../ios/GoogleMapPresenter.swift) route reconciliation and styling.
- [Validation guide](../docs/validation.md) and [Expo example](../example/App.tsx).

## Current behavior to preserve

Preserve the 400 ms long press, hit order, route IDs, drop marker IDs, offsets, standalone pin behavior, and offset coordinates in `onDrag`. The app owns persistent features. Simple preview drawing continues on the current path. Whole-route flexible keeps both endpoints fixed and can cross the original path. Progressive peel uses the viewer's initial free span and endpoint limits and reattaches as the pin returns. Repeated targets produce the same frame.

Layered strokes use separate routes with the same coordinates and different IDs. The wider background has a lower `zIndex` and no `drag` config. Hide, cut, and restore only the selected foreground route by ID. Keep the background on its original path throughout the drag.

## Steps

1. Add `DragPreview.style?: 'simple' | 'flexible'`, defaulting to `'simple'`. Add `DragPreview.progressiveRelease?: boolean`, read only for flexible routes and defaulting to `false`. Whole-route cord and progressive peel are settings of the same public style. Permit a flexible route to omit both `anchors` and `anchorMarkerIds`. Its route endpoints supply both the curved limits and the simple fallback origins. Keep the existing exclusive anchor requirement for simple routes and preserve standalone pin config. Regenerate bindings with `npm run nitrogen`.
2. At drag begin, use the actual provider camera pose and route style. A flat, north-up camera and a solid, opaque foreground qualify. Tilt, rotation, dashes, translucency, or an unusable startup snapshot select simple for that drag. Gesture-enable props are independent of eligibility. Reuse hit-test projections where practical. Pass the same original point order to C++ in display points. Android converts between view pixels and display points at the bridge. Keep interior anchors out of flexible hit eligibility and cancellation.
3. Extend the private Kotlin/JNI and Swift/C++ adapters for `peelReleaseOutputBytes`, `peelReleaseStart`, `peelReleaseStep`, and `peelReleaseDestroy`. Reuse one native-order output buffer per active session and run the first step at the initial offset target. Decode the active cubics, pin, seam coordinates, and original source ranges. Use the existing flexible adapter for the whole-route cord. Preserve the lab frame layout and model behavior.
4. Give the provider ownership of the original foreground and any retained pieces. Whole-route flexible hides the entire foreground after the preview covers it. Progressive peel replaces the middle with the active cubics and keeps the original vertices outside the seams. Unproject each exact screen seam with the provider and append or prepend it to the corresponding retained slice. Use the same screen point for the active path. Preserve the foreground's stroke and rank. Reuse Google Maps pieces with `setPoints` on Android and `path` on iOS. On MapKit, replace only the affected temporary `MKPolyline` overlays at their original level and order. Skip empty held pieces.
5. Update the model with the touch target and reuse the latest result for drawing. Coalesce rendering and provider updates to display cadence. Whole-route flexible and the current progressive model need no continuous frame loop. On Android, stage the latest frame from `dispatchTouch` and submit the route change from the draw handoff. If an SDK change must be posted, guard it with the session, route, and frame identity and discard it after a newer frame or teardown. On iOS, apply the path without implicit animation. Publish new coverage before removing old coverage. Draw the freed span before shortening the retained route, and extend the retained route before withdrawing the active span on reattachment. Check both directions on each provider because the SDK and preview can present on different frames.
6. Draw with `Path.cubicTo` and `CGMutablePath.addCurve`. Use the foreground's resolved stroke width and color for the replacement path so centerline-to-centerline seams preserve both visible edges. Use butt caps at cut ends where available and preserve the visible outer caps. Clip at the viewport. Keep the existing image or dot at the offset target and use each model's existing connector geometry. Restore the original foreground and remove retained pieces on end, cancel, route removal or replacement, provider change, or detach. Invalidate queued changes before restoring.
7. Let the example select Simple, Flexible cord, or Progressive peel. Include a layered foreground/background route and keep the multiple draggable routes check separate. Document the public settings, fallback, and layering in `docs/api.md`. Record provider ownership and available verification in `docs/architecture.md` and `docs/validation.md`.

## Rules

Map SDK, UIKit, and Android view work stays on the UI thread. The coordinator owns the model session and buffer. Cancel and restore if the active snapshot becomes invalid, including camera or viewport change, changed foreground geometry or drag style, an additional pointer, or detach. Keep public events on the existing touch path. Report start, steady move, and seam-changing frame costs separately.

## Tests

- A flat, north-up surface supports both flexible settings even with gesture flags enabled. Actual rotation or tilt, a dashed route, and a translucent stroke each fall back to a simple preview from the route endpoints.
- Both settings work without drag anchors. Whole-route flexible holds its endpoints on a long pull across the original path and creates no retained pieces. Progressive peel preserves the viewer's initial free span, endpoint limits, and reversal. A held target stays still. Check fractional cuts on sparse routes and source indices on routes with duplicate vertices.
- A layered route keeps its wider background at the original geometry throughout, including after release or cancellation. Check for gaps, steps, and blank frames on both peel and reattachment. Verify default and zero offsets and the cord-to-pin connection.
- End or cancel before a pending route update runs, then start another drag or detach. The old update cannot change the restored route. Verify the first normal tap afterward and unchanged standalone pin and simple preview events.
- Compare the native release bridge with the shared fixture and profile a long decoded route on a device. Record start, steady move, and seam changes separately, including whether interaction sustains 60 fps.

## Validation

- Run `npm run nitrogen` and `npm run typecheck` at the root. From `example/`, refresh with `npm ci --install-links` and run `npm run typecheck`.
- Run `pwsh -File lab/run-cpp-tests.ps1` and the Android and Swift bridge smoke checks for both geometries. Run the Android example via `npm run android` in `example/`.
- Build and run the Apple-only and Google-enabled iOS examples on a Mac using [the validation guide](../docs/validation.md#ios). Record unavailable builds, simulators, devices, or API keys as not run. Keep compile and runtime results separate.

## Completion criteria

All providers build with one shared model. Device coverage records whole-route flexible, reversible peel, straight fallback, restoration, and seam behavior separately. The public API, example, and validation docs agree. Mobile sticky work can proceed using the same route handoff.

## Commit

`feat: integrate flexible cord and progressive peel on mobile`
