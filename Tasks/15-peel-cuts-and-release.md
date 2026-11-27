# 15 Progressive peel model and viewer

[Back to TASKS.md](../TASKS.md)

Status: Completed

Complexity: High

## Objective

Add a reversible progressive peel to the shared C++ model. The active cord replaces a growing portion of the original route as the touch pulls away and returns that portion as the touch comes back. Task 17 brings this behavior to mobile.

## Non-goals

- Public props, native release bridges, or provider rendering, which belong to [task 17](17-native-peel-integration.md).
- Configured anchor limits, resistance, irreversible releases, and sticky grip or fill, which belong to [task 18](18-sticky-grip-and-fill.md).

## Read before editing

- [Task 14](14-peel-drag-preview.md), `PeelDrag.hpp` and `PeelDrag.cpp` under `core/`, and the [progressive release guide](../lab/peel-viewer/README.md#progressive-release).
- The release frame checks in [lab/test/PeelDrag.cpp](../lab/test/PeelDrag.cpp) and the Progressive release drawing path in [viewer.js](../lab/peel-viewer/viewer.js).

## Current behavior to preserve

Each side can peel as far as the route endpoint. The initial held cuts sit 24 display points along the route from the grab where space permits. Further pull moves the cuts continuously and returning the pin reattaches the route. Equal targets yield equal frames. The whole-route flexible cord remains a separate model operation.

## Steps

1. Build an arc-length table over the projected route and retain the original source indices across duplicate consecutive points. Find the grab from the raw press and capture the initial radial pull from the offset target.
2. Evaluate both fronts from the current target. Use arc length to find the seam points and shape newly lifted spans with further pull. Preserve tangent direction through bends and straighten each leg toward its endpoint limit.
3. Emit the active cubics and the two held-range boundaries in the release frame. The viewer rebuilds held spans from the original route and the exact screen-space seams. Once the deformation blend is complete, emit the two active leg cubics directly.
4. Replay the same model from the headless runner and the viewer with `mode release` traces. Keep older traces without a mode readable as whole-route flexible traces.

## Rules

The model owns its projected snapshot. The caller owns the reusable output frame and consumes it before the next step on the same thread. Preserve the current release geometry and frame layout during mobile integration.

## Tests

- Repeated targets and common checkpoints with subdivided input produce the same geometry. Reversing toward the route reattaches the held spans.
- The release frame carries only the active span. Test the source-blended portion, the two-cubic portion, and held-range indexing when the source has consecutive duplicates.
- Sharp corners, S-curves, and opposite-leg intrusion cases preserve the expected seam and cord shape.

## Validation

Run `pwsh -File lab/run-cpp-tests.ps1` and replay the release fixtures with `pwsh -File lab/run-peel-viewer.ps1`. The lab also has a scripted Edge profile for a dense S-curve. Mobile frame time and physical input latency are task 17 checks.

## Completion criteria

The headless runner and viewer exercise the same reversible release geometry. The frame supplies enough information to reconstruct both held spans without re-emitting them from C++.

## Commit

`feat: add reversible progressive peel to the replay viewer`
