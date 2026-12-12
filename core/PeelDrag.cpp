#include "PeelDrag.hpp"

#include <algorithm>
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

} // namespace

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
  bool reattach = true;
  double maxLeftU = 0;
  double maxRightU = 0;
  double maxShaping = 0;
  Point flowPos{};
  Point flowVel{};
  Point flowLag{};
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

double peelDistance(const PeelReleaseSession& session, double direction, double limit, double minU, Point target) {
  const double u0 = std::min(limit, std::max(minU, initialPeelSpan));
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
  double shrinkEase;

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
  if (chordLen < 1e-6) return {seam, span, anchor, anchor, anchor, target, {}, 1.0, 0.0, 1.0, 0.0};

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
  const double outwardGate = smoothstep((alignment + 0.1) / 0.3) *
                             smoothstep(std::abs(bulgeSide) / 0.05);
  double outward = 0;
  if (outwardGate > 0) {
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
    outward = smoothstep((-minSegSide) / 0.12) * outwardGate;
  }
  // In monotonic peel, ease a shrinking/short leg smoothly toward a straight line so
  // the short side never holds a forced hook or flips sharply across the inflection line.
  const double shrinkEase = session.reattach
      ? 1.0
      : smoothstep((chordLen / std::max(peeledU, 1.0) - 0.15) / 0.85) * smoothstep(chordLen / 36.0);
  const double curveWeight = (1.0 - outward) * shrinkEase;
  Point flowOffset{};
  if (!session.reattach) {
    const Point perpLag = session.flowLag - cHat * dot(session.flowLag, cHat);
    const double lagLen = length(perpLag);
    const double maxDeflect = std::min(chordLen * 0.30, 42.0);
    if (lagLen > 1e-6 && maxDeflect > 0) {
      const double amount = maxDeflect * (lagLen / (lagLen + 26.0));
      flowOffset = perpLag * (amount / lagLen);
    }
  }
  const Point p1Straight = anchor + chord * (1.0 / 3.0) + flowOffset * 0.75;
  const Point p2Straight = target - chord * (1.0 / 3.0) + flowOffset * 1.15;
  const Point p1Shaped = p1Straight + (p1Curve - p1Straight) * curveWeight;
  const Point p2Shaped = p2Straight + (p2Curve - p2Straight) * curveWeight;

  const Point bow = (session.reattach && boundaryEase < 1) ? slackBow(session, anchor, target, seam) : Point{};
  const Point p1Boundary = p1Straight + bow * (2.0 / 3.0);
  const Point p2Boundary = p2Straight + bow * (2.0 / 3.0);
  const double freeTangent = 1.0 - boundaryEase * curveWeight;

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
    freeTangent,
    shrinkEase
  };
}

