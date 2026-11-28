import { useLayoutEffect, useMemo, useRef, useState } from 'react';
import { Image, processColor, type ColorValue, type ImageRequireSource, type ViewProps } from 'react-native';
import { callback, getHostComponent } from 'react-native-nitro-modules';
import viewConfig from '../nitrogen/generated/shared/json/MapSurfaceConfig.json';
import type {
  DragPreview as NativeDragPreview,
  EdgePadding,
  InitialCamera,
  InitialFit,
  MapCamera,
  MapCameraEvent,
  MapDragEvent,
  MapMarker as NativeMapMarker,
  MapOptions,
  MapPoiTap,
  MapRoute as NativeMapRoute,
  MapPoint,
  MapProvider,
  MapSurfaceMethods,
  MapSurfaceProps as NativeMapSurfaceProps,
  MapTap,
  MarkerImage,
  RouteAppearance as NativeRouteAppearance,
  RouteDrag as NativeRouteDrag,
} from './MapSurface.nitro';

export type { Coordinate, MarkerImage } from './MapSurface.nitro';
export type { CameraFit, CameraMove, CameraReveal, EdgePadding, InitialCamera, InitialFit } from './MapSurface.nitro';
export type { MapCamera, MapCameraEvent, MapCameraPhase } from './MapSurface.nitro';
export type { MapDragEvent, MapDragPhase, MapFeatureHits, MapPoint, MapPoiTap, MapProvider, MapSurfaceMethods, MapTap, MapType } from './MapSurface.nitro';

/** A marker image: `{ uri, scale }` or a `require()` asset. */
export type ImageSource = MarkerImage | ImageRequireSource;
export type MapMarker = Omit<NativeMapMarker, 'image' | 'hoverImage'> & {
  image?: ImageSource;
  hoverImage?: ImageSource;
};
export type DragPreview = Omit<NativeDragPreview, 'image' | 'hoverImage' | 'strokeColor'> & {
  image?: ImageSource;
  hoverImage?: ImageSource;
  strokeColor?: ColorValue;
};
export type RouteDrag = (
  | { anchors: NonNullable<NativeRouteDrag['anchors']>; anchorMarkerIds?: never; preview?: DragPreview }
  | { anchorMarkerIds: NonNullable<NativeRouteDrag['anchorMarkerIds']>; anchors?: never; preview?: DragPreview }
  | { anchors?: never; anchorMarkerIds?: never; preview: DragPreview & { style: 'peel' } }
);
export type RouteAppearance = Omit<NativeRouteAppearance, 'drag' | 'strokeColor'> & {
  drag?: RouteDrag;
  strokeColor?: ColorValue;
};
export type MapRoute = Omit<NativeMapRoute, 'drag' | 'strokeColor'> & {
  drag?: RouteDrag;
  strokeColor?: ColorValue;
};

export type MapSurfaceProps = Omit<ViewProps, 'children'> & MapOptions & {
  children?: never;
  markers?: MapMarker[];
  routes?: MapRoute[];
  provider: MapProvider;
  /** The camera the map starts at. Read only when the map is created. */
  initialCamera?: InitialCamera;
  /** Fits these coordinates on the first layout. Read only when the map is created. Wins over `initialCamera`. */
  initialFit?: InitialFit;
  onCameraMove?: (event: MapCameraEvent) => void;
  onReady?: () => void;
  onRendered?: () => void;
  onTap?: (event: MapTap) => void;
  /** Taps on the map's built-in points of interest. They do not also emit `onTap`. */
  onPoiTap?: (event: MapPoiTap) => void;
  /** Called with the marker ID when an open marker callout closes. */
  onCalloutClose?: (markerId: string) => void;
  pinDragEnabled?: boolean;
  /** Styles a standalone pin drag. */
  pinDragPreview?: DragPreview;
  /** Display points added around each drop-target marker's icon bounds for `hover` and `end` hit testing. Defaults to 0. */
  dropRadius?: number;
  /** Milliseconds the drag pointer must stay still before emitting a `rest` drag event. Zero or omitted disables `rest` events. */
  dragRestMs?: number;
  /** Spreads overlapping markers into a compact native 3-row grid (4 pt margin) at the current zoom. Defaults to true. */
  clusterMarkers?: boolean;
  onDrag?: (event: MapDragEvent) => void;
  onRef?: (ref: MapSurfaceMethods) => void;
};

