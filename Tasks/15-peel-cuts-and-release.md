# 15 Peel cuts and release handoff

[Back to TASKS.md](../TASKS.md)

Status: Release without resistance in the viewer. Sticky release work remains.

Complexity: High

## Objective

Extend task 14's model so the active cord replaces a growing portion of the route as the touch releases held links. Verify the release sequence and shape handoff in the lab.

## Release without resistance

The lab's Progressive release mode uses endpoint limits and regular arc-length joints. The pin starts lifting the small free span while held pieces remain on the original route. The model advances each cut independently and gives newly released material further finger travel before deforming it. The S-curve replay checks continuity, repeated targets, reversal, and geometry at common checkpoints with subdivided input. On the return, the release-only mode uses a closer threshold to snap links back onto the original route.

This milestone uses the existing private flexible bridge for Task 14 and a separate release frame in the lab. Configured anchor limits, bend-based joints, grip and resistance, and the native release bridge are still part of the remaining task.

## Non-goals

- Sticky fill, map SDK overlays, public props, and changes to the existing straight preview.
- Gravity and collision handling. Sticky release stays irreversible. The release-only preview can reattach spans as the pin returns.

## Read before editing

- [Task 14](14-peel-drag-preview.md) and the resulting `native/PeelDrag.hpp`, `native/PeelDrag.cpp`, and `lab/peel-viewer/`.
- [Lab instructions](../lab/AGENTS.md) and [drag behavior](../docs/api.md#surface-methods-and-events).

## Current behavior to preserve

The first target keeps the route shape. The cord stays connected to the offset pin. Preserve task 14's flexible mode with the whole polyline replaced and its first and last points fixed. Only sticky mode uses the configured drag anchors as peel limits, advances the cuts, and tracks grip and release progress. Replays and ordinary moves use the same bounded model storage.

## Steps

1. Extend the shared model to build a cumulative arc-length table in display points over the selected anchor span. Preserve the anchor limits and significant bends. Detect bends using total turn over a small arc-length window and skip adjacent noisy samples. Insert virtual joints when spans exceed target spacing. Keep the original vertices for rendering.
2. Represent each cut by source segment index and fraction. Select the nearest limiting anchor on each side of the grab in route order, using the route end for a side with no anchor. Select the nearest initial held joint at least `jointSpacing` from the grab along the route, or use the limit if no joint qualifies. Preserve source indices when the caller provides only the selected span. Add left and right cuts and grip progress to the private result. Keep the C++ header and private Kotlin, Swift, and viewer adapters in sync when that result changes.
3. Give each peel front independent state. Measure radial pull from its held joint to the offset target before applying resistance. Normalize by an effective link length with a floor for short links. Start tuning with `jointSpacing = 24` display points, `resistance = 0.35`, and `releaseStretch = 1.6`. Record the floor and turn window chosen in the viewer. Easing the pull reverses progress before detachment. Time and repeated identical targets leave both fronts unchanged.
4. Traverse each input movement segment to the next threshold crossing. Advance a front by one prepared joint at that crossing and evaluate the remainder from the new joint and crossing position. Stop at the anchor limit. A fast sample can release several links if it crosses their thresholds. Keep releases irreversible for the drag. Compare different sampling rates along the same piecewise-linear path so sampling differences do not silently change the input geometry.
5. On release, transfer the newly freed span at its current contour and preserve the stroke seam within the documented tolerance. Use its original route slice and bounded fitted data, then blend toward the pulled spline using further touch distance. Hold the transferred shape at a stationary touch. Use the viewer to compare the spline with displaced source vertices only if the release replay exposes a jump. A time-based particle solver requires a separate design decision if both bounded approaches fail.
6. At a boundary anchor, straighten the corresponding free leg as it stretches. When both fronts reach their limits, fade the original grab-to-pin gap and resistance lag to zero over a further pull distance, starting at the second arrival. Default that distance to `jointSpacing`. Easing back reverses the blend. The pin and drop target stay unchanged.

## Rules

Prepare joints and fitted route data during setup or when a held range changes. Ordinary moves update bounded path data in place. The model emits cuts and geometry. Provider conversion and SDK route handling belong to task 17.

## Tests

- A long straight segment gains virtual joints. A densely sampled gentle curve keeps a sensible joint count. Significant bends and the anchor limits survive, including cuts within a source segment.
- A short link near a bend cannot release before the floor. A stationary pull and a pull easing back do not release links.
- Replay a long pull in flexible mode. The whole cord bends and follows the target with the polyline start and end fixed throughout the drag. Include interior anchors in the fixture and check that they do not limit the flexible cord.
- Sparse samples crossing several thresholds and 60 Hz and 120 Hz replays of the same path agree on release order and geometry at common checkpoints within the documented tolerance.
- In sharp-bend and quick-release replays, the freed span holds its pre-release shape and the cord stays continuous across the old path. After both anchors are reached, verify grab-to-pin convergence, reversal, and stationary hold.

## Validation

- Run `pwsh -File lab/run-cpp-tests.ps1` and replay the release fixtures using `pwsh -File lab/run-peel-viewer.ps1`.
- Rerun the private bridge fixture where its output layout changed. Record unavailable browser, native build, or simulator checks as not run.

## Completion criteria

The viewer and tests agree on fractional cuts, bounded output, release order, and release-shape continuity. No map presenter work is required to observe these results.

## Commit

`feat: peel the active cord across distance-driven route cuts`
