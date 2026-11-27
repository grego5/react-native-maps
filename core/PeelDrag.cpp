#include "PeelDrag.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <vector>

namespace {

struct Point {
  double x;
  double y;

  Point operator+(Point other) const { return {x + other.x, y + other.y}; }
  Point operator-(Point other) const { return {x - other.x, y - other.y}; }
  Point operator*(double scale) const { return {x * scale, y * scale}; }
};

double dot(Point a, Point b) { return a.x * b.x + a.y * b.y; }
double length(Point p) { return std::hypot(p.x, p.y); }

Point unit(Point p) {
  const double size = length(p);
  return size > 0 ? p * (1 / size) : Point{};
}

bool valid(Point p) {
  // Leave room for displacement and control points in the float32 output.
  return std::abs(p.x) <= 1e30 && std::abs(p.y) <= 1e30;
}

double projection(Point point, Point a, Point b) {
  const Point span = b - a;
  const double squared = dot(span, span);
  return squared > 0 ? std::clamp(dot(point - a, span) / squared, 0.0, 1.0) : 0;
}

struct CurveOutput {
  uint32_t count;
  float xy[4 + 6 * peelDragMaxCurves];
};

static_assert(sizeof(CurveOutput) == peelDragOutputBytes);

} // namespace

struct PeelDragSession {
  struct Knot {
    Point point;
    double fraction;
    Point handle;
  };
  std::array<Knot, peelDragMaxCurves + 1> knots{};
  size_t count = 0;
  size_t grab = 0;
  // The first target. Later targets move the grab by their displacement from it.
  Point origin;
  double leftRestLength = 0;
  double rightRestLength = 0;
};

namespace {

void writeFrame(const PeelDragSession& session, Point target, void* output);

void fit(PeelDragSession& session, const std::vector<Point>& route, size_t grab) {
  struct SpanError {
    double error;
    size_t split;
  };
  const auto measureSpan = [&](size_t startIdx, size_t endIdx) -> SpanError {
    SpanError best{1.5, 0};
    const Point a = route[startIdx];
    const Point b = route[endIdx];
    for (size_t i = startIdx + 1; i < endIdx; ++i) {
      const double error = length(route[i] - (a + (b - a) * projection(route[i], a, b)));
      if (error > best.error) {
        best.error = error;
        best.split = i;
      }
    }
    return best;
  };

  std::array<size_t, peelDragMaxCurves + 1> indices{0, grab, route.size() - 1};
  std::array<SpanError, peelDragMaxCurves> spans{};
  session.count = 3;
  spans[0] = measureSpan(indices[0], indices[1]);
  spans[1] = measureSpan(indices[1], indices[2]);
  // Split the worst span first. Reserve half a point of the 2-point tolerance
  // for the cubic controls. At capacity retain the most significant bends.
  while (session.count < indices.size()) {
    double worst = 1.5;
    size_t split = 0;
    size_t span = 0;
    for (size_t k = 0; k + 1 < session.count; ++k) {
      if (spans[k].split != 0 && spans[k].error > worst) {
        worst = spans[k].error;
        split = spans[k].split;
        span = k + 1;
      }
    }
    if (split == 0) break;
    std::move_backward(indices.begin() + span, indices.begin() + session.count,
                       indices.begin() + session.count + 1);
    indices[span] = split;
    std::move_backward(spans.begin() + span, spans.begin() + (session.count - 1),
                       spans.begin() + session.count);
    spans[span - 1] = measureSpan(indices[span - 1], indices[span]);
    spans[span] = measureSpan(indices[span], indices[span + 1]);
    ++session.count;
  }

  std::vector<double> distance(route.size());
  for (size_t i = 1; i < route.size(); ++i) {
    distance[i] = distance[i - 1] + length(route[i] - route[i - 1]);
  }
  const double grabDistance = distance[grab];
  for (size_t i = 0; i < session.count; ++i) {
    const size_t source = indices[i];
    double weight = 1;
    if (i == 0 || i + 1 == session.count) {
      weight = 0;
    } else if (source < grab) {
      weight = distance[source] / grabDistance;
    } else if (source > grab) {
      weight = (distance.back() - distance[source]) / (distance.back() - grabDistance);
    } else {
      session.grab = i;
    }
    session.knots[i] = {route[source], weight, {}};
  }
  const Point restGrab = session.knots[session.grab].point;
  session.leftRestLength = length(restGrab - session.knots.front().point);
  session.rightRestLength = length(restGrab - session.knots[session.count - 1].point);

  for (size_t i = 0; i < session.count; ++i) {
    const Point point = session.knots[i].point;
    const Point before = i > 0 ? point - session.knots[i - 1].point : Point{};
    const Point after = i + 1 < session.count ? session.knots[i + 1].point - point : Point{};
    const Point in = unit(before);
    const Point out = unit(after);
    const Point tangent = unit(in + out);
    double size = std::numeric_limits<double>::infinity();
    for (const Point span : {before, after}) {
      const double spanLength = length(span);
      if (spanLength == 0) continue;
      const Point direction = span * (1 / spanLength);
      const double along = dot(tangent, direction);
      const double across = length(tangent - direction * along);
      size = std::min(size, spanLength * std::max(0.0, along) / 3);
      if (across > 0) size = std::min(size, 0.5 / across);
    }
    if (std::isfinite(size)) session.knots[i].handle = tangent * size;
  }
}

} // namespace

