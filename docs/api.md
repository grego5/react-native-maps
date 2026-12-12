# API

## Map surface

Keep markers and routes in application state and pass them to the mounted map. The surface accepts ordered arrays and updates native features by ID. Use nonempty IDs that are unique within each array. Pass new arrays when data changes. Omitted arrays are empty.

Markers and routes are diffed by ID in the wrapper, and only changed features cross into native code. Markers are compared by value, so rebuilding marker objects with the same values does no native work, and moving one marker sends only that marker. Memoizing either array still skips the comparison in JS. A geometry change needs a new `coordinates` array; reusing the array means the geometry is unchanged, even if it was mutated. Style fields are compared by value, so rebuilding route objects with the same values does no native work, and changing a style never resends coordinates. The wrapper keeps native callbacks stable while forwarding events to the latest handlers.

```tsx
import { MapSurface, type MapMarker } from '@grego5/react-native-maps';

const markers: MapMarker[] = [
  { id: 'station', coordinate: { latitude: 37.78, longitude: -122.42 } },
];

export function MapScreen() {
  return <MapSurface provider="google" markers={markers} style={{ flex: 1 }} />;
}
```

Use `provider="apple"` for MapKit on iOS. Google Maps is supported on Android and requires the optional Google Maps build on iOS.

## Route styling

Pass decoded coordinates in each route's `coordinates` array, with at least two points.

Routes accept `strokeColor` as any React Native `ColorValue` (hex `#RGB`/`#RRGGBB`/`#RRGGBBAA`, `rgb(...)`/`rgba(...)`, named colors, etc.), `strokeWidth` in display points, and `zIndex`. The defaults are blue, four points, and zero. Routes draw from low to high `zIndex`, preserving session order for equal values. `hitSlop` controls the route tap radius in display points. Zero or omission disables route taps.

`dashPattern` lists alternating dash and gap lengths in display points, for example `[8, 6]`. It must be a nonempty, even-length list of positive lengths; omit it for a solid line. Changing it updates the existing line in place. Google maps on iOS draws dashes as geographic lengths, so they are rescaled to display points when the camera settles, and they stretch or shrink during a zoom gesture.

`spans` colors parts of a route without resending its coordinates. Each span `{ from, strokeColor }` colors the route from `from` to the next span's `from`, or to the end. `from` is a coordinate index and may be fractional to start inside a segment. Spans need increasing `from` values in `[0, coordinates.length - 1)`. `strokeColor` takes any `ColorValue`. Before the first span the route uses its own `strokeColor`. A route cannot set both `spans` and `dashPattern`.

- Progress: `[{ from: position, strokeColor: blue }]`, moving `position` as the trip advances.
- Traffic bands: one span per speed change, at the point indexes a routing API returns.
- A highlighted section: `[{ from: a, strokeColor: highlight }, { from: b, strokeColor: base }]`.

## Marker callouts

`title` and `description` fill the native callout: the Google info window or the MapKit callout. Tapping a marker with a `title` opens its callout, tapping an already-open marker toggles its callout closed, and a marker tap never moves the camera on any provider. `showCallout(markerId)` opens that marker's callout and closes any other; it rejects for an unknown ID. `hideCallout()` closes the open callout.

Each surface holds at most one callout. It is either visible, as the SDK's selection, or waiting, when `showCallout` targets a marker that is still hidden while its first image loads; a waiting callout opens when the marker appears. A second tap on its marker (visible only), a tap on the map or a point of interest, a tap on a marker without a `title`, opening another callout, removing the marker, or `hideCallout()` ends either state and fires `onCalloutClose(markerId)` once. Map and point-of-interest taps end it even when no `onTap` is set. A marker without a `title` has no callout. On Android, changing an open callout's `title` or `description` redraws it, and clearing its `title` closes it.

## Marker placement and order