// When the opposite leg loops back in a U-turn and intrudes across this leg, bow
// smoothly around the outside of that loop instead of cutting through it.
LegCubic avoidOtherLeg(const LegCubic& leg, const LegCubic& other) {
  const Point chord = leg.p3 - leg.p0;
  const double chordLen = length(chord);
  if (chordLen < 1e-6) return leg;

  const double otherUturn = smoothstep((0.15 - other.alignment) / 0.45);
  const double otherLoopEase = smoothstep(other.perpLen / 12.0) * other.shrinkEase;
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

double projectDistance(const std::vector<PeelReleaseSession::Vertex>& route, Point point) {
  double nearest = std::numeric_limits<double>::infinity();
  double distance = 0;
  for (size_t i = 1; i < route.size(); ++i) {
    const auto& a = route[i - 1];
    const auto& b = route[i];
    const double t = projection(point, a.point, b.point);
    const double d = length(point - (a.point + (b.point - a.point) * t));
    if (d < nearest) {
      nearest = d;
      distance = a.distance + t * (b.distance - a.distance);
    }
  }
  return distance;
}

void writeReleaseFrame(PeelReleaseSession& session, Point target, void* output) {
  const Point displacement = target - session.grab;
  const double minLeftU = session.reattach ? 0.0 : session.maxLeftU;
  const double minRightU = session.reattach ? 0.0 : session.maxRightU;
  const double leftU = peelDistance(session, -1, session.leftLimit, minLeftU, target);
  const double rightU = peelDistance(session, 1, session.rightLimit, minRightU, target);
  double shaping = smoothstep(length(target - session.grab) / releaseRampDistance);
  if (!session.reattach) {
    // Lightly underdamped spring (zeta ~ 0.60 at 60 Hz): visible elastic follow + crisp settle.
    constexpr double dt = 1.0 / 60.0;
    constexpr double stiffness = 280.0;
    constexpr double damping = 20.0;
    Point lag = session.flowPos - target;
    const double lagDist = length(lag);
    if (lagDist > 200.0) {
      session.flowPos = target + lag * (200.0 / lagDist);
    }
    const Point accel = (target - session.flowPos) * stiffness - session.flowVel * damping;
    session.flowVel = session.flowVel + accel * dt;
    session.flowPos = session.flowPos + session.flowVel * dt;
    session.flowLag = session.flowPos - target;
    session.maxLeftU = leftU;
    session.maxRightU = rightU;
    session.maxShaping = std::max(session.maxShaping, shaping);
    shaping = session.maxShaping;
  }
  const double leftEnd = session.grabDistance - leftU;
  const double rightEnd = session.grabDistance + rightU;

  const Point leftAnchor = session.pointAt(leftEnd);
  const Point rightAnchor = session.pointAt(rightEnd);
  const double anchorGap = length(rightAnchor - leftAnchor);

  const LegCubic baseLeft = makeLegCubic(session, leftEnd, leftU, session.leftLimit, anchorGap, leftAnchor, target);
  const LegCubic baseRight = makeLegCubic(session, rightEnd, rightU, session.rightLimit, anchorGap, rightAnchor, target);
  const LegCubic leftLeg = avoidOtherLeg(baseLeft, baseRight);
  const LegCubic rightLeg = avoidOtherLeg(baseRight, baseLeft);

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

  if (shaping >= 1.0 || leftEnd >= rightEnd) {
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
                                     const float* stopXY, size_t stopCount,
                                     bool reattach,
                                     float pressX, float pressY, float targetX, float targetY) noexcept {
  const Point press{pressX, pressY}, target{targetX, targetY};
  if (!routeXY || (stopCount > 0 && !stopXY) || !peelReleaseOutputBytes(pointCount) ||
      !valid(press) || !valid(target)) {
    return nullptr;
  }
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
    const double total = session->route.back().distance;
    const double inset = std::min(0.01, total / 4);
    session->grabDistance = std::clamp(projectDistance(session->route, press), inset, total - inset);
    session->grab = session->pointAt(session->grabDistance);
    session->r0 = length(target - session->grab);
    double leftStop = 0;
    double rightStop = total;
    for (size_t i = 0; i < stopCount; ++i) {
      const Point stop{stopXY[2 * i], stopXY[2 * i + 1]};
      if (!valid(stop)) return nullptr;
      const double d = projectDistance(session->route, stop);
      if (d <= session->grabDistance) leftStop = std::max(leftStop, d);
      if (d >= session->grabDistance) rightStop = std::min(rightStop, d);
    }
    session->leftLimit = session->grabDistance - leftStop;
    session->rightLimit = rightStop - session->grabDistance;
    session->reattach = reattach;
    session->flowPos = target;
    session->pointCount = pointCount;
    session->outputBytes = peelReleaseOutputBytes(pointCount);
    return session.release();
  } catch (...) {
    return nullptr;
  }
}

bool peelReleaseStep(PeelReleaseSession* session, float targetX, float targetY,
                     void* output, size_t outputBytes) noexcept {
  const Point target{targetX, targetY};
  if (!session || !output || outputBytes < session->outputBytes || !valid(target)) return false;
  writeReleaseFrame(*session, target, output);
  return true;
}

void peelReleaseDestroy(PeelReleaseSession* session) noexcept { delete session; }
