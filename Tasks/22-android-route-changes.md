# 22 Android route store and incremental apply

[Back to TASKS.md](../TASKS.md)

Status: Implemented; Gradle build and `RouteStoreTest` not run.

## Objective

Implement `applyRouteChanges` on Android with the same rules as iOS (task 21): a `RouteStore` owned by `HybridMapSurface`, a delta of removed, geometry, restyled, and ranked routes, and Google `Polyline` updates driven by that delta without comparing coordinates.

## Non-goals

- Rendering `spans` (task 25).
- Marker changes.

## Read before editing

- `android/src/main/java/com/margelo/nitro/mapssession/HybridMapSurface.kt`: `routes`, `routesDirty`, `routeHandles`, `appliedRoutes`, `applyRoutes`, `routesInOrder`, `dashPattern`, the update path that calls `host?.drag?.commitFeatures`, the release path that clears routes, `main` (the UI handler), `withMap`.
- `android/src/main/java/com/margelo/nitro/mapssession/SurfaceDrag.kt`: `commitFeatures`, `routes`, the active-route guard comparing coordinates and style, `RestingCover` and its clear check, `startCord`, `routeIdsAt`.
- Generated Kotlin classes for `MapRoute`, `RouteStyle`, `RouteRestyle`, `RouteChanges` under `nitrogen/generated/android/kotlin/` for constructor order.
- Task 21 for the shared delta rules.

## Current behavior to preserve

- Same as task 21: rebuild on surface release and reattach, `zIndex` then input order, in-place style updates, drag cancellation when the dragged route changes, input-order tie breaks in hit tests.
- The resting peel cover is cleared when its route changes or disappears.

## Steps

1. `RouteStore.kt` (new):
   - `class RouteDelta(val removed: List<String>, val geometry: List<Pair<MapRoute?, MapRoute>>, val restyled: List<Pair<MapRoute, MapRoute>>, val ranked: List<MapRoute>?)`. `geometry.first` is the replaced route, if any.
   - `class RouteStore` with `byId: LinkedHashMap<String, MapRoute>` (iteration order is input order), `fun apply(changes: RouteChanges): RouteDelta`, `fun full(): RouteDelta`, `fun clear()`, and `val routes: Collection<MapRoute>`.
   - Apply in the order remove, set, restyle, order, with the same unknown-ID and ranking rules as task 21, including re-ranking when a `set` changes an existing route's `zIndex`. A restyle builds a new `MapRoute` from the stored `id` and `coordinates` plus the `style` fields. Reordering rebuilds the `LinkedHashMap`.
   - Move `routesInOrder` here as the ranking function.
2. `HybridMapSurface.kt`:
   - Remove `override var routes`, `routesDirty`, and `appliedRoutes`. Add `private val routeStore = RouteStore()`, `private var routesNeedFull = true`, and `private var routesReceived = false`.
   - Readiness, as in task 21: `hasFeatures = true` only after the first `receiveRouteChanges`, which then runs `applyFeatures` and `signalReady`. `routesReceived` survives surface release and is cleared on drop.
   - `override fun applyRouteChanges(changes: RouteChanges) { main.post { receiveRouteChanges(changes) } }`.
   - `receiveRouteChanges`: return when released. Apply to the store. If the map is live and `routesNeedFull` is false, call `applyRouteDelta(liveMap, context, delta)` and `host?.drag?.commitRoutes(delta, routeStore.routes)`.
   - In the update path, when `routesNeedFull` and the map is live, apply `routeStore.full()` and commit it to the drag.
   - `clearFeatures`: clear `routeHandles`, set `routesNeedFull = true`, and keep clearing the drag's routes by calling `host?.drag?.commitRoutes(RouteDelta(removed = all stored IDs, ...), emptyList())`, so a detached surface keeps no stale routes or preview images. On drop: `routeStore.clear()`.
   - `applyRouteDelta`:
     - `removed`: `routeHandles.remove(id)?.remove()`.
     - `geometry`: create with `addPolyline` when no handle exists (width, color, pattern as now, `zIndex` 0 until the `ranked` step, which is always present for added IDs). For an existing handle set `points` and also the full style: `width`, `color`, and `pattern`. A `set` can change style and geometry at once.
     - `restyled`: compare old and new `strokeWidth`, `strokeColor`, `dashPattern` (`contentEquals`) and set only what changed.
     - `ranked`: set `zIndex = index.toFloat()` where it differs.
3. `SurfaceDrag.kt`:
   - Split route handling into `fun commitRoutes(delta: RouteDelta, routes: Collection<MapRoute>)`: rebuild the `routes` map as a `LinkedHashMap` in input order (`routeIdsAt` breaks ties by iteration order), refresh `routePreviewImages` (current code), clear the resting cover when its route ID is in `removed`, `geometry`, or `restyled`, and cancel the active drag when its route ID is in any of them.
   - Remove the coordinate and style comparisons from the active-drag guard. Keep the marker-anchor recheck in `commitFeatures`.
   - `startCord` returns null when `route.spans` is nonempty.

## Rules

- All map and store mutation runs on the UI thread through `main.post`, in call order.
- After release, a queued change updates only the store; after drop it does nothing.
- No coordinate `contentEquals` remains in route update paths.

## Tests

- JVM unit test `android/src/test/.../RouteStoreTest.kt` if the generated `MapRoute` class constructs without native libraries (it is a plain data class; check). Cases: remove then set appends; a `set` that changes `zIndex` produces `ranked`; restyle keeps coordinates; `order` with an omitted ID appends it; `ranked` present only on add, remove, order, or a `zIndex` restyle. If construction needs JNI, skip the test and say so in the task status.
- Device checks are in task 26.

## Validation

- `npm run typecheck`, `git diff --check`.
- Gradle builds and unit tests only when the user asks. Report them as not run otherwise.

## Completion criteria

- No `routes` prop override, `routesDirty`, or `appliedRoutes` remains.
- Route updates follow the delta.

## Commit

`feat(android): apply route changes incrementally`