| Field | Default | Behavior |
| --- | --- | --- |
| `anchor` | `{ x: 0.5, y: 1 }` | The image point placed on the coordinate, as fractions of the image size. Bottom center by default; use `{ x: 0.5, y: 0.5 }` for a centered dot. Values outside 0 to 1 are allowed. |
| `zIndex` | `0` | Markers draw from low to high. Equal values draw in input order. Markers always draw above routes. |
| `dropTarget` | `false` | When `true`, dragging a route or pin over this marker matches it in `onDrag` `hover` and `end` events. |
| `hoverImage` | — | Optional registered asset or image source swapped onto the native marker while hovered during a drag (falls back to `DragPreview.hoverImage`, or leaves the icon unchanged if neither is set). |
| `hoverAnchor` | `anchor` | Optional anchor used with `hoverImage` while hovered (falls back to `DragPreview.hoverAnchor` when using the fallback `hoverImage`, then to `anchor`). |

## Marker images

Set a marker's `image` to `{ uri, scale }`. Scale is source pixels per display point and defaults to 1. Use app-accessible `file:` URIs or `https:` URLs. `http:` depends on transport configuration, and Android also accepts `content:` URIs. Input is limited to 8 MiB and decoded at a bounded size.

The mounted surface loads marker images on demand. A new marker without `image` shows the default pin at once. A new marker with `image` stays hidden until that image loads, and shows the default pin if the load fails. A new marker whose image is already cached appears at once with that image. When the image of a shown marker changes, it keeps its current icon until the new image loads. A hidden marker takes no taps and is not a drop target.


`image` also accepts a `require()` asset, such as `require('./pin.png')` with `@2x` and `@3x` variants. The wrapper resolves it with `Image.resolveAssetSource` to `{ uri, scale }` before it reaches native code, and throws for an asset it cannot resolve. Debug builds load assets from Metro over `http:`, which React Native debug builds allow on Android. Android release builds resolve to bundled resource names, which the native loader reads without density rescaling. iOS release builds resolve to `file:` URIs in the app bundle.

## Map options

| Prop | Default | Providers |
| --- | --- | --- |
| `mapStyle` | System appearance | Google only. A Google style JSON string. Omitting or clearing it restores the default appearance; an invalid style logs a warning and keeps the default style. |
| `mapType` | `'standard'` | `'none'` hides the base map on Google only. MapKit always shows the standard map. |
| `scrollEnabled`, `zoomEnabled`, `rotateEnabled`, `pitchEnabled` | `true` | All |
| `showsBuildings` | `true` | All |
| `showsIndoors` | `true` | Google only |

Without `mapStyle`, maps follow the device's light or dark appearance by default. Android Google Maps creates every `MapView` with `MapColorScheme.FOLLOW_SYSTEM` (including after detach and reattach); when the host activity handles `uiMode` configuration changes without recreating itself, an already-mounted Android map keeps its initial appearance until remounted or reattached. On iOS, MapKit leaves `overrideUserInterfaceStyle` unspecified and Google Maps explicitly sets `overrideUserInterfaceStyle = .unspecified` (required on Google Maps iOS SDK 9.x, which otherwise defaults to light mode) so both native views inherit appearance from the view hierarchy.

`mapStyle` applies a Google Maps JSON style on Google providers and is ignored by MapKit. Clearing `mapStyle` returns to the system-following default. How a custom JSON style combines with the system light or dark color scheme is provider- and SDK-dependent and is not guaranteed to compose; supply separate light and dark JSON styles if you need themed custom styling.

A route or pin drag on iOS suspends camera gestures. Releasing the drag restores the latest gesture props, including changes made during the drag. The Google Android map toolbar is always off.

## Camera

`MapCamera` is `{ center, zoom }`. Zoom uses Google zoom levels on every provider; MapKit converts with 256-point tiles. The camera is always north-up and flat.

