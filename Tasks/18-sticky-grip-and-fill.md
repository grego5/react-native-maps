# 18 Sticky release, grip, and fill

[Back to TASKS.md](../TASKS.md)

Status: Planned

Complexity: High

## Objective

Add sticky release state after [task 17](17-native-peel-integration.md) and tune it in the viewer. Sticky pulls against configured anchor limits, releases links irreversibly during the drag, and draws individual grips or one joined fill before the first release.

## Non-goals

- Changes to the reversible progressive peel or whole-route flexible behavior.
- Public props and provider rendering, which belong to [task 19](19-native-sticky-integration.md), and time-based progress or a general clipping library.

## Read before editing

- [Task 15](15-peel-cuts-and-release.md), the shared model in `core/PeelDrag.hpp` after [task 16](16-rename-shared-core.md), and the viewer scene in `lab/peel-viewer/`.
- [Sticky attachment illustration](assets/sticky-peel-attachment.svg) for the footprint, inward fill, and visible-edge merge.

## Current behavior to preserve

Keep the existing flexible and progressive release fixtures passing. In sticky, each front owns its pull progress. Pulling farther shrinks the grip and advances release. Easing back expands the grip before detachment. After detachment, the freed span stays lifted until the drag ends. A stationary target holds the shape and release state.

## Steps

### Release state

1. Prepare cumulative screen-space arc length over the selected anchor span. Use the nearest eligible anchor on each side in route order, or that route endpoint if no anchor exists on that side. Preserve original source indices and significant bends detected by total turn over a short arc-length window. Insert virtual joints on long runs. Set the first held joint at least `jointSpacing` from the grab where the span allows it. Emit cuts with original source segment index, fraction, and exact screen point for task 19.
2. Measure radial pull from each held joint to the offset target before applying resistance. Normalize by effective link length with a minimum pull floor so short links near bends do not release instantly. Start tuning at `jointSpacing = 24` display points, `resistance = 0.35`, and `releaseStretch = 1.6`. Record the floor and bend window chosen in the viewer. Retain the initial grab-to-pin gap through the first target and measure displacement from that target.
3. Traverse each movement segment to its next threshold crossing. After a release, carry the rest of the movement forward from the crossing and new joint. Stop each front at its anchor limit. A sparse input sample can release several links. Release only from displacement, and keep detached links free when the pull reverses.
4. Transfer each freed span at its current contour and blend toward the pulled spline over further touch distance. Preserve seam alignment while the newly freed section deforms. Compare a displaced-source-vertex handoff only if the sharp-bend or fast-release replays show a jump. At each anchor limit straighten that leg as it stretches. Once both fronts reach their limits, fade the grab-to-pin gap and resistance lag to zero over a further pull distance, defaulting to `jointSpacing`. Easing back reverses the fade and a stationary touch holds it.

### Grip and fill

1. Extend the shared C++ output with the grip paths and zero, one, or two closed fill contours. Reuse the existing pull progress to shorten each footprint toward its held joint by arc length. Use the route's visible stroke edge as the fill base. Sample the current cord curve and its tangent for the merge. Offset by half the actual stroke width along the relevant normal. At corners, use the chosen stroke join contour. Preserve the side of the stroke through tight bends.
2. Build each individual fill with two inward cubic sides from its footprint to the visible cord edge. Use tangents at the merge to make the edges meet smoothly. Shorten the reach or suppress the patch if there is no room to fit it without crossing the cord. Keep stroke centerlines for the cord model and matched route joins.
3. Before the first release, build one joined contour from the two footprints and the inward-facing cord edge. Limit the connection to the parts of the cord each side can reach. Narrow it as the first grip approaches its release threshold. Easing back widens it again. At the first release, the connection reaches zero width and any remaining grip continues with its individual fill. Submit the joined contour once so the overlap does not darken.
4. Compare a near-grab shape in the viewer using the same geometry and state. Extend both sides toward the touch and pull their midpoint toward the inward-facing cord edge. Trim before the outlines cross and connect them with a narrow, tangent-matched cubic. Keep it longer along the cord than across it. Shorten it or keep separate fills if it would spill outside or self-intersect. Record the selected initial shape and the reason in the viewer.
5. Pass the route stroke width into the model and extend the private output adapters to carry the same bounded contours. Reuse the cord and footprint geometry when switching between joined and individual fills.

## Rules

Prepare joints and fitted data during setup or when the held range changes. Ordinary moves update reusable output. Fill geometry reads the release state and leaves release decisions to the model. The mobile presenters own provider conversion, stroke paint, and compositing.

## Tests

- A held pull leaves footprint and join progress fixed. Easing back expands both before release.
- Virtual joints bound long links. A short link honors the pull floor. Dense gentle curves and significant bends produce stable joints while keeping their source vertices.
- Sparse and dense sampling of the same piecewise-linear pull agree on release order and geometry at common checkpoints. Sharp-bend and quick-release cases preserve the handoff. Check irreversible release, both anchor limits, grab-to-pin convergence, and easing back.
- Straight, angled, and tight-bend cases keep the fill inside the correct visible edge at ordinary map scale. Check equal and different stroke widths for a gap, sharp corner, step, or diamond-shaped bulge.
- Asymmetric and simultaneous release cases split cleanly, with one filled contour before the split and no doubled opacity.

## Validation

- Run `pwsh -File lab/run-cpp-tests.ps1` and `pwsh -File lab/run-peel-viewer.ps1`. Export the chosen near-grab or regular case as a regression trace.
- Rerun the bridge fixture with the final bounded path layout on available native builds. Record unavailable browser or platform checks as not run.

## Completion criteria

The replay and viewer demonstrate sticky release and resistance, the selected initial fill, the clean split, and aligned individual fills. The private output contains the fractional cuts and bounded geometry consumed by task 19.

## Commit

`feat: model sticky release and stroke-aligned grip fill`
