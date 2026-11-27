import createModule from './peel.js';

const model = await createModule();
const byId = (id) => document.getElementById(id);
const canvas = byId('canvas');
const context = canvas.getContext('2d');
const routeOffsetX = (canvas.width - 760) / 2;
const routeOffsetY = (canvas.height - 380) / 2;
context.translate(routeOffsetX, routeOffsetY);
context.lineJoin = 'round';
context.lineCap = 'round';
const status = byId('status');
const flexibleOutputBytes = 596;
let output = 0;
let outputBytes = 0;

let preset;
let trace;
let session = 0;
let frame = 0;
let previewing = false;
let timer;
let pointer;
let recordedAt;
let sliderTrace;
let selection = 0;

function parse(text) {
  const tokens = text.trim().split(/\s+/);
  let cursor = 0;
  function expect(word) {
    if (tokens[cursor++] !== word) throw new Error('Expected ' + word);
  }
  function number() {
    const token = tokens[cursor++];
    const value = Number(token);
    if (!token || !Number.isFinite(value)) throw new Error('Invalid number in trace');
    return value;
  }
  function count(minimum, stride) {
    const value = number();
    if (!Number.isInteger(value) || value < minimum || value * stride > tokens.length - cursor) {
      throw new Error('Invalid record count');
    }
    return value;
  }
  const pair = () => [number(), number()];
  expect('peel');
  expect('1');
  let mode = 'flexible';
  if (tokens[cursor] === 'mode') {
    cursor++;
    mode = tokens[cursor++];
    if (!['release', 'flexible'].includes(mode)) throw new Error('Unknown drag mode');
  }
  expect('offset');
  const offset = pair();
  expect('route');
  const route = Array.from({length: count(2, 2)}, pair);
  expect('press');
  const press = pair();
  expect('targets');
  const targets = Array.from({length: count(1, 3)}, () => [number(), ...pair()]);
  if (cursor !== tokens.length || targets.some(([time], index) => time < (targets[index - 1]?.[0] ?? 0))) {
    throw new Error('Invalid trace timestamps or trailing data');
  }
  return {offset, route, press, targets, mode};
}

function serialize({offset, route, press, targets, mode}) {
  return ['peel 1', ...(mode === 'release' ? ['mode release'] : []), 'offset ' + offset.join(' '), 'route ' + route.length,
    ...route.map((point) => point.join(' ')), 'press ' + press.join(' '),
    'targets ' + targets.length, ...targets.map((target) => target.join(' ')), ''].join('\n');
}

function pause() {
  clearTimeout(timer);
  timer = undefined;
}

function start(next) {
  pause();
  const xy = Float32Array.from(next.route.flat());
  const input = model._malloc(xy.byteLength);
  model.HEAPF32.set(xy, input / 4);
  const release = next.mode === 'release';
  const nextBytes = release ? model._peelReleaseOutputBytes(next.route.length) : flexibleOutputBytes;
  const nextOutput = nextBytes && model._malloc(nextBytes);
  const argumentsForStart = [input, next.route.length, ...next.press, ...next.targets[0].slice(1)];
  const nextSession = nextOutput && (release ? model._peelReleaseStart(...argumentsForStart)
    : model._peelDragStart(...argumentsForStart, nextOutput, nextBytes));
  model._free(input);
  if (!nextSession) {
    model._free(nextOutput);
    throw new Error('The model could not start this route');
  }
  if (trace?.mode === 'release') model._peelReleaseDestroy(session);
  else model._peelDragDestroy(session);
  model._free(output);
  output = nextOutput;
  outputBytes = nextBytes;
  session = nextSession;
  trace = next;
  frame = 0;
  previewing = false;
  draw();
}

function show(index) {
  const [, x, y] = trace.targets[index];
  const step = trace.mode === 'release' ? model._peelReleaseStep : model._peelDragStep;
  if (!step(session, x, y, output, outputBytes)) {
    throw new Error('The model rejected this target');
  }
  frame = index;
  previewing = true;
  draw();
}

