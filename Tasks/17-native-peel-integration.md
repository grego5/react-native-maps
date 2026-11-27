# 17 Native route drag integration

[Back to TASKS.md](../TASKS.md)

Status: Planned

Complexity: High

## Objective

Ship selectable flexible cord and sticky peel previews on Google Maps Android, MapKit, and Google Maps iOS using the lab-verified shared engine. Keep the existing drag contract and restore the full route on every terminal path.

## Non-goals

- Flexible cord or peel on rotated or tilted views, geodesic routes, dashed routes, translucent routes, or standalone pin drags.
- Haptics, post-release animation, a custom GPU renderer, or React-driven frame updates.

## Read before editing

- [Tasks 14–16](../TASKS.md#tasks), [architecture](../docs/architecture.md), and [Android](../android/AGENTS.md) and [iOS](../ios/AGENTS.md) rules.
- [Nitro spec](../src/MapSurface.nitro.ts) `DragPreview` and [public API](../src/index.tsx) `validatePreview` and route preview resolution.
- [SurfaceDrag](../android/src/main/java/com/margelo/nitro/mapssession/SurfaceDrag.kt) `begin`, `dispatchTouch`, `draw`, and `finish`. [HybridMapSurface](../android/src/main/java/com/margelo/nitro/mapssession/HybridMapSurface.kt) `applyRoutes` and `SurfaceHost`.
- [MapDragGesture](../ios/MapDragGesture.swift) `handle`, `draw`, `finish`, and `close`. [MapPresenter](../ios/MapPresenter.swift) projection and camera methods. [AppleMapPresenter](../ios/AppleMapPresenter.swift) and [GoogleMapPresenter](../ios/GoogleMapPresenter.swift) route reconciliation and styling.
- [Validation guide](../docs/validation.md) and [Expo example](../example/App.tsx).

## Current behavior to preserve

The 400 ms long press, hit order, route IDs, drop marker IDs, offsets, standalone pin behavior, and offset coordinates in `onDrag` stay as they are. The app owns persistent features. Straight preview drawing stays on the current path.

Layered strokes use separate routes with the same coordinates and different IDs. The wider background has a lower `zIndex` and no `drag` config. Only the selected foreground route participates in hiding, cutting, and restoration. Its width defines the sticky fill's stroke-edge joins. The background stays visible on its original path for the whole gesture.

## Steps

1. Add `DragPreview.style?: 'simple' | 'flexible' | 'sticky'` with `'simple'` as the default, and `DragPreview.sticky?: StickyOptions` for `'sticky'`. Flexible cord has no mode-specific options. A flexible `RouteDrag` may omit both `anchors` and `anchorMarkerIds`. The route's first and last points provide its fixed ends. Keep the existing anchor requirement for simple and sticky. Validate finite positive `jointSpacing`, finite `resistance` in `[0, 1]`, and finite `releaseStretch > 1` for sticky. Use the lab-tuned defaults, starting from 24, 0.35, and 1.6. Regenerate bindings with `npm run nitrogen` and wire both platforms in the same task.
2. At drag begin, check the provider's actual pitch and bearing and the route's style. Use flexible or sticky only for a flat, north-up camera and a solid, fully opaque route. A tilt, rotation, dash pattern, or alpha below 1 selects `'simple'` for that drag. Gesture-enable props are independent of eligibility. Reuse hit-test projections when possible. Flexible passes the whole projected polyline to C++, keeps the first and last points fixed, and lets the grab follow the offset target's displacement from its initial position. It uses the endpoints as its straight fallback origins as well. Keep interior anchors out of flexible hit eligibility and cancellation. Sticky resolves its configured anchor limits and passes the selected span with original segment indices. It advances the cuts on release and draws the sticky grips and fill. If the projected snapshot or required cuts are invalid at startup, use `'simple'`. If an active snapshot becomes invalid, cancel and restore.
3. For sticky, add a private platform `RouteCut` carrying a source segment index and fraction. Unproject the exact screen cut with the provider, using its required coordinate units, and insert that coordinate into the retained route. Preserve the original vertices outside the cuts, route style, and overlay rank. Use the same projected cut for the cord seam.
4. Give each presenter ownership of the original route and any temporary retained pieces. Flexible hides the entire original route once the overlay covers it. It creates no retained pieces. Sticky changes cuts as links release. Google Maps Android creates the temporary pieces once and uses `setPoints` for later cuts. Google Maps iOS creates them once and updates `path`. MapKit replaces the temporary `MKPolyline` overlays at the original level when the cuts change. Restore the original and remove temporary overlays on end, cancel, feature removal, provider change, or surface release. Split static sections into extra overlays only if profiling shows route updates dominate.
5. Update C++ for each touch movement sample that can change release state. Reuse the latest path for rendering and coalesce drawing to display cadence. The spline needs no `Choreographer` or `CADisplayLink` loop.
   - Android stages the cuts on touch input. Draw the freed span before submitting the cut. If it is posted, check session and route identity before applying it and discard stale work after teardown or replacement. Clear staged cuts in `finish`.
   - iOS sets the preview path with animations disabled before calling the presenter's cut operation. Verify presentation order on each provider because the overlay and SDK can present on separate frames.
6. Use `Path.cubicTo` on Android and `CGMutablePath.addCurve` on iOS. Draw the sticky geometry in the native preview overlay and keep the existing pin or default circle at the target. Clip to the viewport. Align stroke edges at the cuts. Use butt caps at internal seams where available, and verify the outer caps when a renderer exposes only one cap style. An opaque overlap may hide antialiasing gaps after the geometry is aligned.
7. Let the example switch the orange route between all three styles. Include a layered case with a wider, non-draggable background and keep the overlapping-draggable-routes check available separately. Show the three tuning controls for sticky. Set pitch and rotation off for the comparison. Add fallback coverage with those options enabled and the actual camera moved. Document public options, fallback, and how to layer a fixed background route in `docs/api.md`. Record native ownership in `docs/architecture.md` and build, device, and performance coverage in `docs/validation.md`.

## Rules

Map SDK, UIKit, and Android view work stays on the UI thread. The native coordinator owns the session, its frame-independent input, and its teardown. Cancel on camera or viewport change, changed route geometry or mode-specific anchor inputs, an additional pointer, or detach. Keep public events on the existing touch path. Report drag-start, steady-move, and release-frame costs separately. Only move pure setup work to a worker if profiling warrants it and stale snapshots can be discarded.

## Tests

- A flat, north-up surface supports both curved previews even with gesture flags enabled. Actual rotation or tilt, a dashed route, and translucent stroke each fall back to straight dragging.
- Flexible works without configured drag anchors. The whole route becomes the cord, with no retained SDK pieces. A long pull and a crossing of the old route keep its first and last points fixed and produce no releases or sticky fill. Interior anchors do not change this. The full route returns after end and cancel.
- Drag the foreground of a layered route with both flexible and sticky. The wider background keeps its original path, style, and visibility throughout the drag, including at release and cancellation. Only the selected foreground appears in the dragged geometry. Sticky fill joins the foreground's visible stroke edge.
- Check long press, zero and default offsets, pin connector, anchor limits, no creep, first-release fill split, fractional cut alignment, and clean seams without a blank release frame.
- On Android, cancel or end after drawing the freed span but before a posted cut runs. Repeat with a new drag and with surface teardown. The old callback cannot cut the restored route.
- Check all cancellation paths and the first normal tap afterward. Compare standalone pin and straight preview events with the previous behavior. Profile a long decoded route and record whether steady and release frames sustain 60 fps.

## Validation

- Run `npm run nitrogen` and `npm run typecheck` at the root. From `example/`, refresh with `npm ci --install-links` and run `npm run typecheck`.
- Run `pwsh -File lab/run-cpp-tests.ps1` and the bridge smoke checks. Run the Android example via `npm run android` in `example/`.
- Build and run the Apple-only and Google-enabled iOS examples on a Mac using [the validation guide](../docs/validation.md#ios). Record unavailable builds, simulators, devices, or API keys as not run. Keep compile and runtime results separate.

## Completion criteria

All providers build with one shared model. Device coverage records flexible cord, peel, straight fallback, restoration, and seam behavior separately for each provider. The public API, example, and validation docs agree.

## Commit

`feat: integrate flexible cord and sticky peel previews`
