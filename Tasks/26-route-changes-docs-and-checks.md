# 26 Docs, example, and runtime checklist

[Back to TASKS.md](../TASKS.md)

Status: Implemented; runtime checklist items not run on any provider.

## Objective

Document the route diff contract and color spans, add span controls to the example, and add checklist items for both to the validation guide.

## Non-goals

- New API beyond tasks 20 to 25.
- Running device or simulator checks unless the user asks or a device is available.

## Read before editing

- `docs/api.md`: the opening paragraphs on `markers` and `routes` props (lines 5 to 7), "Route styling", and the peel paragraph on solid opaque foregrounds.
- `docs/architecture.md`: the first paragraph (features as props reconciled by identity) and the gesture coordinator paragraph (route commits).
- `docs/validation.md`: "Bindings and TypeScript", "Standalone geometry tests", and the **Routes** checklist.
- `example/App.tsx`: `routes`, `demoRoutes`, the Routes controls.

## Current behavior to preserve

- Docs describe markers as a prop reconciled when the array identity changes.

## Steps

1. `docs/api.md`:
   - Replace the statement that `routes` is a native prop. Routes are diffed by ID in the wrapper. A geometry change needs a new `coordinates` array; reusing the array means the geometry is unchanged, even if it was mutated. Style fields are compared by value, so rebuilding route objects with the same values does no native work. Only changed routes cross to native code, and changing a style never resends coordinates.
   - In "Route styling", add `spans`: `from` is a coordinate index and may be fractional; spans need increasing `from` values in `[0, coordinates.length - 1)`; `strokeColor` takes any `ColorValue`; before the first span the route uses `strokeColor`; `spans` and `dashPattern` cannot be combined. Give the three examples: progress (`[{ from: pos, strokeColor: blue }]`), traffic bands (one span per speed change, using the point indexes routing APIs return), and a highlighted section (`[{ from: a, strokeColor: hi }, { from: b, strokeColor: base }]`).
   - In the peel paragraph: routes with spans use the simple preview.
   - `onReady` still means the initial routes are on the map: native readiness waits for the wrapper's first route change.
   - Note any Android limitation recorded in task 25.
2. `docs/architecture.md`: routes no longer cross as a prop. The wrapper keeps the last sent routes and calls the private `applyRouteChanges` with `set`, `restyle`, `remove`, and optional `order`. The host queues each change to the UI thread, applies it to its route store, and hands presenters and the drag coordinator a delta. A new native view gets a full change from the wrapper. Presenters rebuild from the store after a provider change or reattach. The drag coordinator cancels when its route appears in a delta.
3. `docs/validation.md`:
   - "Bindings and TypeScript": add `node lab/test/routeChanges.test.ts`.
   - "Standalone geometry tests": add the `RouteSpansTest.swift` command from task 23.
   - **Routes** checklist: restyling the orange route (preview mode toggle) keeps its draw order and position; the progress span control moves the color boundary along the purple route without flicker; a route with both `spans` and `dashPattern` throws in JS; a drag on a span route uses the simple preview; changing spans during a drag of that route cancels it.
4. `example/App.tsx`: add a Routes control "Progress" that cycles a span start on `route-outline` through 0, 0.5, 1.5, and off (the route has 3 points, so `from` must stay below 2) (`spans: [{ from, strokeColor: '#007AFF' }]`), reusing the same `coordinates` array. The existing dash toggle stays on the connector only.
5. Refresh the example's local package (`npm ci --install-links` in `example/`) and run its typecheck.

## Rules

- Keep docs short and in the existing voice. No task references in docs.

## Tests

- Example typecheck.
- Runtime checklist items run per provider when devices are available; otherwise record them as not run in `docs/validation.md` coverage notes.

## Validation

- `npm run typecheck` in the package and `example/`.
- `node lab/test/routeChanges.test.ts`, the Swift span test, `git diff --check`.

## Completion criteria

- Docs describe the diff contract and spans. The example exercises spans. The checklist lists the new checks.

## Commit

`docs: document route changes and color spans`
