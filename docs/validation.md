# Validation

## Bindings and TypeScript

From the package root:

```sh
npm ci
npm run nitrogen
npm run typecheck
node lab/test/featureChanges.test.ts
```

Install or refresh the local package from `example/` after regenerating bindings or changing library source:

```sh
npm ci --install-links
npm run typecheck
```

## Standalone geometry tests

On Windows, with PowerShell 7 and Clang on PATH, run from the package root:

```powershell
pwsh -File lab/run-cpp-tests.ps1
```

The runner compiles and runs the sources in [`lab/test/`](../lab/test/). It writes executables to `lab/build/cpp-tests/`.

The route span math runs with the local Swift toolchain:

```powershell
swiftc ios/RouteSpans.swift lab/test/RouteSpansTest.swift -o lab/build/swift-tests/RouteSpansTest.exe; lab/build/swift-tests/RouteSpansTest.exe
```

## Progressive peel

Run `pwsh -File lab/run-cpp-tests.ps1` for the shared model and `pwsh -File lab/run-peel-viewer.ps1` for the browser. See the [viewer guide](../lab/peel-viewer/README.md) for trace export and replay. The headless runner writes the expected smoke frames to `lab/build/cpp-tests/peel-release-frames.txt`.

After refreshing the example, build the library and smoke APK from `example/android` with `./gradlew :react-native-maps:assembleDebug :react-native-maps:assembleDebugAndroidTest -PreactNativeArchitectures=arm64-v8a` (use `gradlew.bat` on Windows). From the repo root, install the smoke APK and supply the shared fixture and expected frames. Use the ABI that matches the device.

```powershell
adb install -r example/node_modules/react-native-maps/android/build/outputs/apk/androidTest/debug/react-native-maps-debug-androidTest.apk
$fixture = [Convert]::ToBase64String([IO.File]::ReadAllBytes('lab/test/fixtures/peel/s-release.peel'))
$frames = [Convert]::ToBase64String([IO.File]::ReadAllBytes('lab/build/cpp-tests/peel-release-frames.txt'))
adb shell "am instrument -w -e fixture '$fixture' -e frames '$frames' com.margelo.nitro.mapssession.test/com.margelo.nitro.mapssession.PeelDragSmoke"
```

For a standalone Swift bridge check on Mac, from the repo root after the C++ tests:

```sh
xcrun clang++ -std=c++20 -c core/PeelDrag.cpp -o lab/build/cpp-tests/PeelDrag.o
xcrun swiftc -cxx-interoperability-mode=default -Xcc -std=c++20 -I ios/PeelDragNative ios/PeelDragBridge.swift lab/peel-viewer/PeelDragSmoke.swift lab/build/cpp-tests/PeelDrag.o -o lab/build/cpp-tests/PeelDragSmoke
lab/build/cpp-tests/PeelDragSmoke lab/test/fixtures/peel/s-release.peel lab/build/cpp-tests/peel-release-frames.txt
```

Task 14 coverage includes passing C++ tests, a Chrome trace exported and replayed headlessly, an Android ARM64 debug build and bridge smoke on a Samsung SM-G998U, and the standalone Swift fixture on Windows. Apple-only and Google-enabled iOS pod builds and simulator or device checks were not run. Use the Routes controls to select Simple or Progressive peel. Test layered foreground restoration and the multiple draggable routes toggle separately. Check a flat, north-up camera with gestures enabled, actual rotation and tilt, dashed and translucent foreground fallback, fractional cuts in both directions, and cancellation during a queued update. Profile startup, steady movement, and seam changes separately on device.

Task 17 passed the root and example TypeScript checks, shared C++ tests, Android ARM64 debug build and installation, the Android fixture on a Samsung SM-G998U in both modes, and both standalone Swift bridge fixtures on Windows. MapKit and Google Maps iOS builds and visual checks are pending. The Mac runner returned an unknown-profile error. Native start, steady-move, and seam-changing frame costs are unmeasured.

## Android

With the example dependencies installed, set `GOOGLE_MAPS_ANDROID_API_KEY` in the build environment and run `npm run android` from `example/`. The example exercises marker prop updates, surface remounting, projection, and snapshots.

To check native reattachment, place `MapSurface` directly in a stack screen configured to detach inactive screens while keeping them mounted. Push another screen, then go back without resizing the map. Verify that the map fills the screen again and that readiness, features, and taps return. Repeat the round trip with the same mounted screen.

