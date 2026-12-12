import type { HybridView, HybridViewProps, HybridViewMethods } from 'react-native-nitro-modules';
export interface Coordinate {
  latitude: number;
  longitude: number;
}

export interface MarkerImage {
  uri: string;
  scale?: number;
}

export interface MapMarker {
  id: string;
  coordinate: Coordinate;
  title?: string;
  /** The callout's second line, under `title`. */
  description?: string;
  image?: MarkerImage;
  /** Registered image asset swapped onto this native marker while hovered during a drag. */
  hoverImage?: MarkerImage;
  /** The `hoverImage` point placed on the coordinate while hovered, as fractions of the image size. Defaults to `anchor`. */
  hoverAnchor?: MapPoint;
  /** The image point placed on the coordinate, as fractions of the image size. Defaults to `{ x: 0.5, y: 1 }`. */
  anchor?: MapPoint;
  /** Markers draw from low to high; input order breaks ties. Defaults to 0. Markers always draw above routes. */
  zIndex?: number;
  /** Whether dragging over this marker reports it in `onDrag` `hover` and `end` events. Defaults to false. */
  dropTarget?: boolean;
}

export type DragPreviewStyle = 'simple' | 'peel' | 'magnetic';

/** Styles the drag preview: connectors from each anchor and the pin at the lifted point. */
export interface DragPreview {
  /** Route preview geometry. Defaults to simple connectors. */
  style?: DragPreviewStyle;
  /** Connector color, hex RGB or RGBA. Defaults to #007AFF. */
  strokeColor?: string;
  /** Connector width in display points. Defaults to 3. */
  strokeWidth?: number;
  /** Dash and gap lengths in display points for simple straight connectors. Omitted draws solid connectors. */
  dashPattern?: number[];
  /** Replaces the default 6-point circle. */
  image?: MarkerImage;
  /** Default registered image asset swapped onto a hovered drop-target marker when it does not set its own `hoverImage`. */
  hoverImage?: MarkerImage;
  /** Anchor used with the fallback `hoverImage` when the hovered marker does not set its own `hoverAnchor`. */
  hoverAnchor?: MapPoint;
  /** The image point placed on the lifted point, as fractions of the image size. Defaults to `{ x: 0.5, y: 1 }`. */
  anchor?: MapPoint;
  /** Offset from the finger in display points. Defaults to `{ x: 0, y: -32 }`. */
  offset?: MapPoint;
}

export interface RouteDrag {
  /** Fixed connector origins. Set either anchors or anchorMarkerIds. */
  anchors?: Coordinate[];
  /** IDs of the markers whose coordinates supply the connector origins. */
  anchorMarkerIds?: string[];
  preview?: DragPreview;
}

export interface RouteSpan {
  /** Start position as a coordinate index. A fraction starts the span inside that segment. */
  from: number;
  /** Hex RGB or RGBA, with a leading #. */
  strokeColor: string;
}

export interface RouteAppearance {
  /** Hex RGB or RGBA, with a leading #. */
  strokeColor?: string;
  /** Width in display points. */
  strokeWidth?: number;
  zIndex?: number;
  /** Alternating dash and gap lengths in display points. Omitted draws a solid line. */
  dashPattern?: number[];
  /**
   * Each span colors the route from its `from` to the next span's `from`, or to the end.
   * Before the first span the route uses `strokeColor`. Not allowed together with `dashPattern`.
   */
  spans?: RouteSpan[];
  /** A long press on this route draws a preview from each anchor to the pin. */
  drag?: RouteDrag;
}

export interface RouteStyle extends RouteAppearance {
  /** Tap radius in display points. Zero or omitted disables route hits. */
  hitSlop?: number;
}

export interface MapRoute extends RouteStyle {
  id: string;
  coordinates: Coordinate[];
}

export interface RouteRestyle {
  id: string;
  style: RouteStyle;
}

export interface RouteChanges {
  /** New routes and routes with new geometry, with their full style. */
  set: MapRoute[];
  /** Existing routes whose style changed. `style` replaces the whole stored style. */
  restyle: RouteRestyle[];
  remove: string[];
  /** Every route ID in input order. Sent only when the order changed. */
  order?: string[];
}

export interface MarkerChanges {
  /** New markers and markers with any changed field, in full. */
  set: MapMarker[];
  remove: string[];
  /** Every marker ID in input order. Sent only when the order changed. */
  order?: string[];
}

export interface FeatureChanges {
  markers?: MarkerChanges;
  routes?: RouteChanges;
}

export type MapProvider = 'apple' | 'google';

export type MapType = 'standard' | 'none';

export interface MapOptions {
  /** Google style JSON. Google maps only. */
  mapStyle?: string;
  /** `'none'` hides the base map on Google maps. */
  mapType?: MapType;
  scrollEnabled?: boolean;
  zoomEnabled?: boolean;
  rotateEnabled?: boolean;
  pitchEnabled?: boolean;
  showsBuildings?: boolean;
  /** Google maps only. */
  showsIndoors?: boolean;
}

