# 16 Sticky grip and fill

[Back to TASKS.md](../TASKS.md)

Status: Planned

Complexity: Medium

## Objective

Draw individual sticky grips and one joined fill before the first release. Tune the visible outlines with task 15's release state and select the initial fill shape in the viewer before provider integration.

## Non-goals

- New grip or release state for rendering, a public style toggle, a timing-based fade, or a general clipping library.
- Native map route replacement or new provider behavior.

## Read before editing

- [Task 15](15-peel-cuts-and-release.md), the shared peel result in `native/PeelDrag.hpp`, and the viewer scene in `lab/peel-viewer/`.
- [Sticky attachment illustration](assets/sticky-peel-attachment.svg) for the footprint, inward fill, and visible-edge merge.

## Current behavior to preserve

Each front owns its own pull progress. Pulling farther shrinks the grip and advances release. Easing back expands the grip before release. A stationary target does not creep or release a link.

## Steps

1. Extend the shared C++ output with the grip paths and zero, one, or two closed fill contours. Reuse the existing pull progress to shorten each footprint toward its held joint by arc length. Use the route's visible stroke edge as the fill base. Sample the current cord curve and its tangent for the merge. Offset by half the actual stroke width along the relevant normal. At corners, use the chosen stroke join contour. Preserve the side of the stroke through tight bends.
2. Build each individual fill with two inward cubic sides from its footprint to the visible cord edge. Use tangents at the merge to make the edges meet smoothly. Shorten the reach or suppress the patch if there is no room to fit it without crossing the cord. Keep stroke centerlines for the cord model and matched route joins.
3. Before the first release, build one joined contour from the two footprints and the inward-facing cord edge. Limit the connection to the parts of the cord each side can reach. Narrow it as the first grip approaches its release threshold. Easing back widens it again. At the first release, the connection reaches zero width and any remaining grip continues with its individual fill. Submit the joined contour once so the overlap does not darken.
4. Compare a near-grab shape in the viewer using the same geometry and state. Extend both sides toward the touch and pull their midpoint toward the inward-facing cord edge. Trim before the outlines cross and connect them with a narrow, tangent-matched cubic. Keep it longer along the cord than across it. Shorten it or keep separate fills if it would spill outside or self-intersect. Record the selected initial shape and the reason in the viewer.
5. Pass the route stroke width into the model and extend the private output adapters to carry the same bounded contours. Reuse the cord and footprint geometry when switching between joined and individual fills.

## Rules

The model produces fill paths from geometry and grip progress. It never changes release decisions. Platforms render the returned paths and retain ownership of the actual paints and compositing.

## Tests

- A held pull leaves footprint and join progress fixed. Easing back expands both before release.
- Straight, angled, and tight-bend cases keep the fill inside the correct visible edge at ordinary map scale. Check equal and different stroke widths for a gap, sharp corner, step, or diamond-shaped bulge.
- Asymmetric and simultaneous release cases split cleanly, with one filled contour before the split and no doubled opacity.

## Validation

- Run `pwsh -File lab/run-cpp-tests.ps1` and `pwsh -File lab/run-peel-viewer.ps1`. Export the chosen near-grab or regular case as a regression trace.
- Rerun the bridge fixture with the final bounded path layout on available native builds. Record unavailable browser or platform checks as not run.

## Completion criteria

The replay and viewer demonstrate the selected initial fill, the clean split, and correctly aligned individual fills. The bounded geometry is available to both native platforms.

## Commit

`feat: add stroke-aligned sticky grip and fill geometry`
