import assert from 'node:assert/strict';
import { diffMarkers, diffRoutes, emptySentRoutes, emptySentMarkers, fullRouteChanges, fullMarkerChanges } from '../../src/featureChanges.ts';
import type { MapMarker, MapRoute } from '../../src/MapSurface.nitro.ts';

const lineA = [{ latitude: 0, longitude: 0 }, { latitude: 1, longitude: 1 }, { latitude: 2, longitude: 2 }, { latitude: 3, longitude: 3 }, { latitude: 4, longitude: 4 }];
const lineB = [{ latitude: 10, longitude: 10 }, { latitude: 11, longitude: 11 }];

function routeA(overrides: Partial<MapRoute> = {}): MapRoute {
  return {
    id: 'a',
    coordinates: lineA,
    strokeColor: '#FF0000',
    strokeWidth: 4,
    drag: {
      anchorMarkerIds: ['m1', 'm2'],
      preview: { style: 'simple', strokeColor: '#00FF00', dashPattern: [4, 2], image: { uri: 'pin', scale: 2 }, offset: { x: 0, y: -32 } },
    },
    ...overrides,
  };
}

function routeB(overrides: Partial<MapRoute> = {}): MapRoute {
  return { id: 'b', coordinates: lineB, hitSlop: 8, ...overrides };
}

// 1. Empty to two routes.
{
  const sent = emptySentRoutes();
  const changes = diffRoutes(sent, [routeA(), routeB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((route) => route.id), ['a', 'b']);
  assert.deepEqual(changes.restyle, []);
  assert.deepEqual(changes.remove, []);
  assert.deepEqual(changes.order, ['a', 'b']);
}

// 2. Same array again.
{
  const sent = emptySentRoutes();
  const routes = [routeA(), routeB()];
  diffRoutes(sent, routes);
  assert.equal(diffRoutes(sent, routes), undefined);
}

// 3. Rebuilt objects with the same coordinates reference and equal style values.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeA(), routeB()]);
  assert.equal(diffRoutes(sent, [routeA(), routeB()]), undefined);
}

// 4. New coordinates array with identical values.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeA(), routeB()]);
  const changes = diffRoutes(sent, [routeA({ coordinates: lineA.map((c) => ({ ...c })) }), routeB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((route) => route.id), ['a']);
  assert.deepEqual(changes.restyle, []);
  assert.equal(changes.order, undefined);
}

// 5. strokeColor change restyles without geometry.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeA(), routeB()]);
  const changes = diffRoutes(sent, [routeA({ strokeColor: '#0000FF' }), routeB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set, []);
  assert.equal(changes.restyle.length, 1);
  const [restyle] = changes.restyle;
  assert.equal(restyle.id, 'a');
  assert.equal(restyle.style.strokeColor, '#0000FF');
  assert.equal('id' in restyle.style, false);
  assert.equal('coordinates' in restyle.style, false);
  assert.equal(changes.order, undefined);
}

// 6. Spans compare by value.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeA({ spans: [{ from: 2, strokeColor: '#0000FF' }] })]);
  const moved = diffRoutes(sent, [routeA({ spans: [{ from: 3, strokeColor: '#0000FF' }] })]);
  assert.ok(moved);
  assert.deepEqual(moved.restyle.map((change) => change.id), ['a']);
  assert.deepEqual(moved.set, []);
  assert.equal(diffRoutes(sent, [routeA({ spans: [{ from: 3, strokeColor: '#0000FF' }] })]), undefined);
}

// 7. Removed route.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeA(), routeB()]);
  const changes = diffRoutes(sent, [routeA()]);
  assert.ok(changes);
  assert.deepEqual(changes.remove, ['b']);
  assert.deepEqual(changes.order, ['a']);
  assert.deepEqual(changes.set, []);
  assert.deepEqual(changes.restyle, []);
}

// 8. Swapped order only.
{
  const sent = emptySentRoutes();
  const a = routeA();
  const b = routeB();
  diffRoutes(sent, [a, b]);
  assert.deepEqual(diffRoutes(sent, [b, a]), { set: [], restyle: [], remove: [], order: ['b', 'a'] });
}