PeelDragSession* peelDragStart(const float* routeXY, size_t pointCount,
                              float pressX, float pressY, float targetX, float targetY,
                              void* output, size_t outputBytes) noexcept {
  const Point press{pressX, pressY};
  if (!routeXY || pointCount < 2 || pointCount > SIZE_MAX / 2 || !valid(press) ||
      !valid({targetX, targetY}) || !output || outputBytes < peelDragOutputBytes) return nullptr;
  try {
    std::vector<Point> route;
    route.reserve(pointCount + 1);
    for (size_t i = 0; i < pointCount; ++i) {
      const Point point{routeXY[2 * i], routeXY[2 * i + 1]};
      if (!valid(point)) return nullptr;
      if (route.empty() || length(point - route.back()) > 0) route.push_back(point);
    }
    if (route.size() < 2) return nullptr;

    double nearest = std::numeric_limits<double>::infinity();
    size_t segment = 0;
    double fraction = 0;
    for (size_t i = 1; i < route.size(); ++i) {
      const double t = projection(press, route[i - 1], route[i]);
      const Point point = route[i - 1] + (route[i] - route[i - 1]) * t;
      const double distance = length(point - press);
      if (distance < nearest) {
        nearest = distance;
        segment = i;
        fraction = t;
      }
    }
    size_t grab = segment;
    if (fraction == 0 && segment > 1) {
      grab = segment - 1;
    } else if (fraction != 1 || segment + 1 == route.size()) {
      // At an endpoint the grab starts coincident with its fixed anchor.
      const Point point = route[segment - 1] + (route[segment] - route[segment - 1]) * fraction;
      route.insert(route.begin() + segment, point);
    }

    auto session = std::make_unique<PeelDragSession>();
    fit(*session, route, grab);
    session->origin = {targetX, targetY};
    writeFrame(*session, session->origin, output);
    return session.release();
  } catch (...) {
    return nullptr;
  }
}

bool peelDragStep(const PeelDragSession* session, float targetX, float targetY,
                  void* output, size_t outputBytes) noexcept {
  const Point target{targetX, targetY};
  if (!session || !output || outputBytes < peelDragOutputBytes || !valid(target)) return false;
  writeFrame(*session, target, output);
  return true;
}

