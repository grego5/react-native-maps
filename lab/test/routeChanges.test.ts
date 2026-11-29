import assert from 'node:assert/strict';
import { diffRoutes, emptySent, fullChanges } from '../../src/routeChanges.ts';
import type { MapRoute } from '../../src/MapSurface.nitro.ts';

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
  const sent = emptySent();
  const changes = diffRoutes(sent, [routeA(), routeB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((route) => route.id), ['a', 'b']);
  assert.deepEqual(changes.restyle, []);
  assert.deepEqual(changes.remove, []);
  assert.deepEqual(changes.order, ['a', 'b']);
}

// 2. Same array again.
{
  const sent = emptySent();
  const routes = [routeA(), routeB()];
  diffRoutes(sent, routes);
  assert.equal(diffRoutes(sent, routes), undefined);
}

// 3. Rebuilt objects with the same coordinates reference and equal style values.
{
  const sent = emptySent();
  diffRoutes(sent, [routeA(), routeB()]);
  assert.equal(diffRoutes(sent, [routeA(), routeB()]), undefined);
}

// 4. New coordinates array with identical values.
{
  const sent = emptySent();
  diffRoutes(sent, [routeA(), routeB()]);
  const changes = diffRoutes(sent, [routeA({ coordinates: lineA.map((c) => ({ ...c })) }), routeB()]);
  assert.ok(changes);
  assert.deepEqual(changes.set.map((route) => route.id), ['a']);
  assert.deepEqual(changes.restyle, []);
  assert.equal(changes.order, undefined);
}

// 5. strokeColor change restyles without geometry.
{
  const sent = emptySent();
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
  const sent = emptySent();
  diffRoutes(sent, [routeA({ spans: [{ from: 2, strokeColor: '#0000FF' }] })]);
  const moved = diffRoutes(sent, [routeA({ spans: [{ from: 3, strokeColor: '#0000FF' }] })]);
  assert.ok(moved);
  assert.deepEqual(moved.restyle.map((change) => change.id), ['a']);
  assert.deepEqual(moved.set, []);
  assert.equal(diffRoutes(sent, [routeA({ spans: [{ from: 3, strokeColor: '#0000FF' }] })]), undefined);
}

// 7. Removed route.
{
  const sent = emptySent();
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
  const sent = emptySent();
  const a = routeA();
  const b = routeB();
  diffRoutes(sent, [a, b]);
  assert.deepEqual(diffRoutes(sent, [b, a]), { set: [], restyle: [], remove: [], order: ['b', 'a'] });
}

// 9. Full changes.
{
  const sent = emptySent();
  diffRoutes(sent, [routeB()]);
  const routes = [routeA(), routeB()];
  const full = fullChanges(sent, routes);
  assert.deepEqual(full.set.map((route) => route.id), ['a', 'b']);
  assert.deepEqual(full.restyle, []);
  assert.deepEqual(full.remove, []);
  assert.deepEqual(full.order, ['a', 'b']);
  assert.equal(diffRoutes(sent, routes), undefined);
  assert.deepEqual(fullChanges(emptySent(), []), { set: [], restyle: [], remove: [], order: [] });
}

console.log('routeChanges: all cases passed');