const NativeMapSurface = getHostComponent<NativeMapSurfaceProps, MapSurfaceMethods>(
  'MapSurface',
  () => viewConfig,
);

const EMPTY_MARKERS: NativeMapMarker[] = Object.freeze([]) as unknown as NativeMapMarker[];
const EMPTY_ROUTES: NativeMapRoute[] = Object.freeze([]) as unknown as NativeMapRoute[];

/**
 * Each prop crosses into native code only when its identity changes. Keep `markers` and `routes`
 * stable (memoized arrays) to avoid native work; event handlers are stabilized internally.
 */
export function MapSurface({
  markers, routes, initialCamera, initialFit, dragRestMs, onCameraMove, onReady, onRendered, onTap, onPoiTap, onCalloutClose, onDrag, onRef, pinDragPreview,
  mapStyle, mapType, scrollEnabled, zoomEnabled, rotateEnabled, pitchEnabled, showsBuildings, showsIndoors,
  ...viewProps
}: MapSurfaceProps) {
  if (dragRestMs !== undefined && (!Number.isFinite(dragRestMs) || dragRestMs < 0)) {
    throw new Error('dragRestMs must be finite and nonnegative');
  }
  const options = useMemo<MapOptions>(
    () => ({ mapStyle, mapType, scrollEnabled, zoomEnabled, rotateEnabled, pitchEnabled, showsBuildings, showsIndoors }),
    [mapStyle, mapType, scrollEnabled, zoomEnabled, rotateEnabled, pitchEnabled, showsBuildings, showsIndoors],
  );
  const nativeMarkers = useMemo(() => (markers ? prepareMarkers(markers) : EMPTY_MARKERS), [markers]);
  const nativeRoutes = useMemo(() => (routes ? prepareRoutes(routes) : EMPTY_ROUTES), [routes]);
  const nativePinDragPreview = useMemo(
    () => pinDragPreview && preparePreview(pinDragPreview),
    [pinDragPreview],
  );
  const nativeInitialCamera = useMemo(() => initialCamera && validateInitialCamera(initialCamera), [initialCamera]);
  const nativeInitialFit = useMemo(() => initialFit && validateInitialFit(initialFit), [initialFit]);
  const callbacks = useRef({ onCameraMove, onReady, onRendered, onTap, onPoiTap, onCalloutClose, onDrag, onRef });
  useLayoutEffect(() => {
    callbacks.current = { onCameraMove, onReady, onRendered, onTap, onPoiTap, onCalloutClose, onDrag, onRef };
  });
  const [nativeCallbacks] = useState(() => ({
    onCameraMove: callback((event: MapCameraEvent) => callbacks.current.onCameraMove?.(event)),
    onReady: callback(() => callbacks.current.onReady?.()),
    onRendered: callback(() => callbacks.current.onRendered?.()),
    onTap: callback((event: MapTap) => callbacks.current.onTap?.(event)),
    onPoiTap: callback((event: MapPoiTap) => callbacks.current.onPoiTap?.(event)),
    onCalloutClose: callback((markerId: string) => callbacks.current.onCalloutClose?.(markerId)),
    onDrag: callback((event: MapDragEvent) => callbacks.current.onDrag?.(event)),
    onRef: callback((ref: MapSurfaceMethods) => callbacks.current.onRef?.(ref)),
  }));
  return (
    <NativeMapSurface
      {...viewProps}
      markers={nativeMarkers}
      routes={nativeRoutes}
      options={options}
      initialCamera={nativeInitialCamera}
      initialFit={nativeInitialFit}
      dragRestMs={dragRestMs}
      onCameraMove={onCameraMove ? nativeCallbacks.onCameraMove : undefined}
      onReady={onReady ? nativeCallbacks.onReady : undefined}
      onRendered={onRendered ? nativeCallbacks.onRendered : undefined}
      onTap={onTap ? nativeCallbacks.onTap : undefined}
      onPoiTap={onPoiTap ? nativeCallbacks.onPoiTap : undefined}
      onCalloutClose={onCalloutClose ? nativeCallbacks.onCalloutClose : undefined}
      onDrag={onDrag ? nativeCallbacks.onDrag : undefined}
      pinDragPreview={nativePinDragPreview}
      hybridRef={onRef ? nativeCallbacks.onRef : undefined}
    />
  );
}