namespace {

void writeFrame(const PeelDragSession& session, Point target, void* output) {
  const size_t count = session.count;
  const Point displacement = target - session.origin;
  const Point restGrab = session.knots[session.grab].point;
  const Point movedGrab = restGrab + displacement;
  const Point leftAnchor = session.knots.front().point;
  const Point rightAnchor = session.knots[count - 1].point;
  const auto straighteningFor = [&](Point anchor, double restLength) {
    const double chordLength = length(movedGrab - anchor);
    const double stretch = std::max(0.0, chordLength - restLength);
    const double easingDistance = std::max(24.0, restLength / 5);
    const double extension = std::min(1.0, stretch / (4 * easingDistance));
    // Keep ordinary slack. As the chord gets very short, remove the fold.
    const double compression = restLength > 0
        ? std::clamp((0.65 - chordLength / restLength) / 0.25, 0.0, 1.0)
        : 0;
    const double progress = std::max(extension, compression);
    return progress * progress * (3 - 2 * progress);
  };
  const double leftStraightening = straighteningFor(leftAnchor, session.leftRestLength);
  const double rightStraightening = straighteningFor(rightAnchor, session.rightRestLength);
  std::array<Point, peelDragMaxCurves + 1> points;
  std::array<Point, peelDragMaxCurves + 1> handles;
  for (size_t i = 0; i < count; ++i) {
    const auto& knot = session.knots[i];
    const bool left = i < session.grab;
    const Point anchor = left ? leftAnchor : rightAnchor;
    const double straightening = left ? leftStraightening : rightStraightening;
    const double t = knot.fraction;
    const Point straight = anchor + (movedGrab - anchor) * t;
    const Point relaxed = knot.point + displacement * (t * t * (3 - 2 * t));
    points[i] = relaxed + (straight - relaxed) * straightening;
  }
  points[session.grab] = movedGrab;
  struct MovingSpan {
    Point delta;
    Point dir;
    double size;
  };
  std::array<MovingSpan, peelDragMaxCurves> spans;
  for (size_t i = 0; i + 1 < count; ++i) {
    const Point delta = points[i + 1] - points[i];
    const double size = length(delta);
    spans[i] = {delta, size > 0 ? delta * (1 / size) : Point{}, size};
  }
  const double motion = length(displacement);
  const double smoothing = motion / (motion + 24);
  for (size_t i = 0; i < count; ++i) {
    const MovingSpan& before = i > 0 ? spans[i - 1] : spans[0];
    const MovingSpan& after = i + 1 < count ? spans[i] : before;
    const Point movingHandle = unit(before.dir + after.dir) *
        (std::min(before.size, after.size) / 3);
    const Point restingHandle = session.knots[i].handle;
    // Follow the moving spans so the old bend direction cannot create a wiggle.
    const Point handle = restingHandle + (movingHandle - restingHandle) * smoothing;
    double straightening = i < session.grab ? leftStraightening : rightStraightening;
    if (i == session.grab) straightening = std::max(leftStraightening, rightStraightening);
    handles[i] = handle * (1 - straightening);
    // Clamp both sides of each tangent together. Controls stay ordered along
    // their chord even when a span reverses or collapses under the pull.
    const double size = length(handles[i]);
    if (size == 0) continue;
    double scale = 1;
    const double denom = 3 * size * size;
    if (i > 0) scale = std::min(scale, dot(handles[i], spans[i - 1].delta) / denom);
    if (i + 1 < count) scale = std::min(scale, dot(handles[i], spans[i].delta) / denom);
    handles[i] = handles[i] * std::max(0.0, scale);
  }

  CurveOutput frame{};
  frame.count = static_cast<uint32_t>(count - 1);
  size_t cursor = 0;
  const auto append = [&](Point point) {
    frame.xy[cursor++] = static_cast<float>(point.x);
    frame.xy[cursor++] = static_cast<float>(point.y);
  };
  append(points[session.grab]);
  append(target);
  for (size_t i = 1; i < count; ++i) {
    append(points[i - 1] + handles[i - 1]);
    append(points[i] - handles[i]);
    append(points[i]);
  }
  std::memcpy(output, &frame, sizeof(frame));
}

} // namespace

void peelDragDestroy(PeelDragSession* session) noexcept { delete session; }

struct PeelReleaseSession {
  struct Vertex {
    Point point;
    double distance;
    size_t sourceIndex;
  };

  std::vector<Vertex> route;
  Point grab;
  double grabDistance;
  double r0;
  double leftLimit;
  double rightLimit;
  size_t pointCount;
  size_t outputBytes;

  Point pointAt(double distance) const {
    const auto next = std::upper_bound(route.begin(), route.end(), distance,
      [](double value, const Vertex& vertex) { return value < vertex.distance; });
    if (next == route.begin()) return route.front().point;
    if (next == route.end()) return route.back().point;
    const Vertex& before = *(next - 1);
    return before.point + (next->point - before.point) *
        ((distance - before.distance) / (next->distance - before.distance));
  }
};

