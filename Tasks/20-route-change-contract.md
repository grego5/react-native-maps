# 20 Route change contract and wrapper diff

[Back to TASKS.md](../TASKS.md)

Status: Implemented; native builds break until tasks 21 and 22.

## Objective

Replace the native `routes` prop with a private `applyRouteChanges(changes)` view method. The React wrapper keeps the last routes it sent, compares them with the new `routes` by ID, and sends one `RouteChanges` value per change: new routes and new geometry in `set`, style-only changes in `restyle`, deleted IDs in `remove`, and the full ID order in `order` only when the order changed. The public `routes` prop on `MapSurface` stays.

This task also adds the `spans` style field to the spec and the wrapper (validation and diffing only). Native rendering of spans comes in tasks 23 to 25.

## Non-goals

- Native consumption of `applyRouteChanges` (tasks 21 and 22). Until those land, the native builds do not compile against the new generated bindings. That is expected for this commit.
- Rendering spans.
- Changing the `markers` prop. Markers stay a prop.
- Backward compatibility for the native `routes` prop.

## Read before editing

- `src/MapSurface.nitro.ts`: `RouteAppearance`, `MapRoute`, `MapSurfaceProps.routes`, `MapSurfaceMethods`.
- `src/index.tsx`: `MapSurface` (the `nativeRoutes` memo, `nativeCallbacks.onRef`, `hybridRef`), `prepareRoutes`, `prepareStroke`, `preparePreview`, `normalizeStrokeColor`.
- `nitrogen/generated/` only to confirm the regenerated `RouteChanges`, `RouteRestyle`, `RouteStyle`, and `RouteSpan` types.
- `example/App.tsx` `demoRoutes`: it rebuilds `drag` objects on every toggle while reusing `coordinates`, so drag comparison must be structural.

## Current behavior to preserve

- `routes` is ordered. Draw order is `zIndex`, then input order for ties.
- Every route is validated: unique nonempty IDs, at least two in-range coordinates, finite `zIndex`, nonnegative `hitSlop`, valid stroke and drag fields. Errors throw from render with the current messages.
- `strokeColor` accepts any `ColorValue` and reaches native as hex.
- `require()` preview images are resolved to `{ uri, scale }`.
- `onRef` still receives the native methods object.

## Steps

1. Spec (`src/MapSurface.nitro.ts`):
   - Add:
     ```ts
     export interface RouteSpan {
       /** Start position as a coordinate index. A fraction starts the span inside that segment. */
       from: number;
       /** Hex RGB or RGBA, with a leading #. */
       strokeColor: string;
     }
     ```
   - Add `spans?: RouteSpan[]` to `RouteAppearance` with the doc: each span colors the route from its `from` to the next span's `from`, or to the end. Before the first span the route uses `strokeColor`. Not allowed together with `dashPattern`.
   - Add `export interface RouteStyle extends RouteAppearance { hitSlop?: number }`. Change `MapRoute` to `export interface MapRoute extends RouteStyle { id: string; coordinates: Coordinate[] }` and move the `hitSlop` doc to `RouteStyle`.
   - Add `export interface RouteRestyle { id: string; style: RouteStyle }` and
     ```ts
     export interface RouteChanges {
       /** New routes and routes with new geometry, with their full style. */
       set: MapRoute[];
       /** Existing routes whose style changed. `style` replaces the whole stored style. */
       restyle: RouteRestyle[];
       remove: string[];
       /** Every route ID in input order. Sent only when the order changed. */
       order?: string[];
     }
     ```
   - Remove `routes` from `MapSurfaceProps`. Add `applyRouteChanges(changes: RouteChanges): void` to `MapSurfaceMethods` with the doc `Private: called by the MapSurface wrapper.`
   - Run `npm run nitrogen`.
2. Pure diff module `src/routeChanges.ts` (no `react` or `react-native` imports, only `import type` from `./MapSurface.nitro`):
   - `export interface SentRoutes { byId: Map<string, MapRoute>; order: string[] }` holding native-prepared routes.
   - `export function emptySent(): SentRoutes`.
   - `export function diffRoutes(sent: SentRoutes, next: readonly MapRoute[]): RouteChanges | undefined`. Steps:
     - `remove` = IDs in `sent.byId` not in `next`.
     - For each next route: absent from `sent` → `set`; `prev.coordinates !== next.coordinates` (reference) → `set`; else `!sameRouteStyle(prev, next)` → `restyle { id, style }`, where `style` is the route without `id` and `coordinates` (build it by copying the `RouteStyle` keys; do not spread `coordinates` into it).
     - `order` = next IDs when they differ from `sent.order` element by element.
     - Always replace `sent.byId` and `sent.order` with the next state, then return `undefined` when all four lists are empty.
   - `export function fullChanges(sent: SentRoutes, next: readonly MapRoute[]): RouteChanges` resets `sent` to `next` and returns `{ set: [...next], restyle: [], remove: [], order: ids }`, also when `next` is empty. The wrapper sends it on every new native ref; native readiness waits for it (tasks 21 and 22).
   - `sameRouteStyle(a, b)`: `===` for `strokeColor`, `strokeWidth`, `zIndex`, `hitSlop`; `sameNumbers` for `dashPattern`; `sameSpans` (same length, same `from` and `strokeColor` per index); `sameDrag`.
   - `sameDrag(a, b)`: both undefined, or same reference, or equal `anchors` (latitude and longitude per index), `anchorMarkerIds` (per index), and `samePreview(a.preview, b.preview)`.
   - `samePreview`: same reference, or equal `style`, `strokeColor`, `strokeWidth`, `dashPattern` (`sameNumbers`), `image` and `hoverImage` (`uri` and `scale`), `anchor`, `hoverAnchor`, `offset` (`x` and `y`).
   - Treat `undefined` and a missing key as equal everywhere.
