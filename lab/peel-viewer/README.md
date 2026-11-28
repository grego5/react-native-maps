# Progressive peel replay viewer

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

## Progressive release

Gray shows the held route. Blue shows the free span. The pin follows the offset target, and the peeled spans reattach as the pin gets closer.

Exported traces include `mode release` immediately after `peel 1`. Traces without a mode line use progressive peel too.

The release preview treats the route endpoints as its limits. Both fronts start 24 display points from the grab where possible and advance continuously along the route once the pin distance exceeds the initial offset plus 25 percent of peeled arc length. Returning the pin reattaches the fronts smoothly. Away from route endpoints, each lifted leg leaves its held seam tangentially along a secant-smoothed route direction, limits its inward handle by the anchor gap and upcoming corners, straightens over convex peaks, bows around an intruding opposite U-turn, and straightens smoothly over the last 24 display points as a front reaches an endpoint.

The release frame returns only the two cut indices and the active lifted geometry in a 28-byte header followed by six float32 coordinates per active cubic: `uint32` active cubic count, `uint32` `leftHeldCount`, `uint32` `rightHeldStart`, `float32` pin `x/y`, and `float32` active start `x/y` (the left seam). The last cubic ends at the right seam. The caller draws the held left and right sections directly from the original route using the cut indices. Once the initial 24-point deformation blend completes, the active span emits two cubics directly; during the blend it preserves the source-derived lifted segments.

## Bridge smoke

Run the headless tests to generate `lab/build/cpp-tests/peel-release-frames.txt` from the S-curve fixture. Both native smoke checks compare against those frames. See the [validation guide](../../docs/validation.md#progressive-peel).
