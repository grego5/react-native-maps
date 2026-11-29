import type { DragPreview, MapPoint, MapRoute, MarkerImage, RouteChanges, RouteDrag, RouteSpan, RouteStyle } from './MapSurface.nitro';

/** Native-prepared routes last sent to one native surface; key order is input order. */
export interface SentRoutes {
  byId: Map<string, MapRoute>;
}

export function emptySent(): SentRoutes {
  return { byId: new Map() };
}

/** Compares `next` with `sent`, replaces `sent` with `next`, and returns the changes, or `undefined` when nothing changed. */
export function diffRoutes(sent: SentRoutes, next: readonly MapRoute[]): RouteChanges | undefined {
  const set: MapRoute[] = [];
  const restyle: RouteChanges['restyle'] = [];
  const remove: string[] = [];
  const byId = new Map<string, MapRoute>();
  const sentIds = sent.byId.keys();
  let orderChanged = sent.byId.size !== next.length;
  for (const route of next) {
    byId.set(route.id, route);
    if (!orderChanged && sentIds.next().value !== route.id) orderChanged = true;
    const prev = sent.byId.get(route.id);
    if (prev === route) continue;
    if (!prev || prev.coordinates !== route.coordinates) {
      set.push(route);
    } else if (!sameRouteStyle(prev, route)) {
      restyle.push({ id: route.id, style: routeStyle(route) });
    }
  }
  for (const id of sent.byId.keys()) {
    if (!byId.has(id)) remove.push(id);
  }
  sent.byId = byId;
  if (set.length === 0 && restyle.length === 0 && remove.length === 0 && !orderChanged) return undefined;
  return orderChanged ? { set, restyle, remove, order: [...byId.keys()] } : { set, restyle, remove };
}

/** Resets `sent` to `next` and returns every route as new. */
export function fullChanges(sent: SentRoutes, next: readonly MapRoute[]): RouteChanges {
  const byId = new Map<string, MapRoute>();
  for (const route of next) byId.set(route.id, route);
  sent.byId = byId;
  return { set: [...next], restyle: [], remove: [], order: [...byId.keys()] };
}

function routeStyle(route: MapRoute): RouteStyle {
  return {
    strokeColor: route.strokeColor,
    strokeWidth: route.strokeWidth,
    zIndex: route.zIndex,
    dashPattern: route.dashPattern,
    spans: route.spans,
    drag: route.drag,
    hitSlop: route.hitSlop,
  };
}

function sameRouteStyle(a: RouteStyle, b: RouteStyle) {
  return a.strokeColor === b.strokeColor
    && a.strokeWidth === b.strokeWidth
    && a.zIndex === b.zIndex
    && a.hitSlop === b.hitSlop
    && sameNumbers(a.dashPattern, b.dashPattern)
    && sameSpans(a.spans, b.spans)
    && sameDrag(a.drag, b.drag);
}

function sameStrings(a: readonly string[], b: readonly string[]) {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

function sameNumbers(a: readonly number[] | undefined, b: readonly number[] | undefined) {
  if (a === b) return true;
  if (!a || !b || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

function sameSpans(a: readonly RouteSpan[] | undefined, b: readonly RouteSpan[] | undefined) {
  if (a === b) return true;
  if (!a || !b || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i].from !== b[i].from || a[i].strokeColor !== b[i].strokeColor) return false;
  }
  return true;
}

function sameDrag(a: RouteDrag | undefined, b: RouteDrag | undefined) {
  if (a === b) return true;
  if (!a || !b) return false;
  return sameAnchors(a.anchors, b.anchors)
    && (a.anchorMarkerIds === b.anchorMarkerIds
      || (!!a.anchorMarkerIds && !!b.anchorMarkerIds && sameStrings(a.anchorMarkerIds, b.anchorMarkerIds)))
    && samePreview(a.preview, b.preview);
}

function sameAnchors(a: RouteDrag['anchors'], b: RouteDrag['anchors']) {
  if (a === b) return true;
  if (!a || !b || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i].latitude !== b[i].latitude || a[i].longitude !== b[i].longitude) return false;
  }
  return true;
}

function samePreview(a: DragPreview | undefined, b: DragPreview | undefined) {
  if (a === b) return true;
  if (!a || !b) return false;
  return a.style === b.style
    && a.strokeColor === b.strokeColor
    && a.strokeWidth === b.strokeWidth
    && sameNumbers(a.dashPattern, b.dashPattern)
    && sameImage(a.image, b.image)
    && sameImage(a.hoverImage, b.hoverImage)
    && samePoint(a.anchor, b.anchor)
    && samePoint(a.hoverAnchor, b.hoverAnchor)
    && samePoint(a.offset, b.offset);
}

function sameImage(a: MarkerImage | undefined, b: MarkerImage | undefined) {
  return a === b || (!!a && !!b && a.uri === b.uri && a.scale === b.scale);
}

function samePoint(a: MapPoint | undefined, b: MapPoint | undefined) {
  return a === b || (!!a && !!b && a.x === b.x && a.y === b.y);
}
