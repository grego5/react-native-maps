# Route changes and color spans

## Goal

Stop sending the whole `routes` array to native code on every change. The wrapper compares the new routes with the last ones it sent and calls a private native method with only what changed: new geometry, new style, removed IDs, and the order when it changed. On top of that path, add `spans`, a route style field that colors parts of a route, so progress, traffic bands, and highlights never resend coordinates.

## Constraints

- The public `routes` prop stays. Geometry changes need a new `coordinates` array; a reused array means unchanged geometry. Style fields are compared by value.
- Native code never compares coordinates. It sets paths for `set`, updates styles for `restyle`, removes IDs, and re-ranks only when the order or a `zIndex` changed.
- A route drag is cancelled when the dragged route changes. Routes with spans use the simple drag preview.
- `spans` and `dashPattern` are mutually exclusive; the wrapper rejects a route with both. MapKit draws spans with a custom path renderer.
- No backward compatibility for the native `routes` prop. Follow [repository instructions](AGENTS.md) and the [validation guide](docs/validation.md). Report builds separately from device and simulator checks.

## Tasks

| # | Task | Outcome |
| --- | --- | --- |
| 20 | [Route change contract and wrapper diff](Tasks/20-route-change-contract.md) | `applyRouteChanges` spec, `spans` type, wrapper diff, and a Node diff test. Native builds break until 21 and 22 |
| 21 | [iOS route store and incremental presenters](Tasks/21-ios-route-changes.md) | MapKit and Google iOS apply route deltas; the drag cancels on its route's change |
| 22 | [Android route store and incremental apply](Tasks/22-android-route-changes.md) | Android applies route deltas the same way |
| 23 | [Route span math and Google iOS color spans](Tasks/23-google-ios-route-spans.md) | Shared Swift run math with a test; Google iOS draws spans |
| 24 | [MapKit color span renderer](Tasks/24-mapkit-route-spans.md) | Custom renderer and snapshot drawing for spans |
| 25 | [Android color spans](Tasks/25-android-route-spans.md) | `StyleSpan` colors |
| 26 | [Docs, example, and runtime checklist](Tasks/26-route-changes-docs-and-checks.md) | Documented contract, example controls, and checklist items |

Tasks 23 to 25 depend only on 20 to 22 and can run in any order, except that 24 reuses `RouteSpans.swift` from 23.

The sticky preview ([18](Tasks/18-sticky-grip-and-fill.md), [19](Tasks/19-native-sticky-integration.md)) is still planned and paused until this work lands.