const HEX_COLOR = /^#[\da-f]{6}([\da-f]{2})?$/i;

function prepareImage(image: ImageSource | undefined): MarkerImage | undefined {
  let resolved: MarkerImage | undefined;
  if (typeof image === 'number') {
    const source = Image.resolveAssetSource(image);
    if (!source?.uri) throw new Error('Unresolvable marker image asset');
    resolved = { uri: source.uri, scale: source.scale };
  } else {
    resolved = image;
  }
  if (resolved && (!resolved.uri || (resolved.scale !== undefined && !positive(resolved.scale)))) {
    throw new Error('Invalid marker image source');
  }
  return resolved;
}

function validateAnchor(anchor: MapPoint | undefined) {
  if (anchor && !(Number.isFinite(anchor.x) && Number.isFinite(anchor.y))) throw new Error('Anchor must be finite');
}

function hexByte(value: number) {
  return value.toString(16).padStart(2, '0');
}

function normalizeStrokeColor(strokeColor: ColorValue | undefined): string | undefined {
  if (strokeColor === undefined) return undefined;
  if (typeof strokeColor === 'string' && HEX_COLOR.test(strokeColor)) return strokeColor;
  const processed = processColor(strokeColor);
  if (typeof processed !== 'number') {
    throw new Error('strokeColor must be a valid color');
  }
  const argb = processed >>> 0;
  const a = (argb >>> 24) & 0xff;
  const r = (argb >>> 16) & 0xff;
  const g = (argb >>> 8) & 0xff;
  const b = argb & 0xff;
  return a === 0xff ? `#${hexByte(r)}${hexByte(g)}${hexByte(b)}` : `#${hexByte(r)}${hexByte(g)}${hexByte(b)}${hexByte(a)}`;
}

/** Shared by routes and drag previews. Returns normalized hex `strokeColor`. */
function prepareStroke({ strokeColor, strokeWidth, dashPattern }: Pick<DragPreview, 'strokeColor' | 'strokeWidth' | 'dashPattern'>): string | undefined {
  const normalizedColor = normalizeStrokeColor(strokeColor);
  if (strokeWidth !== undefined && (!positive(strokeWidth) || strokeWidth > 3.4028234663852886e38)) {
    throw new Error('strokeWidth must be positive and within the native float range');
  }
  if (dashPattern !== undefined && (dashPattern.length === 0 || dashPattern.length % 2 !== 0 || !dashPattern.every(positive))) {
    throw new Error('dashPattern must be a nonempty, even-length list of positive lengths');
  }
  return normalizedColor;
}

function preparePreview(preview: DragPreview): NativeDragPreview {
  if (preview.style !== undefined && preview.style !== 'simple' && preview.style !== 'peel') {
    throw new Error('Drag preview style must be simple or peel');
  }
  const strokeColor = prepareStroke(preview);
  const image = prepareImage(preview.image);
  const hoverImage = prepareImage(preview.hoverImage);
  validateAnchor(preview.anchor);
  const offset = preview.offset;
  if (offset && !(Number.isFinite(offset.x) && Number.isFinite(offset.y))) {
    throw new Error('Drag preview offset must be finite');
  }
  if (strokeColor === preview.strokeColor && image === preview.image && hoverImage === preview.hoverImage) {
    return preview as NativeDragPreview;
  }
  return { ...preview, strokeColor, image, hoverImage };
}

/** Resolves `require()` marker assets and validates markers in a single pass. */
function prepareMarkers(markers: MapMarker[]): NativeMapMarker[] {
  const ids = new Set<string>();
  let resolved: NativeMapMarker[] | undefined;
  for (let i = 0; i < markers.length; i++) {
    const marker = markers[i];
    if (!marker.id || ids.has(marker.id)) {
      throw new Error('Map feature IDs must be nonempty and unique within each collection');
    }
    ids.add(marker.id);
    validateCoordinate(marker.coordinate);
    validateAnchor(marker.anchor);
    if (marker.zIndex !== undefined && !Number.isFinite(marker.zIndex)) {
      throw new Error('Marker zIndex must be finite');
    }
    const image = prepareImage(marker.image);
    const hoverImage = prepareImage(marker.hoverImage);
    if (image !== marker.image || hoverImage !== marker.hoverImage) {
      if (!resolved) resolved = (markers as NativeMapMarker[]).slice(0, i);
      resolved.push({ ...marker, image, hoverImage });
    } else if (resolved) {
      resolved.push(marker as NativeMapMarker);
    }
  }
  return resolved ?? (markers as NativeMapMarker[]);
}