- `initialCamera: { center, zoom, padding? }` sets the camera the map shows on its first frame (centering inside `padding` when provided). It is read only when the native map is created, including after a provider switch or reattach; later changes are ignored. Use `setCamera` to move an existing map.
- `initialFit: { coordinates, padding?, maxZoom? }` fits the coordinates on the map's first nonempty layout, before `onReady`. It is read when the native map is created, like `initialCamera`, and wins when both are set. An invalid fit, such as padding that leaves no area, logs a warning and keeps the default camera.
- `getCamera()` resolves the current camera.
- `onCameraMove` reports `{ phase, camera }`. `start` arrives once when the camera starts moving, from a gesture or an animation, and `idle` arrives once when it stops. SDKs that report several starts during one movement still produce one `start` per `idle`. No per-frame events are sent. Events stop when the surface detaches.

Camera methods compute their target natively from the view size and the current camera. `EdgePadding` is `{ top, right, bottom, left }` in display points. It is used only for that one calculation and is never set on the SDK, so map controls and later operations are unaffected. Durations are in milliseconds; zero or omitted moves at once. Use `onCameraMove` `idle` to wait for an animation to finish.

| Method | Behavior |
| --- | --- |
| `setCamera(center, zoom, { duration?, padding? })` | Puts `center` at the middle of the area inside `padding`, at `zoom`. |
| `fitCoordinates(coordinates, { padding?, maxZoom?, duration? })` | Moves to the closest zoom, at most `maxZoom`, that shows every coordinate inside the padded area, centered there. A single coordinate uses `maxZoom` when supplied, or keeps the current zoom otherwise. Longitude spans across the antimeridian stay contiguous. |
| `cameraFor(coordinates, fit?)` | Resolves the camera `fitCoordinates` would move to, without moving. |
| `revealCoordinates(coordinates, fit?)` | Resolves `'none'` without moving when every coordinate is already inside the padded area, `'pan'` after the smallest pan that brings them inside at the current zoom, or `'fit'` after a fit when they do not fit at the current zoom. `'none'` does not cancel a drag. |

Every operation keeps the camera north-up and flat, and all providers compute the same camera for the same input. Moving operations cancel an active drag. An empty coordinate list, an invalid coordinate, non-finite or negative padding, a negative duration, a non-finite `maxZoom`, or padding that leaves no area rejects before the camera moves. On MapKit, a nonzero duration animates the visible region inside a `UIView` animation; this has not yet been checked on a simulator.

## Surface methods and events

Capture `MapSurfaceMethods` with `onRef`. Wait for `onReady` before using the ref for camera methods, `project`, `unproject`, `takeSnapshot`, and `cancelDrag`. A display snapshot requires a foreground view and a rendered frame.

`onPoiTap` reports taps on the map's built-in points of interest as `{ placeId?, name, coordinate }`. A POI tap does not also emit `onTap`, and none arrives during an active drag. On Google maps, `placeId` is the Google Place ID. On MapKit it is the Apple map item identifier, resolved on iOS 18 and later and omitted on iOS 16 and 17; it is not a Google ID. MapKit makes POIs selectable only while `onPoiTap` is set, and closes its POI card at once.

`onReady` means the laid-out provider and initial features are available, including the markers and routes from the first render. `onRendered` means the provider reported its first fully rendered map. `onTap` reports the coordinate, screen point, optional marker ID, and matching route IDs.

Set `drag: { anchorMarkerIds: ['start', 'finish'] }` to connect a draggable route to markers from the `markers` prop. For fixed coordinates, use `drag: { anchors }`. Supply one or more anchors from a single source. A long press draws a temporary straight connector from each anchor to the preview point. A route with marker anchors is draggable while all its anchors are present. Moving or removing a connected marker during a drag cancels it. Drag hit testing uses the route's `hitSlop` or 20 points when omitted. Zero disables drag hits. Enable `pinDragEnabled` to allow a standalone pin drag when the press misses all draggable routes.

