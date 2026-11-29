# 21 iOS route store and incremental presenters

[Back to TASKS.md](../TASKS.md)

Status: Implemented; iOS builds and simulator checks not run (no Mac).

## Objective

Implement `applyRouteChanges` on iOS. `HybridMapSurface` owns a `RouteStore` with the current routes by ID and their input order. Each change is applied to the store, then to the presenter and the drag gesture as lists: remove these IDs, set these paths, restyle these routes, and re-rank only when the order or a `zIndex` changed. No presenter compares coordinates.

## Non-goals

- Rendering `spans` (tasks 23 and 24). Spans are stored and carried, not drawn.
- Changing marker reconciliation.
- Android (task 22).

## Read before editing

- `ios/HybridMapSurface.swift`: `routes`, `routesDirty`, the update block that calls `presenter.applyRoutes` and `drag?.commitFeatures`, `releasePresenter`, `drop`, `withPresenter`, `cancelDrag` (for the main-queue pattern).
- `ios/MapPresenter.swift`: the `MapPresenter` protocol (`applyRoutes`), `orderedRoutes`, `sameRouteGeometry`, `MapRoute` extensions.
- `ios/AppleMapPresenter.swift`: `applyRoutes`, `routeSpecsById`, `orderedRouteSpecs`, `routeStyles`, `insertIfNeeded`, `levelIndex`, `rendererFor`, the snapshot route drawing (reads `orderedRouteSpecs`), `close`.
- `ios/GoogleMapPresenter.swift`: `applyRoutes`, `dashedRoutes`, `applyDashes`, `mapView(_:idleAt:)`.
- `ios/MapDragGesture.swift`: `commitFeatures`, `routes`, `routesById`, the active-route validity guard (around `routesById[route.id]` with `sameRouteGeometry` and `samePreview`), `routePreviewImages`, `startCord`, `dragRouteIds`, `queryFeatures`.
- Generated Swift structs for `MapRoute`, `RouteStyle`, `RouteRestyle`, `RouteChanges` under `nitrogen/generated/ios/swift/` for initializer labels.

## Current behavior to preserve

- Routes are rendered after the presenter exists and features are ready. Provider switches and detach and reattach rebuild every route from the latest data.
- Draw order is `zIndex`, then input order. MapKit keeps overlays at `.aboveRoads` in that order. Google sets `zIndex` to the rank.
- Style-only changes update the existing SDK line. Google dashes are recomputed on idle.
- An active route drag is cancelled when its route changes or disappears. Marker-anchored drags still cancel when an anchor marker moves.
- Hit testing (`routeHits`, `queryFeatures`) uses input order for ties.

## Steps

1. `ios/RouteStore.swift` (new, Foundation only plus generated types):
   - `struct RouteDelta { var removed: [String]; var geometry: [(old: MapRoute?, new: MapRoute)]; var restyled: [(old: MapRoute, new: MapRoute)]; var ranked: [MapRoute]? }`. `geometry.old` is the stored route an existing ID replaces, so presenters can update its style in the same step. `ranked` is every route in draw order, present only when ranks changed.
   - `final class RouteStore` with `private(set) var byId: [String: MapRoute]`, `private(set) var order: [String]`, `var routes: [MapRoute]` (input order).
   - `func apply(_ changes: RouteChanges) -> RouteDelta`, in this order:
     1. `remove`: drop known IDs from `byId` and `order`; record them in `removed`. Ignore unknown IDs.
     2. `set`: store each route. A new ID is appended to `order`. Record it in `geometry`.
     3. `restyle`: for a known ID, build a `MapRoute` from the stored `id` and `coordinates` plus every field of `style`; store it; record `(old, new)`. Ignore unknown IDs.
     4. `order`: when present, keep its known IDs in the given order and append any stored IDs it omitted in their previous order.
     5. Set `ranked = orderedRoutes(routes)` when `order` was present, any ID was removed or added, or a `set` or `restyle` changed an existing route's `zIndex`.
   - `func full() -> RouteDelta` returns every route in `geometry` and `ranked`, with nothing removed or restyled. It is used after a presenter is created.
   - `func removeAll()`.
2. `HybridMapSurface.swift`:
   - Remove the `routes` property and `routesDirty`. Add `let routeStore = RouteStore()`, `private var routesNeedFull = true`, and `private var routesReceived = false`.
   - Readiness: the wrapper always sends a full change on a new ref (task 20). Set `routesReceived = true` in `receiveRouteChanges`. The update block sets `hasFeatures = true` only when `routesReceived` is true, so `onReady`, `requirePresenter`, snapshots, and `queryFeatures` see the initial routes. `receiveRouteChanges` calls the update block when it flips `routesReceived`, so readiness is signalled. `routesReceived` survives `releasePresenter` (the store keeps the routes) and is cleared by `drop`.
   - `func applyRouteChanges(changes: RouteChanges) throws`: `DispatchQueue.main.async { [weak self] in self?.receiveRouteChanges(changes) }`. Calls queue in order. Never block the JS thread.
   - `receiveRouteChanges`: return if `dropped`. `let delta = routeStore.apply(changes)`. If a presenter exists and `routesNeedFull` is false, call `presenter.applyRouteChanges(delta)` and `drag?.commitRoutes(delta, routes: routeStore.routes)`. Otherwise leave it for the full apply.
   - In the update block, replace the `routesDirty` branch: when `routesNeedFull` and a presenter exists, set it false, call `presenter.applyRouteChanges(routeStore.full())`, and pass the routes to the drag commit as now. Keep the single `commitFeatures` call for markers. Route commits go through `commitRoutes`.
   - `releasePresenter` sets `routesNeedFull = true`. `drop` calls `routeStore.removeAll()`.