function draw() {
  const startPoint = trace.route[0];
  const count = model.HEAPU32[output / 4];
  context.clearRect(-routeOffsetX, -routeOffsetY, canvas.width, canvas.height);
  if (!previewing) {
    context.beginPath();
    context.moveTo(...startPoint);
    for (const point of trace.route.slice(1)) context.lineTo(...point);
    context.strokeStyle = '#1b55b4';
    context.lineWidth = 4;
    context.stroke();
    status.textContent = 'Ready · ' + trace.targets.length + ' recorded frames';
    return;
  }
  if (byId('reference').checked) {
    context.beginPath();
    context.moveTo(...startPoint);
    for (const point of trace.route.slice(1)) context.lineTo(...point);
    context.setLineDash([7, 6]);
    context.strokeStyle = '#8793a8';
    context.lineWidth = 2;
    context.stroke();
    context.setLineDash([]);
  }

  const release = trace.mode === 'release';
  let targetX;
  let targetY;
  if (release) {
    const leftHeldCount = model.HEAPU32[output / 4 + 1];
    const rightHeldStart = model.HEAPU32[output / 4 + 2];
    const header = model.HEAPF32.subarray(output / 4 + 3, output / 4 + 7);
    const [pinX, pinY, startX, startY] = header;
    targetX = pinX;
    targetY = pinY;
    const curves = model.HEAPF32.subarray(output / 4 + 7, output / 4 + 7 + count * 6);
    const endX = curves[count * 6 - 2];
    const endY = curves[count * 6 - 1];

    if (leftHeldCount > 0) {
      context.beginPath();
      context.moveTo(...trace.route[0]);
      for (let i = 1; i < leftHeldCount; i++) context.lineTo(...trace.route[i]);
      context.lineTo(startX, startY);
      context.strokeStyle = '#53647d';
      context.lineWidth = 4;
      context.stroke();
    }
    if (rightHeldStart < trace.route.length) {
      context.beginPath();
      context.moveTo(endX, endY);
      for (let i = rightHeldStart; i < trace.route.length; i++) context.lineTo(...trace.route[i]);
      context.strokeStyle = '#53647d';
      context.lineWidth = 4;
      context.stroke();
    }
    context.beginPath();
    context.moveTo(startX, startY);
    for (let curve = 0; curve < count; curve++) {
      const i = curve * 6;
      context.bezierCurveTo(...curves.subarray(i, i + 6));
    }
    context.strokeStyle = '#1b55b4';
    context.lineWidth = 4;
    context.stroke();
  } else {
    const values = model.HEAPF32.subarray(output / 4 + 1, output / 4 + 5 + count * 6);
    context.beginPath();
    context.moveTo(...startPoint);
    for (let curve = 0; curve < count; curve++) {
      const i = 4 + curve * 6;
      context.bezierCurveTo(...values.subarray(i, i + 6));
    }
    context.strokeStyle = '#1b55b4';
    context.lineWidth = 4;
    context.stroke();

    const [grabX, grabY, x, y] = values;
    targetX = x;
    targetY = y;
    context.beginPath();
    context.moveTo(grabX, grabY);
    context.lineTo(targetX, targetY);
    context.stroke();
  }

  context.beginPath();
  context.moveTo(targetX, targetY);
  context.bezierCurveTo(targetX - 5, targetY - 6, targetX - 8, targetY - 10, targetX - 8, targetY - 15);
  context.arc(targetX, targetY - 15, 8, Math.PI, 0);
  context.bezierCurveTo(targetX + 8, targetY - 10, targetX + 5, targetY - 6, targetX, targetY);
  context.fillStyle = '#a44919';
  context.fill();
  status.textContent = 'Frame ' + (frame + 1) + ' of ' + trace.targets.length + ' · ' + count + ' cubics';
}

function record(press) {
  const offset = [0, byId('offset').checked ? -32 : 0];
  start({offset, route: preset.route, press, mode: byId('mode').value, targets: [[0, press[0] + offset[0], press[1] + offset[1]]]});
  recordedAt = performance.now();
}

function addTarget([x, y]) {
  trace.targets.push([Math.round(performance.now() - recordedAt), x + trace.offset[0], y + trace.offset[1]]);
  show(trace.targets.length - 1);
}