namespace {

constexpr double initialPeelSpan = 24;
constexpr double peelStretchRatio = 0.25;
constexpr double seamTangentWindow = 48;
constexpr double maxTurnHandle = 56;
constexpr double inwardGapRatio = 0.32;
constexpr double boundaryStraightenSpan = 24;
constexpr double releaseRampDistance = 24;
constexpr size_t releaseHeaderBytes = 28;
constexpr size_t releaseCurveBytes = 6 * sizeof(float);

double smoothstep(double t) {
  t = std::clamp(t, 0.0, 1.0);
  return t * t * (3 - 2 * t);
}

double peelDistance(const PeelReleaseSession& session, double direction, double limit, Point target) {
  const double u0 = std::min(limit, initialPeelSpan);
  if (u0 >= limit) return limit;

  // Triangle inequality keeps |d/du ||target - P(u)|| | <= 1 everywhere, so
  // excess(u) is strictly decreasing across any corner or bend and Lipschitz
  // continuous in target.
  const auto excess = [&](double u) {
    const Point point = session.pointAt(session.grabDistance + direction * u);
    return length(target - point) - (session.r0 + (1 + peelStretchRatio) * u);
  };

  if (excess(u0) <= 0) return u0;
  if (excess(limit) >= 0) return limit;
  double lo = u0;
  double hi = limit;
  for (int iter = 0; iter < 32; ++iter) {
    const double mid = 0.5 * (lo + hi);
    if (excess(mid) > 0) lo = mid;
    else hi = mid;
  }
  return 0.5 * (lo + hi);
}

Point slackBow(const PeelReleaseSession& session, Point anchor, Point target, double seam) {
  const Point chord = target - anchor;
  const double chordLength = length(chord);
  const double available = std::abs(session.grabDistance - seam);
  if (chordLength == 0 || available <= chordLength) return {};

  // Match a single parabolic bow to the available cord length, within a
  // shallow enough profile that a nearly collapsed leg cannot form a loop.
  double low = 0;
  double high = chordLength * 0.55;
  for (int iteration = 0; iteration < 14; ++iteration) {
    const double middle = (low + high) / 2;
    const double slope = 4 * middle / chordLength;
    const double arc = chordLength * (std::hypot(1.0, slope) + std::asinh(slope) / slope) / 2;
    if (arc < available) low = middle;
    else high = middle;
  }

  const Point normal{-chord.y / chordLength, chord.x / chordLength};
  const Point originalMiddle = session.pointAt((seam + session.grabDistance) / 2);
  const double side = dot(originalMiddle - (anchor + chord * 0.5), normal);
  const double direction = std::clamp(side / std::max(1.0, available * 0.08), -1.0, 1.0);
  const double extra = available - chordLength;
  const double onset = smoothstep(extra / 6);
  return normal * ((low + high) * 0.5 * direction * onset);
}

struct LegCubic {
  double seam;
  double span;
  Point p0;
  Point p1;
  Point p2;
  Point p3;
  Point intoLift;
  double alignment;
  double perpLen;
  double freeTangent;

  Point point(double u) const {
    const double v = 1 - u;
    return p0 * (v * v * v) + p1 * (3 * v * v * u) + p2 * (3 * v * u * u) + p3 * (u * u * u);
  }