3. `MapPresenter.swift`: replace `func applyRoutes(_ specs: [MapRoute])` with `func applyRouteChanges(_ delta: RouteDelta)`. Keep `orderedRoutes`. Keep `sameRouteGeometry` (anchor checks still use it); delete it if no caller remains.
4. `AppleMapPresenter.swift`, `applyRouteChanges`:
   - `removed`: remove the overlay, its `routeStyles` entry, and its `routeSpecsById` entry.
   - Rename the existing `private typealias RouteStyle` to `LineStyle`, so it does not shadow the generated `RouteStyle` struct.
   - `geometry`: build a new `MKPolyline` and store it with its full style in `lines` and `routeStyles`. If an old line exists, insert the new one at the old one's `.aboveRoads` index and remove the old (current replacement code). If no old line exists, do not call `map.addOverlay`: the `ranked` step, always present for added IDs, inserts it with `insertIfNeeded` at its rank. Adding it first would leave it on top, because `insertIfNeeded` skips overlays already on the map.
   - `restyled`: if stroke color, width, or dash changed, update `routeStyles` and the live renderer as the current style-only branch does. Update `routeSpecsById`.
   - `ranked`: when present, place overlays with the current remove-and-reinsert and `insertIfNeeded` logic, and replace `orderedRouteSpecs`. Every added ID produces `ranked`, so new lines are always placed here. When absent, replace changed entries of `orderedRouteSpecs` in place, so the snapshot sees current styles and geometry.
   - Delete `applyRoutes`.
5. `GoogleMapPresenter.swift`, `applyRouteChanges`:
   - `removed`: `map = nil`, drop from `lines`, `routeSpecsById`, `dashedRoutes`.
   - `geometry`: new `GMSMutablePath`, `line.path = path`; apply the full style (color, width, and dashes, or `spans = nil` and removal from `dashedRoutes` when the route is now solid); store `routeSpecsById[id]`; add to the map if new. A `set` can change style and geometry at once, so never skip style here.
   - `restyled`: set only changed `strokeColor`, `strokeWidth`; re-run `applyDashes` when dash or color changed; maintain `dashedRoutes`.
   - `ranked`: set `zIndex = Int32(rank)` where it differs. A new route without `ranked` cannot happen (adds always rank), so no fallback is needed.
   - Delete `applyRoutes`.
6. `MapDragGesture.swift`:
   - Split route handling out of `commitFeatures` into `func commitRoutes(_ delta: RouteDelta, routes: [MapRoute])`: replace `routes` and `routesById`, reset `acceptedRouteIds`, refresh `routePreviewImages` from all routes (current code), and cancel the active drag when its route ID is in `removed`, `geometry`, or `restyled`.
   - Remove the route field comparisons (`sameRouteGeometry` on coordinates, stroke, `zIndex`, dash, `samePreview`) from the active-drag guard. Keep the marker-anchor recheck in `commitFeatures`. Delete `samePreview` if unused.
   - `startCord`: also return nil when the route has nonempty `spans`, so a colored route uses the simple preview.

## Rules

- All store, presenter, and drag mutation runs on the main thread. `applyRouteChanges` only enqueues.
- After `drop`, queued changes do nothing.
- A `geometry` entry always applies the route's full style. Only `restyled` entries diff fields.
- Presenters never read coordinates to decide whether geometry changed. `geometry` means set the path.
- Keep the Google import guards (`#if REACT_NATIVE_MAPS_GOOGLE && canImport(GoogleMaps)`) intact.

## Tests

- No unit test: `RouteStore` uses the generated Nitro structs, which do not compile outside the pod. The wrapper diff test (task 20) covers what reaches it, and the runtime checklist (task 26) covers the result.
- Manual, on a Mac per provider (record as not run without one): the example routes render; toggling dashes restyles in place; switching preview mode restyles the orange route without changing draw order; enabling multiple draggable routes; detach and reattach and a provider switch rebuild all routes; a drag is cancelled when its route is restyled.

## Validation

- `npm run typecheck`, `git diff --check`.
- iOS builds (Apple-only and Google-enabled) need a Mac. Report them as not run when unavailable, separately from simulator checks.

## Completion criteria

- No `routes` property or `applyRoutes` remains in `ios/`.
- `applyRouteChanges` enqueues to main, and the store, presenters, and drag follow the delta rules above.

## Commit

`feat(ios): apply route changes incrementally`
