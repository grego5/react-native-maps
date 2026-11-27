# Route drag previews

## Goal

Move the shared C++ sources to `core/`, then ship the lab's flexible cord and reversible progressive peel on Android, MapKit, and Google Maps on iOS. Finish the sticky model and ship `'sticky'` in a later milestone.

## Constraints

- Preserve the existing straight preview, long-press hit testing, standalone pin drags, drag events, and drop coordinates.
- Curved previews support flat, north-up views of solid, opaque routes, with `'simple'` as the fallback. Flexible uses the route endpoints. The whole-route cord remains available, and its progressive peel option reattaches as the touch returns.
- The later sticky variant uses configured anchor limits, distance-driven grip and resistance, and irreversible release during the drag. A stationary touch holds its current state.
- Keep route data in the application. The native surface owns the drag session and temporary provider overlays.
- Follow [repository instructions](AGENTS.md) and the [validation guide](docs/validation.md). Report builds separately from device and simulator checks.

## Tasks

| # | Task | Outcome |
| --- | --- | --- |
| 14 | [Flexible cord model and viewer](Tasks/14-peel-drag-preview.md) | Shared spline, replay harness, and early Kotlin and Swift bridge smoke checks |
| 15 | [Progressive peel model and viewer](Tasks/15-peel-cuts-and-release.md) | Reversible endpoint-limited peel and active-only output in the lab |
| 16 | [Move shared C++ sources to `core/`](Tasks/16-rename-shared-core.md) | The same shared code builds, ships, and runs from the new path |
| 17 | [Mobile flexible cord and progressive peel](Tasks/17-native-peel-integration.md) | Simple and flexible previews, including the flexible progressive peel option, on all providers |
| 18 | [Sticky release, grip, and fill](Tasks/18-sticky-grip-and-fill.md) | Anchor-limited irreversible release and stroke-aligned fills in the lab |
| 19 | [Mobile sticky preview](Tasks/19-native-sticky-integration.md) | Public sticky preview using the provider route handling from task 17 |