  Point deriv(double u) const {
    const double v = 1 - u;
    return (p1 - p0) * (3 * v * v) + (p2 - p1) * (6 * v * u) + (p3 - p2) * (3 * u * u);
  }
};

LegCubic makeLegCubic(const PeelReleaseSession& session, double seam, double peeledU,
                      double limit, double anchorGap, Point anchor, Point target) {
  const double span = session.grabDistance - seam;
  const Point chord = target - anchor;
  const double chordLen = length(chord);
  if (chordLen < 1e-6) return {seam, span, anchor, anchor, anchor, target, {}, 1.0, 0.0, 1.0};

  const Point cHat = chord * (1.0 / chordLen);
  const double intoSign = std::copysign(1.0, span);
  // Hold the pre-corner curve direction along the lifted route when it turns
  // toward the target (avoiding a bulge past a concave corner), but keep the
  // held segment's tangent when the lifted route turns away from the target.
  const Point heldVec = session.pointAt(seam + 6) - session.pointAt(seam - 6);
  const Point heldDir = length(heldVec) > 1e-6 ? unit(heldVec) * intoSign : cHat;
  const double tangentSpan = std::min(peeledU, seamTangentWindow);
  const Point liftedVec = session.pointAt(seam + intoSign * tangentSpan) - anchor;
  const Point liftedDir = length(liftedVec) > 1e-6 ? unit(liftedVec) : heldDir;
  const double holdCorner = smoothstep((dot(liftedDir, cHat) - dot(heldDir, cHat)) / 0.15);
  const Point intoRaw = heldDir + (liftedDir - heldDir) * holdCorner;
  const Point intoLift = length(intoRaw) > 1e-6 ? unit(intoRaw) : heldDir;

  const double alignment = std::clamp(dot(intoLift, cHat), -1.0, 1.0);
  const double turn = 0.5 * (1.0 - alignment);
  const double turnSmooth = smoothstep(turn);
  const double uturnSmooth = smoothstep(-alignment);
  const double boundaryEase = smoothstep((limit - peeledU) / boundaryStraightenSpan);

  const double straightHandle = chordLen / 3.0;
  const double perpLen = length(chord - intoLift * dot(chord, intoLift));
  const double hairpinLimit = alignment < 0 ? std::max(12.0, perpLen * 1.35) : chordLen;
  const double turnHandle = std::min({maxTurnHandle, chordLen * 0.75, hairpinLimit});
  const double inwardLimit = std::min(maxTurnHandle, anchorGap * inwardGapRatio);
  const double h0 = std::min(
      straightHandle + (turnHandle - straightHandle) * turnSmooth * boundaryEase,
      inwardLimit);

  const Point p1Curve = anchor + intoLift * h0;
  const Point v = target - p1Curve;
  const double vLen = length(v);
  const Point vHat = vLen > 1e-6 ? v * (1.0 / vLen) : cHat;
  const Point arriveRaw = vHat + (intoLift * -1.0 - vHat) * (0.35 * uturnSmooth);
  const Point arriveDir = length(arriveRaw) > 1e-6 ? unit(arriveRaw) : vHat;
  const double h1 = vLen * (0.5 - 0.08 * uturnSmooth);
  const Point p2Curve = target - arriveDir * h1;

  // If any lifted polyline segment between seam and grab has already turned across
  // the chord to the opposite side from intoLift (wrapping over a convex peak),
  // straighten the base leg so it never domes outward or jumps when grab crosses the chord.
  const double bulgeSide = cHat.x * intoLift.y - cHat.y * intoLift.x;
  const double bulgeSign = bulgeSide >= 0 ? 1.0 : -1.0;
  const double segStart = std::min(seam, session.grabDistance);
  const double segEnd = std::max(seam, session.grabDistance);
  const double baseSide = std::abs(bulgeSide);
  double minSegSide = baseSide;
  auto segIt = std::upper_bound(session.route.begin(), session.route.end(), segStart,
      [](double value, const PeelReleaseSession::Vertex& vertex) { return value < vertex.distance; });
  if (segIt == session.route.begin()) ++segIt;
  for (; segIt != session.route.end(); ++segIt) {
    const auto& a = *(segIt - 1);
    const auto& b = *segIt;
    if (a.distance >= segEnd) break;
    const Point seg = (b.point - a.point) * intoSign;
    const double segLen = length(seg);
    if (segLen < 1e-6) continue;
    const double segSide = ((cHat.x * seg.y - cHat.y * seg.x) / segLen) * bulgeSign;
    const double overlap = std::min(b.distance, segEnd) - std::max(a.distance, segStart);
    const double segWeight = smoothstep(overlap / 12.0);
    minSegSide = std::min(minSegSide, baseSide + (segSide - baseSide) * segWeight);
  }
  const double outward = smoothstep((-minSegSide) / 0.12) *
                         smoothstep((alignment + 0.1) / 0.3) *
                         smoothstep(std::abs(bulgeSide) / 0.05);
  const Point p1Straight = anchor + chord * (1.0 / 3.0);
  const Point p2Straight = target - chord * (1.0 / 3.0);
  const Point p1Shaped = p1Curve + (p1Straight - p1Curve) * outward;
  const Point p2Shaped = p2Curve + (p2Straight - p2Curve) * outward;

  const Point bow = boundaryEase < 1 ? slackBow(session, anchor, target, seam) : Point{};
  const Point p1Boundary = anchor + chord * (1.0 / 3.0) + bow * (2.0 / 3.0);
  const Point p2Boundary = target - chord * (1.0 / 3.0) + bow * (2.0 / 3.0);
  const double freeTangent = 1.0 - boundaryEase * (1.0 - outward);

  return {
    seam,
    span,
    anchor,
    p1Boundary + (p1Shaped - p1Boundary) * boundaryEase,
    p2Boundary + (p2Shaped - p2Boundary) * boundaryEase,
    target,
    intoLift,
    alignment,
    perpLen,
    freeTangent
  };
}

// When the opposite leg loops back in a U-turn and intrudes across this leg, bow
// smoothly around the outside of that loop instead of cutting through it.
LegCubic avoidOtherLeg(const LegCubic& leg, const LegCubic& other) {
  const Point chord = leg.p3 - leg.p0;
  const double chordLen = length(chord);
  if (chordLen < 1e-6) return leg;

  const double otherUturn = smoothstep((0.15 - other.alignment) / 0.45);
  const double otherLoopEase = smoothstep(other.perpLen / 12.0);
  if (otherUturn <= 0 || otherLoopEase <= 0) return leg;

  const Point otherChord = other.p3 - other.p0;
  const double otherChordLen = length(otherChord);
  if (otherChordLen < 1e-6) return leg;
  const Point otherCHat = otherChord * (1.0 / otherChordLen);
  const Point otherLoopVec = other.intoLift - otherCHat * dot(other.intoLift, otherCHat);
  const double otherLoopLen = length(otherLoopVec);
  if (otherLoopLen < 1e-6) return leg;
  const Point otherLoopDir = otherLoopVec * (1.0 / otherLoopLen);

  const Point cHat = chord * (1.0 / chordLen);
  const Point n{-cHat.y, cHat.x};
  const double sideDot = dot(otherLoopDir, n);
  const double sideEase = smoothstep(std::abs(sideDot) / 0.05);
  if (sideEase <= 0) return leg;

  const Point nAvoid = sideDot >= 0 ? n : n * -1.0;
  const double anchorH = dot(other.p0 - leg.p0, nAvoid);
  const double anchorFade = smoothstep((60.0 - anchorH) / 42.0);
  const double weight = otherUturn * otherLoopEase * sideEase * anchorFade;
  if (weight <= 0) return leg;

  const double k1 = 0.4 * leg.freeTangent;
  constexpr double clearanceMargin = 14.0;
  double needed = 0;
  for (int i = 0; i <= 11; ++i) {
    const double u = i / 12.0;
    const Point pt = other.point(u);
    const double s = dot(pt - leg.p0, cHat);
    const double tChord = s / chordLen;
    if (tChord <= 0.04 || tChord >= 0.96) continue;
    double lo = 0.0, hi = 1.0;
    for (int iter = 0; iter < 6; ++iter) {
      const double mid = 0.5 * (lo + hi);
      if (dot(leg.point(mid) - leg.p0, cHat) < s) lo = mid;
      else hi = mid;
    }
    const double t = 0.5 * (lo + hi);
    if (t <= 0.04 || t >= 0.96) continue;
    const double v = 1.0 - t;
    const double basis = k1 * (3.0 * v * v * t) + 3.0 * v * t * t;
    if (basis < 1e-4) continue;
    const double intrusion = dot(pt - leg.point(t), nAvoid);
    const double required = intrusion + clearanceMargin * v;
    if (required > 0) needed = std::max(needed, required / basis);
  }
  const double push = std::min(needed, chordLen * 0.6) * weight;
  if (push <= 0) return leg;

  LegCubic shifted = leg;
  shifted.p1 = shifted.p1 + nAvoid * (k1 * push);
  shifted.p2 = shifted.p2 + nAvoid * push;
  return shifted;
}

void writeReleaseFrame(const PeelReleaseSession& session, Point target, void* output) {
  const Point displacement = target - session.grab;
  const double leftU = peelDistance(session, -1, session.leftLimit, target);
  const double rightU = peelDistance(session, 1, session.rightLimit, target);
  const double leftEnd = session.grabDistance - leftU;
  const double rightEnd = session.grabDistance + rightU;

  const Point leftAnchor = session.pointAt(leftEnd);
  const Point rightAnchor = session.pointAt(rightEnd);
  const double anchorGap = length(rightAnchor - leftAnchor);

  const LegCubic baseLeft = makeLegCubic(session, leftEnd, leftU, session.leftLimit, anchorGap, leftAnchor, target);
  const LegCubic baseRight = makeLegCubic(session, rightEnd, rightU, session.rightLimit, anchorGap, rightAnchor, target);
  const LegCubic leftLeg = avoidOtherLeg(baseLeft, baseRight);
  const LegCubic rightLeg = avoidOtherLeg(baseRight, baseLeft);
  const double shaping = smoothstep(length(target - session.grab) / releaseRampDistance);

  uint32_t leftHeldCount = 0;
  if (leftEnd > 0) {
    const auto it = std::lower_bound(session.route.begin(), session.route.end(), leftEnd,
        [](const PeelReleaseSession::Vertex& vertex, double value) { return vertex.distance < value; });
    if (it != session.route.begin()) {
      leftHeldCount = static_cast<uint32_t>((it - 1)->sourceIndex + 1);
    }
  }
  uint32_t rightHeldStart = static_cast<uint32_t>(session.pointCount);
  if (rightEnd < session.route.back().distance) {
    const auto it = std::upper_bound(session.route.begin(), session.route.end(), rightEnd,
        [](double value, const PeelReleaseSession::Vertex& vertex) { return value < vertex.distance; });
    if (it != session.route.end()) {
      rightHeldStart = static_cast<uint32_t>(it->sourceIndex);
    }
  }

  auto* bytes = static_cast<unsigned char*>(output);
  const float anchors[]{static_cast<float>(target.x), static_cast<float>(target.y),
                        static_cast<float>(leftAnchor.x), static_cast<float>(leftAnchor.y)};
  std::memcpy(bytes + 3 * sizeof(uint32_t), anchors, sizeof(anchors));
  uint32_t count = 0;
  const auto appendCurve = [&](Point first, Point second, Point end) {
    const float curve[]{static_cast<float>(first.x), static_cast<float>(first.y),
                        static_cast<float>(second.x), static_cast<float>(second.y),
                        static_cast<float>(end.x), static_cast<float>(end.y)};
    std::memcpy(bytes + releaseHeaderBytes + count * releaseCurveBytes, curve, sizeof(curve));
    ++count;
  };

  if (shaping >= 1.0) {
    appendCurve(leftLeg.p1, leftLeg.p2, target);
    appendCurve(rightLeg.p2, rightLeg.p1, rightAnchor);
  } else {
    auto segIt = std::upper_bound(session.route.begin(), session.route.end(), leftEnd,
        [](double value, const PeelReleaseSession::Vertex& vertex) { return value < vertex.distance; });
    if (segIt == session.route.begin()) ++segIt;
    for (; segIt != session.route.end(); ++segIt) {
      const auto& a = *(segIt - 1);
      const auto& b = *segIt;
      if (a.distance >= rightEnd) break;
      double from = std::max(a.distance, leftEnd);
      const double segEnd = std::min(b.distance, rightEnd);
      const Point tangent = (b.point - a.point) * (1 / (b.distance - a.distance));
      while (from < segEnd) {
        const double to = (from < session.grabDistance && session.grabDistance < segEnd)
            ? session.grabDistance
            : segEnd;
        const Point sourceStart = a.point + tangent * (from - a.distance);
        const Point sourceEnd = a.point + tangent * (to - a.distance);
        const LegCubic& leg = to <= session.grabDistance ? leftLeg : rightLeg;
        const double u0 = (from - leg.seam) / leg.span;
        const double u1 = (to - leg.seam) / leg.span;
        const double du = u1 - u0;
        const Point q0 = leg.point(u0);
        const Point q1 = q0 + leg.deriv(u0) * (du / 3.0);
        const Point q3 = leg.point(u1);
        const Point q2 = q3 - leg.deriv(u1) * (du / 3.0);

        const double arcSpan = to - from;
        const double lift0 = smoothstep(u0);
        const double lift1 = smoothstep(u1);
        const Point r0 = sourceStart + displacement * lift0;
        const Point r3 = sourceEnd + displacement * lift1;
        const Point d0 = tangent + displacement * (6 * u0 * (1 - u0) / leg.span);
        const Point d1 = tangent + displacement * (6 * u1 * (1 - u1) / leg.span);
        const Point r1 = r0 + d0 * (arcSpan / 3.0);
        const Point r2 = r3 - d1 * (arcSpan / 3.0);

        appendCurve(
            r1 + (q1 - r1) * shaping,
            r2 + (q2 - r2) * shaping,
            to == session.grabDistance ? target : r3 + (q3 - r3) * shaping);
        from = to;
      }
    }
  }
  const uint32_t header[]{count, leftHeldCount, rightHeldStart};
  std::memcpy(bytes, header, sizeof(header));
}

} // namespace

