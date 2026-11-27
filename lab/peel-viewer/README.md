# Flexible cord replay viewer

Install PowerShell 7, Python 3, and the Emscripten SDK. Activate the SDK environment so `em++` is on PATH. Run `pwsh -File lab/run-peel-viewer.ps1` from the repository root. The launcher builds the same `core/PeelDrag.cpp` used by the headless runner and serves on loopback. Use `-NoOpen` to open the printed address yourself and `-Port` to pick another port. Stop the server with Ctrl+C.

Restart the launcher after source changes, then reload the page. The local server serves fresh copies of the viewer and WebAssembly so the frame layout and its decoder stay in sync.

Change the bend to load a fixture. Use the pull slider or press the original route and drag to record a new trace. The lift control changes the next trace's target offset. Replay uses recorded time in milliseconds. Pause and Single-step let you inspect frames. Export trace saves a plain-text `.peel` file, and Open trace loads it. To check an ordinary exported trace with the headless runner, pass its path as `-Replay`.

## Replay version 1

Whitespace separates fields. Coordinates use display points and time uses nondecreasing milliseconds. The first target is the raw press plus the offset. All later targets already include the offset.

```text
peel 1
offset 0 -32
route 2
60 180
700 180
press 380 180
targets 2
0 380 148
100 430 250
```

## Model and frame layout

The fit starts with a cubic on each side of the grab. Setup splits the worst spans until the sampled route is within the two-display-point fit tolerance or the 24-cubic limit is reached. The budget is 1.5 points for knot selection and 0.5 for controls. Complex routes can exceed the tolerance at capacity. Start writes the unloaded fit and records the first offset target. Each update moves the grab by the target's displacement from that first target, so a long press leaves the route in place and the grab keeps its initial gap to the pin. The viewer draws a straight connector from the grab to the pin. Updates are a pure function of the target, with no time-based easing. The model reuses its fitted knots during updates. Each side tightens according to the increase in its anchor-to-grab distance. A shorter chord stays slack. The same tension straightens the fitted knots and shrinks their handles. The side is fully straight at four times the easing distance, which is one fifth of its resting chord with a 24-point minimum. Both sides of each knot share a tangent. A tangent can shorten to zero at a reversal, which keeps each cubic's controls ordered along its chord. A grab coincident with an endpoint can move while the corresponding anchor stays fixed.

The caller supplies a reusable 596-byte frame. The first four bytes hold the curve count as a native-order unsigned 32-bit integer. Bytes 4–19 hold grab x/y and target x/y as float32 values. The grab sits on the route at start and keeps its initial offset from the target during the drag. Each cubic then contributes six float32 values for its two controls and endpoint. The path starts at the original route's first point. Unused frame bytes are zero. Consume the frame before the next update on the same session thread.

## Bridge smoke

Run the headless runner first. It writes `lab/build/cpp-tests/peel-frames.txt` from the straight default-offset fixture. Both native smoke checks use these expected frames and the same fixture. See the [validation guide](../../docs/validation.md#flexible-cord).

## Progressive release

The viewer opens the S-curve in Progressive release mode. Gray shows the held route. Blue shows the free span. The pin follows the offset target in both directions, and released links snap back onto the original route as the pin gets closer. Choose Flexible cord to run the whole-route mode.

Release traces add a `mode release` line immediately after `peel 1`. With no mode line, old recordings replay as flexible drags. Both modes use the same target units and timestamps. The headless runner accepts either format.

The release preview treats the route endpoints as its limits. Both fronts start 24 display points from the grab where possible and advance continuously along the route once the pin distance exceeds the initial offset plus 25 percent of peeled arc length. Returning the pin reattaches the fronts smoothly. Away from route endpoints, each lifted leg leaves its held seam tangentially along a secant-smoothed route direction, limits its inward handle by the anchor gap and upcoming corners, straightens over convex peaks, bows around an intruding opposite U-turn, and straightens smoothly over the last 24 display points as a front reaches an endpoint.

The release frame returns only the two cut indices and the active lifted geometry in a 28-byte header followed by six float32 coordinates per active cubic: `uint32` active cubic count, `uint32` `leftHeldCount`, `uint32` `rightHeldStart`, `float32` pin `x/y`, and `float32` active start `x/y` (the left seam). The last cubic ends at the right seam. The caller draws the held left and right sections directly from the original route using the cut indices. Once the initial 24-point deformation blend completes, the active span emits two cubics directly; during the blend it preserves the source-derived lifted segments.