Style the drag preview with `drag.preview` on a route and `pinDragPreview` on the surface for a standalone pin drag. `DragPreview` takes `strokeColor`, `strokeWidth`, and `dashPattern` for the simple straight connectors, with the same rules as routes, plus `image` (`{ uri, scale }` or a `require()` asset) and `anchor` for the pin at the lifted point, and optional `hoverImage` (`{ uri, scale }` or a `require()` asset) as a fallback native icon swap for hovered drop-target markers without their own `hoverImage`. The defaults are a solid `#007AFF` connector three points wide and a filled circle with a six-point radius; the default anchor is the image's bottom center. Preview images load when the previews change, so a drag that starts before its image loads draws the circle.

Set `drag.preview.style` to `'peel'` to lift an expanding span of the route as the pin moves away and keep the peeled span detached and stretchy when easing back, peeling further only when pulled past the previous maximum length. Set it to `'magnetic'` for the reattaching behavior that snaps the lifted span back onto the polyline as the pin returns. Both `'peel'` and `'magnetic'` use `anchors` or `anchorMarkerIds` (projected onto the route) as hard peel limits on each side of the press point, falling back to the route endpoints when both anchor fields are omitted. The default style is `'simple'`. Only `'peel'` and `'magnetic'` routes can omit both anchor fields.

Peel and magnetic previews require a flat, north-up camera and a solid, opaque foreground without `spans`. If these conditions or the model startup fail, the drag uses simple connectors from the configured anchors (or the route endpoints when omitted). The replacement uses the foreground route's width and color. To show a permanent background stroke, give it a separate ID, a lower `zIndex`, and omit its `drag` config. Only the pressed foreground is replaced and restored.

Set `preview.offset` or `pinDragPreview.offset` to move the preview relative to the finger in display points. Positive `x` moves right and positive `y` moves down. The default is `{ x: 0, y: -32 }`. Use `{ x: 0, y: 0 }` to follow the finger directly. Drag hit testing starts at the finger. The map viewport clips the preview stroke, dot, and image. `onDrag` reports `start`, `rest`, `hover`, `end`, and `cancel`, with the offset preview coordinate and point, and optional route ID. Set `dragRestMs` to a positive duration in milliseconds to emit `rest` once the drag pointer stays still for that interval (zero or omitted disables `rest` events). Camera movement, a second finger, detachment, and `cancelDrag()` end an active gesture. Update your application state after `end` to persist the edit.

Each drag event also carries `routeIds`: every draggable route under the press, nearest first, fixed for the whole drag; `routeId` is its first entry. Only shown markers with `dropTarget: true` participate in hover and drop hits. Each eligible marker's hit area is its icon bounds at its coordinate (the rendered icon size on iOS and custom Android images, or a 28 × 40 point placeholder for Android default pins), grown uniformly by `dropRadius` display points (default 0). Hits are ranked by highest `zIndex`, then nearest to the lifted point, then input order. `targetId` and `targetPoint` report the top-ranked hit and `markerIds` lists every eligible marker whose hit area contains the lifted point. `hover` fires only when `markerIds` changes; `end` carries the final match; other phases omit `targetId`/`targetPoint` and report an empty `markerIds`. While hovered, every marker in `markerIds` raises its draw order above non-hovered markers, swaps directly to its preloaded `hoverImage` (and `hoverAnchor`, or the active `DragPreview` fallback) on the native marker handle without hiding or drawing any overlay copy, and restores its base icon, anchor, and draw order when no longer hovered or before `end` or `cancel` is emitted.

`queryFeatures(point, radius)` resolves `{ markerIds, routeIds }` near a point in display points: markers whose coordinate lies within `radius`, including markers still hidden while their first image loads, and routes within the larger of `radius` and their `hitSlop`, draggable or not. Both lists are nearest first. A marker's coordinate is its anchor point, so image bounds do not count. A negative or non-finite radius rejects.