/** Resolves `require()` route preview assets and validates routes in a single pass. */
function prepareRoutes(routes: MapRoute[]): NativeMapRoute[] {
  const ids = new Set<string>();
  let resolved: NativeMapRoute[] | undefined;
  for (let i = 0; i < routes.length; i++) {
    const route = routes[i];
    if (!route.id || ids.has(route.id)) {
      throw new Error('Map feature IDs must be nonempty and unique within each collection');
    }
    ids.add(route.id);
    const coordinates = route.coordinates;
    if (coordinates.length < 2) throw new Error('A route needs at least two coordinates');
    for (let j = 0; j < coordinates.length; j++) validateCoordinate(coordinates[j]);

    let nextRoute = route as NativeMapRoute;
    const drag = route.drag;
    if (drag) {
      const { anchors, anchorMarkerIds, preview } = drag;
      if (anchors !== undefined && anchorMarkerIds === undefined && anchors.length > 0) {
        for (let j = 0; j < anchors.length; j++) validateCoordinate(anchors[j]);
      } else if (anchors === undefined && anchorMarkerIds === undefined && preview?.style === 'peel') {
        // Peel previews and their simple fallback use the route endpoints.
      } else if (anchorMarkerIds === undefined || anchors !== undefined || anchorMarkerIds.length === 0) {
        throw new Error('A draggable route needs either anchors or anchorMarkerIds');
      } else {
        const seen = new Set<string>();
        for (let j = 0; j < anchorMarkerIds.length; j++) {
          const anchorId = anchorMarkerIds[j];
          if (typeof anchorId !== 'string' || anchorId.length === 0 || seen.has(anchorId)) {
            throw new Error('Drag anchor marker IDs must be nonempty and unique');
          }
          seen.add(anchorId);
        }
      }
      if (preview) {
        const nativePreview = preparePreview(preview);
        if (nativePreview !== preview) {
          nextRoute = { ...route, drag: { ...drag, preview: nativePreview } } as NativeMapRoute;
          if (!resolved) resolved = (routes as NativeMapRoute[]).slice(0, i);
        }
      }
    }
    const strokeColor = prepareStroke(route);
    if (strokeColor !== route.strokeColor) {
      nextRoute = { ...nextRoute, strokeColor };
      if (!resolved) resolved = (routes as NativeMapRoute[]).slice(0, i);
    }
    if (route.zIndex !== undefined && !Number.isFinite(route.zIndex)) throw new Error('Route zIndex must be finite');
    if (route.hitSlop !== undefined && (!Number.isFinite(route.hitSlop) || route.hitSlop < 0)) {
      throw new Error('Route hitSlop must be finite and nonnegative');
    }
    if (resolved) resolved.push(nextRoute);
  }
  return resolved ?? (routes as NativeMapRoute[]);
}

function validateInitialCamera(camera: InitialCamera) {
  validateCoordinate(camera.center);
  if (!Number.isFinite(camera.zoom)) throw new Error('Camera zoom must be finite');
  if (camera.padding) validatePadding(camera.padding);
  return camera;
}

function validateInitialFit(fit: InitialFit) {
  if (fit.coordinates.length === 0) throw new Error('initialFit needs a coordinate');
  for (let i = 0; i < fit.coordinates.length; i++) validateCoordinate(fit.coordinates[i]);
  if (fit.padding) validatePadding(fit.padding);
  if (fit.maxZoom !== undefined && !Number.isFinite(fit.maxZoom)) throw new Error('maxZoom must be finite');
  return fit;
}

function validatePadding({ top, right, bottom, left }: EdgePadding) {
  if (![top, right, bottom, left].every((value) => Number.isFinite(value) && value >= 0)) {
    throw new Error('Padding must be finite and nonnegative');
  }
}

function validateCoordinate({ latitude, longitude }: NativeMapMarker['coordinate']) {
  if (!(Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180)) {
    throw new Error('Map coordinate is out of range');
  }
}

function positive(value: number) {
  return Number.isFinite(value) && value > 0;
}