3. Wrapper (`src/index.tsx`):
   - Public types: add `export type RouteSpan = Omit<NativeRouteSpan, 'strokeColor'> & { strokeColor: ColorValue }`. Add `spans?: RouteSpan[]` to the public `RouteAppearance` and `MapRoute` types (both currently `Omit` `strokeColor` and `drag`; also omit `spans`). Export `RouteSpan`.
   - `prepareRoutes(routes, previous: ReadonlyMap<string, MapRoute> | undefined)`: `previous` holds the last public input by ID. Skip the coordinate loop when `previous.get(id)?.coordinates === route.coordinates`. Everything else is validated as now.
   - Spans in `prepareRoutes`: an empty array becomes `undefined`. Spans and dashes are mutually exclusive: a route with nonempty `spans` and a `dashPattern` throws `A route cannot set both spans and dashPattern`. Document this on `spans` in the spec and in the public type. Otherwise each `from` must be finite, `>= 0`, `< coordinates.length - 1`, and strictly greater than the previous span's `from`; throw `Route spans need increasing from values inside the route`. Normalize each `strokeColor` with `normalizeStrokeColor` (throws for invalid colors). Cache the native array in a module-level `WeakMap<RouteSpan[], NativeRouteSpan[]>` keyed by the public array, so an unchanged array keeps its native identity. A span whose color is already hex keeps its object. A cache hit still checks the `dashPattern` exclusion and `cached[cached.length - 1].from < coordinates.length - 1`, because the same spans array can be reused with shorter coordinates.
   - Keep the copy-on-write `resolved` pattern in `prepareRoutes`. Prepared routes must keep the input `coordinates` reference (the spread already does).
   - Public methods type: replace the direct re-export of `MapSurfaceMethods` with `export type MapSurfaceMethods = Omit<NativeMapSurfaceMethods, 'applyRouteChanges'>`, and use it for `onRef`, so callers cannot call the private method and desync the wrapper's sent state.
   - In `MapSurface`:
     - Keep `nativeRoutes` memoized on `routes`. `prepareRoutes` reads a ref `lastInput` with the public routes by ID. Update `lastInput.current` in `useLayoutEffect`, never during render, so a thrown validation error or a discarded render does not poison it.
     - `latestRoutes = useRef(nativeRoutes)`, also updated in the layout effect, so a `hybridRef` call before the first layout effect sees the initial routes.
     - `sent = useRef<{ target: NativeMapSurfaceMethods | undefined; routes: SentRoutes }>`.
     - In a `useLayoutEffect` on `[nativeRoutes]`: if `sent.current.target` exists, `const changes = diffRoutes(sent.current.routes, nativeRoutes)`, and call `target.applyRouteChanges(changes)` when defined.
     - Always pass `hybridRef`. Its callback: when the ref object differs from `sent.current.target`, store it and send `fullChanges(sent.current.routes, latestRoutes.current)`, even when empty. Then call `callbacks.current.onRef?.(ref)`.
     - Remove `routes={nativeRoutes}` from the host element.
   - Update the `MapSurface` doc comment: routes are diffed by ID; a geometry change needs a new `coordinates` array, and a reused array means unchanged geometry; style fields are compared by value, so a rebuilt route object with the same values sends nothing.
4. Remove `EMPTY_ROUTES` if unused.

## Rules

- `applyRouteChanges` is synchronous and returns nothing. Native code queues it to the UI thread in call order (tasks 21 and 22).
- The wrapper never sends a `restyle` for an ID that is also in `set` or `remove` in the same change.
- `order` lists every current ID exactly once.
- No coordinate comparison by value anywhere in the wrapper.

## Tests

Add `lab/test/routeChanges.test.ts`, run with `node lab/test/routeChanges.test.ts` (Node 26 strips types; rename to `.mts` if Node treats the file as CommonJS). Use `node:assert/strict` and import `../../src/routeChanges.ts`. Cases:

1. Empty to two routes: `diffRoutes` returns both in `set`, `order` `[a, b]`.
2. Same array again: `undefined`.
3. Rebuilt route objects with the same coordinates reference and equal style values, including a rebuilt `drag` with a rebuilt `preview`: `undefined`.
4. New `coordinates` array with identical values: the route is in `set`.
5. `strokeColor` change: one `restyle` whose `style` has no `id` or `coordinates` key, and `set` is empty.
6. `spans` changed from `[{ from: 2, strokeColor: '#0000FF' }]` to `[{ from: 3, ... }]`: `restyle`. Same values in a new array: `undefined`.
7. Removed route: `remove [b]` and `order [a]`.
8. Swapped order with no other change: only `order`.
9. `fullChanges` lists every route in `set` and the full `order`, returns empty lists for no routes, and a following `diffRoutes` with the same array returns `undefined`.

Run the existing typecheck for wrapper validation. Spans validation errors are covered by typecheck plus a manual check in task 26.

## Validation

- `npm run nitrogen` leaves no further diff on a second run.
- `npm run typecheck`.
- `node lab/test/routeChanges.test.ts` passes.
- `git diff --check`.
- Native builds are expected to fail until tasks 21 and 22. Do not run Gradle.

## Completion criteria

- The generated bindings have no `routes` prop and have `applyRouteChanges`, `RouteChanges`, `RouteRestyle`, `RouteStyle`, and `RouteSpan`.
- The wrapper sends a full change on each new native ref, even with no routes, and minimal changes afterwards.
- `applyRouteChanges` is not on the public `MapSurfaceMethods` type.
- The diff test passes.

## Commit

`feat!: send route changes through a native method`