Start Metro separately with `npm run start` or `npm run starte` (LAN), both on port 8088. Use `npm run android:emulator` for an x86_64 emulator, or `npm run android:release` to assemble an ARM64 release APK. The debug commands install to a matching online device when available. Pass `-- -Device SERIAL` to select a device. With the map open, `npm run android:lifecycle` checks that the process survives backgrounding and resuming. Verify the map still responds on the device.

[`lab/android-check/`](../lab/android-check/) is an optional Gradle harness that includes the library and Nitro dependency directly. It checks library compilation without installing or launching the example. It depends on the local Android toolchain and the root React Native Gradle plugin dependency.

The camera math has JVM unit tests in `android/src/test/`. Run them through the example project after refreshing the installed package:

```sh
cd example && npm ci --install-links
cd android && ./gradlew :react-native-maps:testDebugUnitTest
```

The `lab/android-check` harness does not run them: its Android Gradle plugin needs Gradle 9.5, and its React Native codegen task looks for `@react-native/codegen` under `lab/`. The Swift camera math has no test target. It is dependency free and mirrors the Kotlin formulas.

## iOS

On a Mac, install the example dependencies and run `npm run ios` from `example/` for MapKit. For a Google-enabled build, set `GOOGLE_MAPS_IOS_API_KEY` before Expo prebuild and CocoaPods installation. Rebuild the app after changing the native provider configuration. The Google-enabled app starts on Google Maps and exposes a provider switch. Set `EXPO_PUBLIC_PROVIDER=apple` when bundling to start with MapKit instead.

## Runtime checks

For a change that affects the surface or interaction, check the relevant provider for readiness and rendering, marker and route taps, projection and snapshots, and detach and reattach. For gesture changes, also check normal panning, route and standalone pin drag, interruption by camera movement or another finger, and a normal tap immediately after cancellation.

Open **Test controls** for Surface, Options, Camera, Markers, Routes, Hits, and Events. Work through this checklist per provider. G-A is Google Maps on Android, G-i is Google Maps on iOS, and MK is MapKit.

**Options**
- [ ] Start in light mode and dark mode; the unstyled map matches the system appearance (all).
- [ ] Change system appearance while the map is mounted; confirm whether it updates in place or requires remounting/reattaching (all).
- [ ] Hide POIs removes POI labels and Show POIs restores them and the default appearance (G-A, G-i; MapKit ignores `mapStyle`).
- [ ] No base map hides the map tiles and keeps markers and routes (G-A, G-i).
- [ ] Lock pan, Lock zoom, and Lock tilt block their gestures, and unlocking restores them (all). On iOS, changing a lock during a drag applies after release.
- [ ] Hide buildings and Hide indoors change the map (buildings: all; indoors: G-A, G-i).

**Camera**
- [ ] The map opens fitted to the route above the bottom 200 points, with no jump, before `onReady` (all).
- [ ] Each pan or animation reports one `start` and one `idle` in the Events section (all).
- [ ] Run camera checks passes: fit equals `cameraFor`, padded `setCamera`, every reveal outcome, and an empty fit rejects without moving (all).
- [ ] Slow move takes about 1000 ms from `start` to `idle` (G-A, G-i; MapKit unverified).
- [ ] Run ref checks passes, including `getCamera` after `setCamera` and a snapshot (all).

**Markers**
- [ ] Show stack: A draws above B, B above the third marker, and the dot or pin marked Centered sits centered on its coordinate at several zooms (all).
- [ ] Tapping A opens its callout with its description, and the camera stays still (all).
- [ ] Callout on B moves the callout to B, Hide callout closes it and reports that a missing ID rejected, and Remove B closes B's open callout (all).
- [ ] The `require()` pin renders at the same size as its scale implies in debug and release builds (all).
- [ ] Changing one marker's image swaps only that icon, with no default pin shown while the new image loads; the other markers keep their icons without a reload (all).
- [ ] A marker added with an uncached remote image appears only once the image loads, with no default pin first; a marker with an unreachable image appears as the default pin when the load fails; a marker without an image appears at once; `showCallout` on a marker still loading opens its callout when it appears, unless a blank-map or point-of-interest tap (with and without `onTap`), `hideCallout`, removing the marker, or another `showCallout` came first; each dismissal fires one `onCalloutClose` (all). A marker re-added with an image already shown on the map appears at once, with no default pin (Android).
- [ ] Tapping a marker without a title closes another marker's open callout and opens none (all). On Android, editing an open callout's title redraws it, and clearing the title closes it (Android).
- [ ] On MapKit, `showCallout` on an off-screen marker followed by a blank-map tap fires one `onCalloutClose` (iOS).
- [ ] During a route drag, changing a connected marker's image keeps the drag, and moving that marker cancels it (all).