size_t peelReleaseOutputBytes(size_t pointCount) noexcept {
  if (pointCount < 2 || pointCount > (UINT32_MAX - releaseHeaderBytes) / releaseCurveBytes - 2) return 0;
  return releaseHeaderBytes + (pointCount + 2) * releaseCurveBytes;
}

PeelReleaseSession* peelReleaseStart(const float* routeXY, size_t pointCount,
                                    float pressX, float pressY, float targetX, float targetY) noexcept {
  const Point press{pressX, pressY}, target{targetX, targetY};
  if (!routeXY || !peelReleaseOutputBytes(pointCount) || !valid(press) || !valid(target)) return nullptr;
  try {
    auto session = std::make_unique<PeelReleaseSession>();
    session->route.reserve(pointCount);
    for (size_t i = 0; i < pointCount; ++i) {
      const Point point{routeXY[2 * i], routeXY[2 * i + 1]};
      if (!valid(point)) return nullptr;
      if (session->route.empty()) {
        session->route.push_back({point, 0, i});
        continue;
      }
      const auto& previous = session->route.back();
      const double distance = previous.distance + length(point - previous.point);
      if (distance > previous.distance) session->route.push_back({point, distance, i});
    }
    if (session->route.size() < 2) return nullptr;
    double nearest = std::numeric_limits<double>::infinity();
    double grabDistance = 0;
    for (size_t i = 1; i < session->route.size(); ++i) {
      const auto& a = session->route[i - 1];
      const auto& b = session->route[i];
      const double t = projection(press, a.point, b.point);
      const double distance = length(press - (a.point + (b.point - a.point) * t));
      if (distance < nearest) {
        nearest = distance;
        grabDistance = a.distance + t * (b.distance - a.distance);
      }
    }
    const double total = session->route.back().distance;
    const double inset = std::min(0.01, total / 4);
    session->grabDistance = std::clamp(grabDistance, inset, total - inset);
    session->grab = session->pointAt(session->grabDistance);
    session->r0 = length(target - session->grab);
    session->leftLimit = session->grabDistance;
    session->rightLimit = total - session->grabDistance;
    session->pointCount = pointCount;
    session->outputBytes = peelReleaseOutputBytes(pointCount);
    return session.release();
  } catch (...) {
    return nullptr;
  }
}

bool peelReleaseStep(const PeelReleaseSession* session, float targetX, float targetY,
                     void* output, size_t outputBytes) noexcept {
  const Point target{targetX, targetY};
  if (!session || !output || outputBytes < session->outputBytes || !valid(target)) return false;
  writeReleaseFrame(*session, target, output);
  return true;
}

void peelReleaseDestroy(PeelReleaseSession* session) noexcept { delete session; }
