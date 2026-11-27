# 19 Mobile sticky preview

[Back to TASKS.md](../TASKS.md)

Status: Planned

Complexity: High

## Objective

Expose `'sticky'` on Android, MapKit, and Google Maps on iOS using the model from [task 18](18-sticky-grip-and-fill.md) and the provider handoff from [task 17](17-native-peel-integration.md).

## Non-goals

- Changes to simple, whole-route flexible, or reversible progressive peel.
- New provider camera capabilities, a custom renderer, or time-based progress.

## Read before editing

- `DragPreview` and `RouteDrag` in the [Nitro spec](../src/MapSurface.nitro.ts) and `validatePreview` and `validateRoutes` in [the public API](../src/index.tsx).
- The sticky result defined by task 18 in `core/PeelDrag.hpp` and the mobile route handoff from task 17 in [SurfaceDrag](../android/src/main/java/com/margelo/nitro/mapssession/SurfaceDrag.kt), [HybridMapSurface](../android/src/main/java/com/margelo/nitro/mapssession/HybridMapSurface.kt), [MapDragGesture](../ios/MapDragGesture.swift), and [MapPresenter](../ios/MapPresenter.swift).
- [Sticky attachment illustration](assets/sticky-peel-attachment.svg) and the [validation guide](../docs/validation.md).

## Current behavior to preserve

Keep task 17's hit, event, offset, pin, fallback, restoration, and layered-route behavior. Existing flexible configs retain the same defaults. Sticky alone uses the configured anchor limits and keeps detached spans lifted during the drag.

## Steps

1. Add `'sticky'` to `DragPreview.style` and `sticky?: StickyOptions` for that style. Require `anchors` or `anchorMarkerIds` for sticky, as for simple. Validate finite positive `jointSpacing`, finite `resistance` in `[0, 1]`, and finite `releaseStretch > 1`. Use the task 18 defaults. Regenerate bindings and keep task 17's camera and route eligibility checks.
2. Resolve the configured anchors to route positions and project the selected span with its original segment mapping. Pass the raw press, initial offset target, foreground stroke width, and tuned options to the sticky model. Read the bounded output through the private Android and Swift bridges. Process coalesced or historical touch samples in order when present so path-dependent releases see the supplied movement path. Coalesce drawing to the display cadence.
3. Reuse the foreground replacement and restoration from task 17. Use the provider to unproject exact fractional screen cuts and retain source vertices outside them. Use the same screen seams for the preview cord. Draw the grip and fill contours returned by the model. Align stroke centerlines across route seams and use the foreground stroke edges for the fill attachment.
4. Add Sticky and its tuning controls to the example. Document configured anchors, pull behavior, layered strokes, and fallbacks in the API and validation guides.

## Rules

Keep provider mutations and model ownership on the gesture's UI thread. Cancel and restore if a configured anchor becomes invalid or moves during sticky drag. Use task 17's stale-frame guards and terminal cleanup.

## Tests

- A stationary target holds the fill and cut positions. Easing back before release expands the grip. Easing back after release keeps the detached span free.
- The joined fill shrinks and splits cleanly. Individual fills stay inside the visible active cord edge without a step, sharp join, or doubled opacity.
- Verify configured anchor limits, fractional cuts, foreground-only replacement on a layered route, simple fallback, and restoration on end and cancel for each provider. Run old simple and flexible checks as regressions.

## Validation

- Run `npm run nitrogen`, `npm run typecheck`, and `pwsh -File lab/run-cpp-tests.ps1`. Refresh and typecheck the example with `npm ci --install-links` and `npm run typecheck` from `example/`.
- Run both private bridge checks and build and exercise the Android, Apple-only iOS, and Google-enabled iOS examples as described in [validation](../docs/validation.md). Record build and device results separately and list unavailable checks.

## Completion criteria

Sticky is selectable on all providers. The viewer and mobile previews agree on release and fill behavior, and task 17's route handoff restores the foreground across all terminal paths.

## Commit

`feat: integrate sticky route drag previews on mobile`