**Routes**
- [ ] The example starts with Peel selected for route dragging. Use Simple and Magnetic in the Routes controls to verify straight-cord and reattaching peel previews.
- [ ] The green connector draws 8-point dashes with 6-point gaps, and the toggle switches it between solid and dashed in place (all; G-i rescales on idle).
- [ ] Long-pressing the orange route draws solid red connectors from the start and finish markers to the bundled pin, 8 points right of and 44 points above the finger. A standalone pin drag uses the default 32-point lift (all).
- [ ] Drag the preview past the map edges and across the controls below it. The connectors, preview image, and default dot are clipped at the map viewport (all).
- [ ] Move all shifts the origins of the next orange route drag. Clear demo pins disables the orange route drag and Restore enables it again. Moving or removing a connected marker during a drag cancels the preview (all).
- [ ] Enable Test multiple draggable routes. A drag on the shared orange and purple line reports both route IDs on every phase (all).
- [ ] Show stack (and Add stack pin), then drag a route or standalone pin across the overlapping stack markers. Markers stay at their exact coordinates. Every eligible (`dropTarget: true`) marker whose hit area contains the lifted point is reported in `onDrag` `markerIds` (with `targetId` as the top-ranked hit) and swaps its native icon directly to `hoverImage` (or the active preview fallback), then restores its base icon on exit, release (`end`), or cancellation (`cancel`); non-eligible markers (`start`, `finish`) do not match or swap icons (all).
- [ ] Camera movement, a second finger, and detach cancel a drag, and a tap right after works normally (all).
- [ ] Switching Simple and Progressive peel restyles the orange route in place: it keeps its draw order and position (all).
- [ ] Progress moves the blue boundary along the purple route through 0, 0.5 (inside the first segment), and 1.5, then off, without flicker or a path reset (all).
- [ ] A route with both `spans` and `dashPattern` throws in JS (all).
- [ ] With Test multiple draggable routes and Progress on, a drag on the purple route uses the simple preview. Changing that route's spans during its drag, for example from a timer, cancels it (all).

**Hits and events**
- [ ] Query at start returns the start marker first and the routes through it; Query last tap reports the features at the last tap (all).
- [ ] Tapping a restaurant or other POI fills `onPoiTap` and leaves `onTap` unchanged; Google reports a place ID (all; MapKit place IDs need iOS 18).
- [ ] Detach map and Attach map remount the surface and restore readiness, features, and events (all).

Coverage for system color scheme support: root and example TypeScript checks, Android JVM unit tests (`:react-native-maps:testDebugUnitTest`), and the Android ARM64 debug build (`:app:assembleDebug`) passed. On-device Android checks ran on a Samsung SM-G998U (Android 15): starting in light mode and dark mode matched the system; changing `uiMode` while mounted did not update the live `MapView` in place (reattaching picked up the new appearance); applying `Hide POIs` in dark mode hid POI labels while keeping the dark basemap and clearing it restored the default dark map and POIs; detaching and reattaching preserved dark mode, camera fit, markers, routes, and taps/callouts. Apple-only and Google-enabled iOS builds and simulator/device checks were not run (no Mac available).

Coverage for marker changes, route changes, and color spans: the wrapper diff test, the route span math on Windows, and both typechecks pass. `MarkerStoreTest` has not run. No native build, device, or simulator check has run for this work on any provider. Whether Android cuts a fractional span start inside a segment is unverified.

Coverage for the route planner parity work (tasks 02 to 12): Android device checks ran for split feature props (task 02), options (task 03), and camera state and events (task 04) on a Samsung SM-G998U. Every later checklist item is not run on any provider: no Android device was available and no Mac was available for iOS. The camera math has JVM unit tests, and the same cases passed for the Swift math compiled on Windows.

The straight-cord update was checked on an Android phone. The two marker connectors met at the offset preview image. Clearing the markers fell back to the overlapping coordinate-anchored route, and restoring the markers re-enabled the marker-anchored route. A standalone pin drag and a tap after release also worked. Moving an anchor during an active drag and iOS runtime behavior remain unverified for this update.

Before the repository move, Android emulator checks covered SDK and image preparation, readiness and rendering, marker display and taps, route taps, projection, snapshots, reattachment, and drag and cancellation behavior. Both iOS example configurations built for the simulator. MapKit simulator checks covered readiness, projection, route and pin drags, and a normal tap after dragging. MapKit panning and complete rendering, and Google Maps iOS gestures, still need runtime verification. The MapKit simulator camera also stayed stationary during swipes in an SDK-only control.
