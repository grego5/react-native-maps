# 14 Flexible cord model and viewer

[Back to TASKS.md](../TASKS.md)

Status: Completed

Complexity: High

The standalone model and viewer are complete. iOS pod builds remain unverified.

## Objective

Build a shared C++ flexible cord and an interactive viewer that uses the same code as the headless replay tests. Prove the private Android and iOS bridge with one fixture before adding provider rendering.

## Non-goals

- Progressive peel belongs to [task 15](15-peel-cuts-and-release.md). Sticky release and fill belong to [task 18](18-sticky-grip-and-fill.md).
- Public API and map SDK integration, which task 17 adds for both flexible cord and peel.
- A physics library, custom renderer, or time-integrated solver.

## Read before editing

- [Architecture](../docs/architecture.md) and [lab instructions](../lab/AGENTS.md).
- [Native geometry example](../core/RouteGeometry.hpp) and [C++ test runner](../lab/run-cpp-tests.ps1).
- [MapDragGesture](../ios/MapDragGesture.swift) and [SurfaceDrag](../android/src/main/java/com/margelo/nitro/mapssession/SurfaceDrag.kt) for offset and touch event ownership.
- [Android library target](../android/CMakeLists.txt), [JNI registration](../android/src/main/cpp/OnLoad.cpp), [podspec](../ReactNativeMaps.podspec), and its [Swift–C++ settings](../nitrogen/generated/ios/ReactNativeMaps+autolinking.rb). Check the published source allowlist in [package.json](../package.json).

## Current behavior to preserve

- The press selects the grab before the offset is applied. The target offset defaults to `{ x: 0, y: -32 }`. A zero offset follows the finger.
- The flexible cord replaces the entire polyline in the viewer. The first and last route points stay fixed. The cord can cross its old path freely.

## Steps

1. Add `core/PeelDrag.hpp` and `core/PeelDrag.cpp`. Use the raw press, projected route in display points, and first offset target `T₀` to establish the session. Locate the nearest point `G` on the route under the press. The start frame exposes the unloaded fit. Each drag frame moves the grabbed point by the target's displacement from `T₀`, so the long press leaves the route in place. A straight connector joins the grab to the pin. Both sides of the cord meet at the grab, and the route ends stay fixed. Updates are a pure function of the target, with no time-based easing.
2. Start with one cubic per side with a shared tangent at the grab. Use the original span to initialize the shape. Reserve a bounded number of extra cubics for important bends. Shorten the handles as the pull increases and verify that easing back avoids kinks and loops. Record curve capacity and the screen-space tolerance used to compare the initial fit with the original route. Try direct control points first. Use [Schneider’s fit](https://github.com/erich666/GraphicsGems/blob/master/gems/FitCurves.c) as a reference only if the straight, sharp-bend, or S-curve fixtures miss that tolerance. Run fitting at setup and reuse the results during moves.
3. Add replay fixtures under `lab/test/fixtures/peel/` and a C++ test in `lab/test/`. Extend the runner to link the shared implementation for these tests and keep existing tests working. Use one documented, diffable replay format with projected points, press, timestamped offset targets, and options. Both the viewer and headless runner must consume recordings made by the viewer.
4. Add a viewer under `lab/peel-viewer/` and a launcher at `lab/run-peel-viewer.ps1`. Compile the same C++ sources with Emscripten to `lab/build/peel-viewer/`, serve the viewer on loopback, and render the cubic commands in a browser canvas. Expose pull and bend controls, original-route reference, pause, single-step, replay, and trace export. Preview changes must exercise the production geometry through the WebAssembly adapter. Document the launch command and prerequisites in the viewer directory.
5. Expose private `start`, `step`, and `destroy` operations over an opaque session with a bounded output buffer. Add one fixture that invokes them before gesture integration:
   - Android registers a thin adapter in the existing `JNI_OnLoad` and compiles the shared model in the current CMake target. Allocate one native-order direct `ByteBuffer` per session. Verify the address and capacity at start. Hold a JNI global reference until destroy. Publish the curve count and bounded 32-bit path coordinates in a documented layout. Reuse the buffer on every update.
   - iOS imports the private header in Swift using existing C++ interop. Compile into the Apple subspec shared by both variants. Verify import and link before wiring gestures. Add a thin C wrapper if a supported iOS configuration cannot use the direct import.
   - Include the new production C++ files in the npm manifest. Confirm the packed package contains what CMake and the podspec reference. Keep viewer dependencies out of the published package.

## Rules

C++ owns the session snapshot and bounded model storage. The caller owns the output buffer and consumes it before the next write. Use a single thread per session. Leave Nitro specs and public drag events unchanged.

## Tests

- The unloaded start frame preserves the original span within the documented fit tolerance.
- The polyline start and end stay fixed and both sides of the cord meet at the grab, which follows the target's displacement, through a sharp bend, an S-curve, and a trace that crosses the original path. Test zero and default offsets.
- A long route stays within the reserved output capacity. An undersized Android buffer fails cleanly and repeated create and destroy cycles release the buffer.
- Kotlin and Swift produce the same fixture geometry as the headless C++ run.

## Validation

- Run `pwsh -File lab/run-cpp-tests.ps1` and `pwsh -File lab/run-peel-viewer.ps1`. Export and replay a trace from the viewer.
- Run `npm pack --dry-run` and inspect the source list. Refresh the example's installed package with `npm ci --install-links` before the native checks in [validation](../docs/validation.md).
- Check the Android bridge and Apple-only and Google-enabled iOS builds. Record unavailable toolchains, providers, and runtime checks as not run. A Windows Swift compile does not substitute for the iOS pod builds.

## Completion criteria

The headless tests and viewer use the same bounded C++ model. The viewer records a reproducible trace. The private native smoke results and any unavailable build variants are recorded, with existing runtime behavior preserved.

## Commit

`feat: build a shared flexible cord model and replay viewer`