export interface MapPoint {
  x: number;
  y: number;
}

export interface MapTap {
  coordinate: Coordinate;
  point: MapPoint;
  markerId?: string;
  routeIds: string[];
}

export interface MapPoiTap {
  /** Google Place ID on Google maps; the Apple map item identifier on MapKit (iOS 18+), when available. */
  placeId?: string;
  name: string;
  coordinate: Coordinate;
}

export type MapDragPhase = 'start' | 'rest' | 'hover' | 'end' | 'cancel';

export interface MapDragEvent {
  phase: MapDragPhase;
  coordinate: Coordinate;
  point: MapPoint;
  /** The route whose anchors are previewed: `routeIds[0]`. */
  routeId?: string;
  /** Every draggable route under the press, nearest first; the same on every event of one drag. */
  routeIds: string[];
  /** On `hover` and `end`: the top-ranked hovered drop-target marker (`markerIds[0]`), if any. */
  targetId?: string;
  /** Screen point of `targetId`'s coordinate in display points, when `targetId` is set. */
  targetPoint?: MapPoint;
  /** On `hover` and `end`: all eligible drop-target markers whose hit area contains the lifted point, highest `zIndex` first, then nearest, then input order. All listed markers swap to their active `hoverImage` while hovered. */
  markerIds: string[];
}

export interface MapFeatureHits {
  /** Markers whose coordinate lies within the radius, nearest first. */
  markerIds: string[];
  /** Routes within the larger of the radius and their `hitSlop`, nearest first. */
  routeIds: string[];
}

/** `zoom` uses Google zoom levels on every provider. */
export interface MapCamera {
  center: Coordinate;
  zoom: number;
}

export type MapCameraPhase = 'start' | 'idle';

export interface MapCameraEvent {
  phase: MapCameraPhase;
  camera: MapCamera;
}

/** Display points kept clear around the area a camera operation centers in. */
export interface EdgePadding {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

export interface CameraMove {
  /** Milliseconds. Zero or omitted moves at once. */
  duration?: number;
  /** The camera centers in the area inside this padding. */
  padding?: EdgePadding;
}

export interface CameraFit {
  padding?: EdgePadding;
  /** The closest zoom the fit may use. */
  maxZoom?: number;
  /** Milliseconds. Zero or omitted moves at once. */
  duration?: number;
}

/** `pan` keeps the zoom; `fit` moves as `fitCoordinates` does. */
export type CameraReveal = 'none' | 'pan' | 'fit';

export interface InitialCamera extends MapCamera {
  /** The camera centers in the area inside this padding. */
  padding?: EdgePadding;
}

export interface InitialFit {
  coordinates: Coordinate[];
  padding?: EdgePadding;
  maxZoom?: number;
}

export interface MapSurfaceProps extends HybridViewProps {
  provider: MapProvider;
  options?: MapOptions;
  /** Read when the map is created. */
  initialCamera?: InitialCamera;
  /** Read when the map is created and applied on its first layout. Wins over `initialCamera`. */
  initialFit?: InitialFit;
  onCameraMove?: (event: MapCameraEvent) => void;
  onReady?: () => void;
  onRendered?: () => void;
  onTap?: (event: MapTap) => void;
  /** Taps on the map's built-in points of interest. On MapKit, POIs are selectable only while this is set. */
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
  onDrag?: (event: MapDragEvent) => void;
}

export interface MapSurfaceMethods extends HybridViewMethods {
  setCamera(center: Coordinate, zoom: number, move?: CameraMove): Promise<void>;
  getCamera(): Promise<MapCamera>;
  fitCoordinates(coordinates: Coordinate[], fit?: CameraFit): Promise<void>;
  revealCoordinates(coordinates: Coordinate[], fit?: CameraFit): Promise<CameraReveal>;
  cameraFor(coordinates: Coordinate[], fit?: CameraFit): Promise<MapCamera>;
  project(coordinate: Coordinate): Promise<MapPoint>;
  unproject(point: MapPoint): Promise<Coordinate>;
  takeSnapshot(): Promise<string>;
  cancelDrag(): Promise<void>;
  /** Markers and routes near a point in display points, nearest first. */
  queryFeatures(point: MapPoint, radius: number): Promise<MapFeatureHits>;
  /** Opens this marker's callout and closes any other. Rejects for an unknown ID. */
  showCallout(markerId: string): Promise<void>;
  hideCallout(): Promise<void>;
  /** Private: called by the MapSurface wrapper. */
  applyFeatureChanges(changes: FeatureChanges): void;
}

export type MapSurface = HybridView<MapSurfaceProps, MapSurfaceMethods>;