// 9. Full changes.
{
  const sent = emptySentRoutes();
  diffRoutes(sent, [routeB()]);
  const routes = [routeA(), routeB()];
  const full = fullRouteChanges(sent, routes);
  assert.deepEqual(full.set.map((route) => route.id), ['a', 'b']);
  assert.deepEqual(full.restyle, []);
  assert.deepEqual(full.remove, []);
  assert.deepEqual(full.order, ['a', 'b']);
  assert.equal(diffRoutes(sent, routes), undefined);
  assert.deepEqual(fullRouteChanges(emptySentRoutes(), []), { set: [], restyle: [], remove: [], order: [] });
}

function markerA(overrides: Partial<MapMarker> = {}): MapMarker {
  return {
    id: 'a',
    coordinate: { latitude: 1, longitude: 2 },
    title: 'A',
    image: { uri: 'pin', scale: 2 },
    anchor: { x: 0.5, y: 1 },
    zIndex: 1,
    dropTarget: true,
    ...overrides,
  };
}

function markerB(overrides: Partial<MapMarker> = {}): MapMarker {
  return { id: 'b', coordinate: { latitude: 3, longitude: 4 }, ...overrides };
}

// Markers 1. Empty to two markers.
{
  const sent = emptySentMarkers();
  const changes = diffMarkers(sent, [markerA(), markerB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((marker) => marker.id), ['a', 'b']);
  assert.deepEqual(changes.remove, []);
  assert.deepEqual(changes.order, ['a', 'b']);
}

// Markers 2. Same array again.
{
  const sent = emptySentMarkers();
  const markers = [markerA(), markerB()];
  diffMarkers(sent, markers);
  assert.equal(diffMarkers(sent, markers), undefined);
}

// Markers 3. Rebuilt objects, including coordinate, image, and anchor objects, with equal values.
{
  const sent = emptySentMarkers();
  diffMarkers(sent, [markerA(), markerB()]);
  assert.equal(diffMarkers(sent, [markerA(), markerB({ title: undefined })]), undefined);
}

// Markers 4. One marker moved.
{
  const sent = emptySentMarkers();
  diffMarkers(sent, [markerA(), markerB()]);
  const changes = diffMarkers(sent, [markerA(), markerB({ coordinate: { latitude: 3, longitude: 5 } })]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((marker) => marker.id), ['b']);
  assert.deepEqual(changes.remove, []);
  assert.equal(changes.order, undefined);
}

// Markers 5. Image with a different uri.
{
  const sent = emptySentMarkers();
  diffMarkers(sent, [markerA(), markerB()]);
  const changes = diffMarkers(sent, [markerA({ image: { uri: 'other', scale: 2 } }), markerB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((marker) => marker.id), ['a']);
  assert.equal(changes.order, undefined);
}

// Markers 6. Removed marker.
{
  const sent = emptySentMarkers();
  diffMarkers(sent, [markerA(), markerB()]);
  const changes = diffMarkers(sent, [markerA()]);
  assert.ok(changes);
  assert.deepEqual(changes.set, []);
  assert.deepEqual(changes.remove, ['b']);
  assert.deepEqual(changes.order, ['a']);
}

// Markers 7. Reordered with no field change.
{
  const sent = emptySentMarkers();
  const a = markerA(), b = markerB();
  diffMarkers(sent, [a, b]);
  const changes = diffMarkers(sent, [b, a]);
  assert.ok(changes);
  assert.deepEqual(changes.set, []);
  assert.deepEqual(changes.remove, []);
  assert.deepEqual(changes.order, ['b', 'a']);
}

// Markers 8. Full changes with no markers.
{
  const sent = emptySentMarkers();
  diffMarkers(sent, [markerA()]);
  assert.deepEqual(fullMarkerChanges(sent, []), { set: [], remove: [], order: [] });
  assert.equal(sent.byId.size, 0);
}

console.log('featureChanges: all cases passed');