function canvasPoint(event) {
  const rect = canvas.getBoundingClientRect();
  return [(event.clientX - rect.left) * canvas.width / rect.width - routeOffsetX,
    (event.clientY - rect.top) * canvas.height / rect.height - routeOffsetY];
}

function isOnRoute([x, y]) {
  const tolerance = 12 * canvas.width / canvas.clientWidth;
  return preset.route.slice(1).some(([bx, by], index) => {
    const [ax, ay] = preset.route[index];
    const dx = bx - ax;
    const dy = by - ay;
    const squared = dx * dx + dy * dy;
    const t = squared === 0 ? 0 : Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / squared));
    return Math.hypot(x - ax - t * dx, y - ay - t * dy) <= tolerance;
  });
}

canvas.addEventListener('pointerdown', (event) => {
  if (pointer !== undefined || !preset) return;
  const press = canvasPoint(event);
  if (!isOnRoute(press)) return;
  sliderTrace = undefined;
  record(press);
  show(0);
  pointer = event.pointerId;
  canvas.setPointerCapture(pointer);
});
canvas.addEventListener('pointermove', (event) => {
  if (event.pointerId === pointer) addTarget(canvasPoint(event));
});
canvas.addEventListener('pointerup', (event) => {
  if (event.pointerId === pointer) addTarget(canvasPoint(event));
});
canvas.addEventListener('lostpointercapture', () => {
  pointer = undefined;
  pause();
  previewing = false;
  draw();
});

byId('pull').addEventListener('input', (event) => {
  if (!preset) return;
  if (sliderTrace !== trace) {
    record(preset.press);
    sliderTrace = trace;
  }
  pause();
  addTarget([preset.press[0], preset.press[1] + Number(event.target.value)]);
});
byId('offset').addEventListener('change', () => {
  if (!preset) return;
  byId('pull').value = 0;
  record(preset.press);
});
byId('reference').addEventListener('change', () => { if (trace) draw(); });
byId('pause').addEventListener('click', pause);
byId('step').addEventListener('click', () => {
  pause();
  if (!trace) return;
  if (!previewing) start(trace);
  const next = previewing ? frame + 1 : 0;
  if (next < trace.targets.length) show(next);
});
byId('replay').addEventListener('click', () => {
  if (!trace) return;
  start(trace);
  show(0);
  function advance() {
    if (frame + 1 === trace.targets.length) return;
    timer = setTimeout(() => { show(frame + 1); advance(); },
      trace.targets[frame + 1][0] - trace.targets[frame][0]);
  }
  advance();
});
byId('export').addEventListener('click', () => {
  if (!trace) return;
  const url = URL.createObjectURL(new Blob([serialize(trace)], {type: 'text/plain'}));
  const link = document.createElement('a');
  link.href = url;
  link.download = 'pull.peel';
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
});
byId('import').addEventListener('change', async (event) => {
  const ticket = ++selection;
  try {
    const file = event.target.files[0];
    if (file) {
      const replay = parse(await file.text());
      if (ticket !== selection) return;
      start(replay);
      byId('mode').value = replay.mode;
      preset = replay;
      byId('offset').checked = replay.offset[0] === 0 && replay.offset[1] === -32;
      byId('pull').value = 0;
    }
  } catch (error) {
    status.textContent = error.message;
  }
  event.target.value = '';
});

async function loadPreset() {
  const ticket = ++selection;
  try {
    const bend = byId('bend').value;
    const fixture = bend === 's-default' && byId('mode').value === 'release' ? 's-release' : bend;
    const response = await fetch('fixtures/' + fixture + '.peel');
    if (!response.ok) throw new Error('Could not load the replay fixture');
    const replay = parse(await response.text());
    if (ticket !== selection) return;
    replay.mode = byId('mode').value;
    start(replay);
    preset = replay;
    byId('offset').checked = replay.offset[1] === -32;
    byId('pull').value = 0;
  } catch (error) {
    status.textContent = error.message;
  }
}
byId('bend').addEventListener('change', loadPreset);
byId('mode').addEventListener('change', () => {
  if (!preset) return;
  byId('pull').value = 0;
  start({...preset, mode: byId('mode').value});
});
await loadPreset();
