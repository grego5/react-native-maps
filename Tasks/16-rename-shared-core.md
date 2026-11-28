# 16 Move shared C++ sources to `core/`

[Back to TASKS.md](../TASKS.md)

Status: Complete

Complexity: Low

## Objective

Move the shared C++ sources from `native/` to `core/` before [task 17](17-native-peel-integration.md). Keep the model, bridge, and lab behavior identical.

## Non-goals

- Changes to model algorithms, frame layouts, public props, or provider rendering.
- Moving platform adapters out of `android/` or `ios/`.

## Read before editing

- The tracked files under `native/` and the root [package manifest](../package.json).
- [Android CMake](../android/CMakeLists.txt), [JNI adapter](../android/src/main/cpp/PeelDragJni.cpp), [podspec](../ReactNativeMaps.podspec), and [Swift module map](../ios/PeelDragNative/module.modulemap).
- The [C++ test runner](../lab/run-cpp-tests.ps1), [viewer launcher](../lab/run-peel-viewer.ps1), and [validation guide](../docs/validation.md#progressive-peel).

## Current behavior to preserve

Android, iOS, WebAssembly, and the headless runner continue to compile the same model. The package continues to ship every C++ file required by its consumers.

## Steps

1. Move `PeelDrag.cpp`, `PeelDrag.hpp`, `PolylineGeometry.hpp`, and `RouteGeometry.hpp` from `native/` to `core/`.
2. Update CMake source paths, the JNI include, the podspec source and private header paths, the Swift module map header, and the npm source allowlist. Keep bridge module names and exported symbols.
3. Update both lab launchers and the C++ test includes. Update the repository map, architecture and validation guides, viewer README, and task links to current locations. Search tracked files for the old shared-source paths. Leave unrelated paths, including `react-native/` dependency names, alone.

## Rules

Make the move and its consumer path changes atomically. Keep generated bindings and geometry untouched.

## Tests

- Existing C++ geometry and replay fixtures pass from the new location.
- The viewer compiles the same source to WebAssembly. The Android and Swift bridge smoke tests still match the shared fixture.
- The packed file list contains the sources used by CMake and CocoaPods at their new paths.

## Validation

- Run `pwsh -File lab/run-cpp-tests.ps1`, build the viewer with `pwsh -File lab/run-peel-viewer.ps1`, and inspect `npm pack --dry-run`.
- Refresh the example with `npm ci --install-links`. Build the Android library and available iOS pod variants and run the bridge checks in the [validation guide](../docs/validation.md#progressive-peel). Record unavailable platform checks separately.

## Completion criteria

All consumers resolve the relocated sources and available fixture checks pass. The move can land independently of the mobile preview changes.

## Commit

`refactor: move shared C++ sources to core`
