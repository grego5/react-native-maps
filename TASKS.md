# Sticky peel preview

## Goal

Build a flexible cord and sticky peel in a standalone lab, then ship `'flexible'` and `'sticky'` as selectable previews in React Native Maps using the same C++ model on Android, MapKit, and Google Maps on iOS. The existing straight preview is `'simple'`.

## Constraints

- Preserve the existing straight preview, long-press hit testing, standalone pin drags, drag events, and drop coordinates.
- Ship `'flexible'` and `'sticky'` for flat, north-up views of solid, opaque routes. Use `'simple'` for other camera poses and route styles. Flexible cord replaces the whole polyline and keeps its first and last points fixed. In sticky mode, released spans remain lifted until the drag ends.
- Drive grip and release by touch distance. A stationary touch holds its current state.
- Keep route data in the application. The native surface owns the drag session and temporary provider overlays.
- Follow [repository instructions](AGENTS.md) and the [validation guide](docs/validation.md). Report builds separately from device and simulator checks.

## Tasks

| # | Task | Outcome |
| --- | --- | --- |
| 14 | [Flexible cord model and viewer](Tasks/14-peel-drag-preview.md) | Shared spline, replay harness, and early Kotlin and Swift bridge smoke checks |
| 15 | [Peel cuts and release handoff](Tasks/15-peel-cuts-and-release.md) | Distance-based release and continuous transfer of freed route spans |
| 16 | [Sticky grip and fill](Tasks/16-sticky-grip-and-fill.md) | Stroke-aligned fills that merge and separate cleanly in the viewer |
| 17 | [Native route drag integration](Tasks/17-native-peel-integration.md) | Public simple, flexible, and sticky previews with shared provider route handling |
