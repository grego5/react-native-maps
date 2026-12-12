#include "../../core/PeelDrag.hpp"

#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

namespace {

struct Point {
  float x;
  float y;
};

float distance(Point a, Point b) { return std::hypot(a.x - b.x, a.y - b.y); }

struct Frame {
  uint32_t count;
  std::array<Point, 2 + 3 * peelDragMaxCurves> points;
};
static_assert(sizeof(Frame) == peelDragOutputBytes);

struct Replay {
  bool release;
  Point offset;
  std::vector<float> route;
  Point press;
  std::vector<Point> targets;
};

Replay readReplay(const std::filesystem::path& path) {
  std::ifstream input(path);
  std::string label;
  size_t size;
  Replay replay{};
  input >> label >> size;
  assert(label == "peel" && size == 1);
  input >> label;
  if (label == "mode") {
    input >> label;
    assert(label == "release" || label == "flexible");
    replay.release = label == "release";
    input >> label;
  }
  input >> replay.offset.x >> replay.offset.y;
  assert(label == "offset");
  input >> label >> size;
  assert(label == "route" && size >= 2);
  replay.route.resize(size * 2);
  for (float& value : replay.route) input >> value;
  input >> label >> replay.press.x >> replay.press.y;
  assert(label == "press");
  input >> label >> size;
  assert(label == "targets" && size >= 1);
  double lastTime = 0;
  for (size_t i = 0; i < size; ++i) {
    double time;
    Point target;
    input >> time >> target.x >> target.y;
    assert(input && time >= lastTime);
    lastTime = time;
    replay.targets.push_back(target);
  }
  assert(!(input >> label));
  return replay;
}

Point cubic(Point start, Point a, Point b, Point end, float t) {
  const float u = 1 - t;
  return {u*u*u*start.x + 3*u*u*t*a.x + 3*u*t*t*b.x + t*t*t*end.x,
          u*u*u*start.y + 3*u*u*t*a.y + 3*u*t*t*b.y + t*t*t*end.y};
}

float distanceToPath(Point point, const std::vector<Point>& path) {
  float nearest = distance(point, path.front());
  for (size_t i = 1; i < path.size(); ++i) {
    const Point a = path[i - 1], b = path[i];
    const float x = b.x - a.x, y = b.y - a.y;
    const float squared = x*x + y*y;
    if (squared == 0) continue;
    const float t = std::clamp(((point.x - a.x)*x + (point.y - a.y)*y) / squared, 0.0f, 1.0f);
    nearest = std::min(nearest, distance(point, {a.x + t*x, a.y + t*y}));
  }
  return nearest;
}

void checkOrderedCurves(const Frame& frame, Point start) {
  Point from = start;
  for (size_t i = 0; i < frame.count; ++i) {
    const auto* curve = &frame.points[2 + 3 * i];
    const Point to = curve[2];
    const auto project = [&](Point p) { return (p.x - from.x)*(to.x - from.x) + (p.y - from.y)*(to.y - from.y); };
    assert(project(curve[0]) >= -0.01f && project(curve[1]) >= project(curve[0]) - 0.01f &&
           project(to) >= project(curve[1]) - 0.01f);
    if (i + 1 < frame.count) {
      assert(distance({to.x - curve[1].x, to.y - curve[1].y},
                      {curve[3].x - to.x, curve[3].y - to.y}) < 0.001);
    }
    from = to;
  }
}

void runReplay(const Replay& replay, bool dump) {
  const auto& route = replay.route;
  const Point start{route[0], route[1]}, end{route[route.size() - 2], route.back()};
  const Point first = replay.targets.front();
  assert(distance(first, {replay.press.x + replay.offset.x, replay.press.y + replay.offset.y}) < 0.001);
  Frame frame{};
  auto* session = peelDragStart(route.data(), route.size() / 2, replay.press.x, replay.press.y,
                                first.x, first.y, &frame, sizeof(frame));
  assert(session && frame.count >= 2 && frame.count <= peelDragMaxCurves);
  const Point grab = frame.points[0];
  const Frame initial = frame;
  std::vector<Point> original;
  std::vector<Point> fit{start};
  for (size_t i = 0; i < route.size(); i += 2) original.push_back({route[i], route[i + 1]});
  assert(distanceToPath(grab, original) < 0.001);
  for (size_t i = 0; i < frame.count; ++i) {
    const auto* points = &frame.points[2 + 3 * i];
    const Point from = fit.back();
    for (int j = 1; j <= 128; ++j) fit.push_back(cubic(from, points[0], points[1], points[2], j / 128.0f));
  }
  for (Point point : fit) assert(distanceToPath(point, original) <= 2.01f);
  for (size_t i = 1; i < original.size(); ++i) {
    const Point a = original[i - 1], b = original[i];
    for (int j = 0; j <= 64; ++j) {
      const float t = j / 64.0f;
      assert(distanceToPath({a.x + (b.x - a.x)*t, a.y + (b.y - a.y)*t}, fit) <= 2.01f);
    }
  }

  for (Point target : replay.targets) {
    assert(peelDragStep(session, target.x, target.y, &frame, sizeof(frame)));
    assert(frame.count == initial.count);
    // The grab follows the target's displacement from the first target.
    const Point moved{grab.x + target.x - first.x, grab.y + target.y - first.y};
    assert(distance(frame.points[1], target) == 0);
    assert(distance(frame.points[0], moved) < 0.001);
    bool reachesTip = false;
    assert(distance(frame.points[1 + 3 * frame.count], end) == 0);
    for (size_t i = 0; i + 1 < frame.count; ++i) {
      reachesTip |= distance(frame.points[4 + 3 * i], moved) < 0.001;
    }
    checkOrderedCurves(frame, start);
    assert(reachesTip);
    if (dump) {
      std::cout << frame.count;
      for (size_t i = 0; i < 2 + 3 * frame.count; ++i) {
        std::cout << ' ' << frame.points[i].x << ' ' << frame.points[i].y;
      }
      std::cout << '\n';
    }
  }
  // Returning to the first target restores the unloaded fit.
  assert(peelDragStep(session, first.x, first.y, &frame, sizeof(frame)));
  for (size_t i = 2; i < 2 + 3 * frame.count; ++i) {
    assert(distance(frame.points[i], initial.points[i]) < 0.001);
  }
  peelDragDestroy(session);
}


struct ReleasedFrame {
  uint32_t leftHeldCount;
  uint32_t rightHeldStart;
  Point pin;
  Point start;
  std::vector<std::array<Point, 3>> curves;
};

ReleasedFrame readReleaseFrame(const std::vector<uint32_t>& buffer, size_t pointCount) {
  const uint32_t count = buffer[0];
  assert(count >= 2);
  assert(buffer[1] <= pointCount && buffer[2] <= pointCount);
  assert(7 + 6 * count <= buffer.size());
  ReleasedFrame frame{buffer[1], buffer[2], {}, {}, {}};
  std::memcpy(&frame.pin, buffer.data() + 3, sizeof(Point));
  std::memcpy(&frame.start, buffer.data() + 5, sizeof(Point));
  frame.curves.resize(count);
  std::memcpy(frame.curves.data(), buffer.data() + 7, count * 6 * sizeof(float));
  return frame;
}

void runReleaseReplay(const Replay& replay, bool dump = false) {
  const auto& route = replay.route;
  const size_t count = route.size() / 2;
  const Point first = replay.targets.front();
  auto* sparse = peelReleaseStart(route.data(), count, nullptr, 0, true, replay.press.x, replay.press.y, first.x, first.y);
  auto* dense = peelReleaseStart(route.data(), count, nullptr, 0, true, replay.press.x, replay.press.y, first.x, first.y);
  assert(sparse && dense);
  const size_t bytes = peelReleaseOutputBytes(count);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));
  std::vector<uint32_t> subdivided(buffer.size());
  std::vector<Point> original;
  for (size_t i = 0; i < route.size(); i += 2) original.push_back({route[i], route[i + 1]});
  Point previous = first;
  std::vector<uint32_t> resting;
  for (Point target : replay.targets) {
    assert(peelReleaseStep(sparse, target.x, target.y, buffer.data(), bytes));
    for (int step = 1; step <= 8; ++step) {
      const float t = step / 8.0f;
      const Point point{previous.x + (target.x - previous.x) * t,
                        previous.y + (target.y - previous.y) * t};
      assert(peelReleaseStep(dense, point.x, point.y, subdivided.data(), bytes));
    }
    const auto a = readReleaseFrame(buffer, count);
    const auto end = buffer.begin() + 7 + 6 * a.curves.size();
    if (dump) {
      std::cout << buffer[0] << ' ' << buffer[1] << ' ' << buffer[2];
      for (auto it = buffer.begin() + 3; it != end; ++it) std::cout << ' ' << std::bit_cast<float>(*it);
      std::cout << '\n';
    }
    if (resting.empty()) resting.assign(buffer.begin(), end);
    if (distance(target, first) == 0) assert(std::equal(buffer.begin(), end, resting.begin(), resting.end()));
    const auto b = readReleaseFrame(subdivided, count);
    assert(a.leftHeldCount == b.leftHeldCount && a.rightHeldStart == b.rightHeldStart);
    assert(a.curves.size() == b.curves.size());
    assert(distance(a.pin, target) == 0);
    assert(distance(a.start, b.start) < 0.01);
    assert(distanceToPath(a.start, original) < 0.001);
    assert(distanceToPath(a.curves.back()[2], original) < 0.001);
    if (a.leftHeldCount == 0) assert(distance(a.start, original.front()) < 0.001);
    if (a.rightHeldStart == count) assert(distance(a.curves.back()[2], original.back()) < 0.001);
    bool meetsPin = false;
    for (size_t i = 0; i < a.curves.size(); ++i) {
      for (size_t coordinate = 0; coordinate < 3; ++coordinate) {
        assert(distance(a.curves[i][coordinate], b.curves[i][coordinate]) < 0.01);
      }
      meetsPin |= distance(a.curves[i][2], target) < 0.001;
    }
    assert(meetsPin);
    assert(peelReleaseStep(sparse, target.x, target.y, subdivided.data(), bytes));
    assert(std::equal(buffer.begin(), buffer.begin() + 7 + 6 * a.curves.size(), subdivided.begin()));
    previous = target;
  }
  peelReleaseDestroy(sparse);
  peelReleaseDestroy(dense);
}

void checkReleaseHandoff() {
  const float route[]{0, 0, 240, 0};
  const size_t bytes = peelReleaseOutputBytes(2);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));
  auto* session = peelReleaseStart(route, 2, nullptr, 0, true, 120, 0, 120, 0);
  assert(session && !peelReleaseStep(session, 120, 10, buffer.data(), bytes - 1));
  const auto step = [&](float x, float y) {
    assert(peelReleaseStep(session, x, y, buffer.data(), bytes));
    return readReleaseFrame(buffer, 2);
  };

  // Slow vertical pull advances both seams smoothly with no step jumps.
  auto previous = step(120, 0);
  const auto resting = previous;
  for (int y = 1; y <= 140; ++y) {
    const auto frame = step(120, static_cast<float>(y));
    const float seamDelta = distance(frame.start, previous.start);
    assert(seamDelta < 3.0f);
    if (y >= 24) assert(frame.curves.size() == 2);
    previous = frame;
  }

  const auto reversed = step(120, 0);
  assert(reversed.leftHeldCount == resting.leftHeldCount &&
         reversed.rightHeldStart == resting.rightHeldStart &&
         reversed.curves.size() == resting.curves.size());
  assert(distance(reversed.start, resting.start) < 0.001);
  for (size_t i = 0; i < resting.curves.size(); ++i) {
    for (size_t c = 0; c < 3; ++c) {
      assert(distance(reversed.curves[i][c], resting.curves[i][c]) < 0.001);
    }
  }

  // Slow diagonal pull along the route does not oscillate between bend and straight.
  auto* sideways = peelReleaseStart(route, 2, nullptr, 0, true, 120, 0, 120, -32);
  assert(sideways);
  auto prevSide = [&] {
    assert(peelReleaseStep(sideways, 120, -32, buffer.data(), bytes));
    return readReleaseFrame(buffer, 2);
  }();
  float prevRightX = prevSide.curves.back()[2].x;
  float prevTangent = 0;
  for (int dx = 1; dx <= 160; ++dx) {
    assert(peelReleaseStep(sideways, 120.0f + dx, -32.0f, buffer.data(), bytes));
    const auto frame = readReleaseFrame(buffer, 2);
    assert(frame.curves.size() == 2 && frame.rightHeldStart < 2);
    const Point rightSeam = frame.curves.back()[2];
    const Point control = frame.curves.back()[1];
    // Seam moves monotonically right without stepping or stalling in 24pt plateaus.
    assert(rightSeam.x >= prevRightX - 0.001f);
    assert(rightSeam.x - prevRightX < 1.5f);
    // Curve leaves the held right segment tangentially to the left with a wide radius.
    assert(control.x < rightSeam.x - 5.0f);
    assert(std::abs(control.y - rightSeam.y) < 0.01f);
    const Point mid = cubic(frame.pin, frame.curves.back()[0], control, rightSeam, 0.5f);
    const float bulge = rightSeam.x - mid.x;
    if (dx > 20) assert(bulge - prevTangent < 1.5f);
    prevRightX = rightSeam.x;
    prevTangent = bulge;
    prevSide = frame;
  }
  peelReleaseDestroy(sideways);

  // Far pull reaches both endpoints cleanly and straightens the boundary legs.
  const auto fullyLifted = step(120, 1000);
  assert(fullyLifted.leftHeldCount == 0 && fullyLifted.rightHeldStart == 2 && fullyLifted.curves.size() == 2);
  const auto onChord = [](Point point, Point a, Point b) {
    const float cross = (point.x - a.x) * (b.y - a.y) - (point.y - a.y) * (b.x - a.x);
    return std::abs(cross) / distance(a, b) < 0.001;
  };
  assert(onChord(fullyLifted.curves[0][0], {0, 0}, fullyLifted.pin));
  assert(onChord(fullyLifted.curves[0][1], {0, 0}, fullyLifted.pin));
  assert(onChord(fullyLifted.curves[1][0], fullyLifted.pin, {240, 0}));
  assert(onChord(fullyLifted.curves[1][1], fullyLifted.pin, {240, 0}));
  peelReleaseDestroy(session);

  // Duplicate consecutive route points still map cut indices back to source indices.
  const float dupRoute[]{0, 0, 0, 0, 240, 0};
  const size_t dupBytes = peelReleaseOutputBytes(3);
  std::vector<uint32_t> dupBuffer(dupBytes / sizeof(uint32_t));
  auto* dup = peelReleaseStart(dupRoute, 3, nullptr, 0, true, 120, 0, 120, -32);
  assert(dup && peelReleaseStep(dup, 120, -32, dupBuffer.data(), dupBytes));
  const auto dupPartial = readReleaseFrame(dupBuffer, 3);
  assert(dupPartial.leftHeldCount == 1 && dupPartial.rightHeldStart == 2 && dupPartial.curves.size() == 2);
  assert(peelReleaseStep(dup, 120, -1000, dupBuffer.data(), dupBytes));
  const auto dupFull = readReleaseFrame(dupBuffer, 3);
  assert(dupFull.leftHeldCount == 0 && dupFull.rightHeldStart == 3 && dupFull.curves.size() == 2);
  peelReleaseDestroy(dup);

  // During the initial shaping blend (< 24pt), active cubics preserve interior source bends.
  const float cornerRoute[]{0, 0, 100, 0, 100, 100};
  const size_t cornerBytes = peelReleaseOutputBytes(3);
  std::vector<uint32_t> cornerBuffer(cornerBytes / sizeof(uint32_t));
  auto* blend = peelReleaseStart(cornerRoute, 3, nullptr, 0, true, 100, 0, 100, 0);
  assert(blend && peelReleaseStep(blend, 100, 0, cornerBuffer.data(), cornerBytes));
  const auto unblended = readReleaseFrame(cornerBuffer, 3);
  assert(unblended.curves.size() == 2 && distance(unblended.start, {76, 0}) < 0.01 &&
         distance(unblended.curves.back()[2], {100, 24}) < 0.01);
  assert(peelReleaseStep(blend, 110, 10, cornerBuffer.data(), cornerBytes));
  const auto midBlend = readReleaseFrame(cornerBuffer, 3);
  assert(midBlend.leftHeldCount == 1 && midBlend.rightHeldStart == 2);
  assert(peelReleaseStep(blend, 140, 40, cornerBuffer.data(), cornerBytes));
  const auto fullBlend = readReleaseFrame(cornerBuffer, 3);
  assert(fullBlend.curves.size() == 2);
  peelReleaseDestroy(blend);
}

void checkSlackBow() {
  const float route[]{60, 180, 160, 80, 240, 85, 380, 180, 520, 275, 600, 280, 700, 180};
  const size_t bytes = peelReleaseOutputBytes(7);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));
  auto* session = peelReleaseStart(route, 7, nullptr, 0, true, 380, 180, 380, 148);
  assert(session);
  assert(peelReleaseStep(session, 470, 195, buffer.data(), bytes));
  const auto frame = readReleaseFrame(buffer, 7);
  assert(frame.curves.size() == 2);
  const Point seam = frame.curves[1][2];
  assert(distance(frame.curves[0][2], frame.pin) < 0.001);
  const Point chord{seam.x - frame.pin.x, seam.y - frame.pin.y};
  const Point middle = cubic(frame.pin, frame.curves[1][0], frame.curves[1][1], seam, 0.5f);
  const float offset = std::abs(chord.x * (middle.y - frame.pin.y) - chord.y * (middle.x - frame.pin.x)) /
      distance(frame.pin, seam);
  assert(offset > 1.0f);
  peelReleaseDestroy(session);
}

void checkConnectorAcrossCorner() {
  const float route[]{0, 0, 60, 0, 60, 120, 240, 120};
  const size_t bytes = peelReleaseOutputBytes(4);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));
  auto* session = peelReleaseStart(route, 4, nullptr, 0, true, 60, 96, 60, 96);
  assert(session);

  Point approaching{};
  bool crossed = false;
  for (float x = 60; x < 280 && !crossed; x += 0.25f) {
    assert(peelReleaseStep(session, x, 96, buffer.data(), bytes));
    const auto frame = readReleaseFrame(buffer, 4);
    if (frame.leftHeldCount == 0) continue;
    const Point seam = frame.start;
    const Point control = frame.curves[0][0];
    const float size = distance(control, seam);
    if (size < 0.00001f) continue;
    const Point direction{(control.x - seam.x) / size, (control.y - seam.y) / size};
    if (seam.y > 0 && seam.y < 1) approaching = direction;
    if (seam.x < 60 && seam.x > 59 && distance(approaching, {0, 0}) > 0.5) {
      assert(approaching.x * direction.x + approaching.y * direction.y > 0.95);
      crossed = true;
    }
  }
  assert(crossed);
  peelReleaseDestroy(session);
}

void checkLiftedLegsStayApart() {
  const float route[]{60, 180, 700, 180};
  const size_t bytes = peelReleaseOutputBytes(2);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));
  auto* session = peelReleaseStart(route, 2, nullptr, 0, true, 380, 180, 380, 148);
  assert(session);
  assert(peelReleaseStep(session, 560, 105, buffer.data(), bytes));
  const auto frame = readReleaseFrame(buffer, 2);

  const Point left = frame.start;
  const Point right = frame.curves.back()[2];
  assert(right.x < frame.pin.x);
  const Point axis{(left.x + right.x) / 2 - frame.pin.x, (left.y + right.y) / 2 - frame.pin.y};
  const auto side = [&](Point p) {
    return axis.x * (p.y - frame.pin.y) - axis.y * (p.x - frame.pin.x);
  };
  const float direction = std::copysign(1.0f, side(left));
  bool passedPin = false;
  for (size_t i = 0; i < frame.curves.size(); ++i) {
    for (Point control : frame.curves[i]) {
      assert(side(control) * direction * (passedPin ? -1 : 1) >= -0.005);
    }
    if (distance(frame.curves[i][2], frame.pin) < 0.001) passedPin = true;
  }
  assert(passedPin);
  // The short leg approaches the held line from the left, even with the pin to its right.
  assert(frame.curves.back()[1].x < right.x);

  // Initial lift-off on a straight segment keeps both lifted legs on their own sides.
  for (float y = 148; y >= 90; y -= 6.0f) {
    assert(peelReleaseStep(session, 380, y, buffer.data(), bytes));
    const auto lift = readReleaseFrame(buffer, 2);
    bool pastPin = false;
    for (size_t i = 0; i < lift.curves.size(); ++i) {
      const Point start = i == 0 ? lift.start : lift.curves[i - 1][2];
      for (int s = 1; s < 8; ++s) {
        const Point p = cubic(start, lift.curves[i][0], lift.curves[i][1], lift.curves[i][2], s / 8.0f);
        if (!pastPin) assert(p.x < 379.5f);
        else assert(p.x > 380.5f);
      }
      if (distance(lift.curves[i][2], lift.pin) < 0.001) pastPin = true;
    }
    assert(pastPin);
  }
  peelReleaseDestroy(session);

  // Initial lift-off pulled inward from a corner keeps the two legs from crossing.
  const float sRoute[]{60, 180, 160, 80, 240, 85, 380, 180, 520, 275, 600, 280, 700, 180};
  const size_t sBytes = peelReleaseOutputBytes(7);
  std::vector<uint32_t> sBuffer(sBytes / sizeof(uint32_t));
  auto* corner = peelReleaseStart(sRoute, 7, nullptr, 0, true, 240, 85, 240, 53);
  assert(corner);
  assert(peelReleaseStep(corner, 225, 135, sBuffer.data(), sBytes));
  const auto cornerFrame = readReleaseFrame(sBuffer, 7);
  std::vector<Point> leftPts;
  std::vector<Point> rightPts;
  bool pastCornerPin = false;
  for (size_t i = 0; i < cornerFrame.curves.size(); ++i) {
    const Point start = i == 0 ? cornerFrame.start : cornerFrame.curves[i - 1][2];
    auto& targetVec = pastCornerPin ? rightPts : leftPts;
    if (targetVec.empty()) targetVec.push_back(start);
    for (int s = 1; s <= 12; ++s) {
      targetVec.push_back(cubic(start, cornerFrame.curves[i][0], cornerFrame.curves[i][1], cornerFrame.curves[i][2], s / 12.0f));
    }
    if (distance(cornerFrame.curves[i][2], cornerFrame.pin) < 0.001) pastCornerPin = true;
  }
  assert(pastCornerPin && leftPts.size() > 2 && rightPts.size() > 2);
  const auto segmentsCross = [](Point a, Point b, Point c, Point d) {
    const auto cross = [](Point o, Point p, Point q) {
      return (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x);
    };
    const float d1 = cross(a, b, c), d2 = cross(a, b, d);
    const float d3 = cross(c, d, a), d4 = cross(c, d, b);
    return (d1 * d2 < 0) && (d3 * d4 < 0);
  };
  for (size_t i = 0; i + 2 < leftPts.size(); ++i) {
    for (size_t j = 1; j + 1 < rightPts.size(); ++j) {
      assert(!segmentsCross(leftPts[i], leftPts[i + 1], rightPts[j], rightPts[j + 1]));
    }
  }
  peelReleaseDestroy(corner);

  // Peeling over a convex peak straightens the leg instead of arching outward.
  auto* peak = peelReleaseStart(sRoute, 7, nullptr, 0, true, 380, 180, 380, 148);
  assert(peak);
  assert(peelReleaseStep(peak, 560, 90, sBuffer.data(), sBytes));
  const auto peakFrame = readReleaseFrame(sBuffer, 7);
  assert(peakFrame.curves.size() == 2);
  const Point leftSeam = peakFrame.start;
  assert(leftSeam.x < 165.0f);
  const float chordLen = distance(leftSeam, peakFrame.pin);
  for (int s = 1; s < 8; ++s) {
    const Point p = cubic(leftSeam, peakFrame.curves[0][0], peakFrame.curves[0][1], peakFrame.curves[0][2], s / 8.0f);
    const float offset = std::abs(
        (peakFrame.pin.x - leftSeam.x) * (p.y - leftSeam.y) -
        (peakFrame.pin.y - leftSeam.y) * (p.x - leftSeam.x)) / chordLen;
    assert(offset < 1.0f);
  }

  // Pulling into the valley keeps the outer left leg bowing smoothly over the
  // right leg's U-turn without intersecting it or jumping along a vertical sweep.
  assert(peelReleaseStep(peak, 600, 255, sBuffer.data(), sBytes));
  const auto valleyFrame = readReleaseFrame(sBuffer, 7);
  std::vector<Point> valleyLeft;
  std::vector<Point> valleyRight;
  bool pastValleyPin = false;
  for (size_t i = 0; i < valleyFrame.curves.size(); ++i) {
    const Point start = i == 0 ? valleyFrame.start : valleyFrame.curves[i - 1][2];
    auto& targetVec = pastValleyPin ? valleyRight : valleyLeft;
    if (targetVec.empty()) targetVec.push_back(start);
    for (int s = 1; s <= 12; ++s) {
      targetVec.push_back(cubic(start, valleyFrame.curves[i][0], valleyFrame.curves[i][1], valleyFrame.curves[i][2], s / 12.0f));
    }
    if (distance(valleyFrame.curves[i][2], valleyFrame.pin) < 0.001) pastValleyPin = true;
  }
  assert(pastValleyPin && valleyLeft.size() > 2 && valleyRight.size() > 2);
  for (size_t i = 0; i + 2 < valleyLeft.size(); ++i) {
    for (size_t j = 1; j + 1 < valleyRight.size(); ++j) {
      assert(!segmentsCross(valleyLeft[i], valleyLeft[i + 1], valleyRight[j], valleyRight[j + 1]));
    }
  }
  assert(peelReleaseStep(peak, 600, 150, sBuffer.data(), sBytes));
  auto prevSweep = readReleaseFrame(sBuffer, 7);
  for (int y = 152; y <= 350; y += 2) {
    assert(peelReleaseStep(peak, 600, static_cast<float>(y), sBuffer.data(), sBytes));
    const auto cur = readReleaseFrame(sBuffer, 7);
    if (cur.curves.size() == prevSweep.curves.size()) {
      for (size_t i = 0; i < cur.curves.size(); ++i) {
        for (size_t c = 0; c < 3; ++c) {
          assert(distance(cur.curves[i][c], prevSweep.curves[i][c]) < 15.0f);
        }
      }
    }
    prevSweep = cur;
  }
  peelReleaseDestroy(peak);

  // Peeling just past a peak from the middle slope keeps the left leg from arching
  // above the peak and from crossing the right leg's U-turn.
  auto* slope = peelReleaseStart(sRoute, 7, nullptr, 0, true, 315, 136, 315, 104);
  assert(slope);
  assert(peelReleaseStep(slope, 450, 165, sBuffer.data(), sBytes));
  const auto slopeFrame = readReleaseFrame(sBuffer, 7);
  const Point slopeSeam = slopeFrame.start;
  assert(slopeSeam.x < 160.0f);
  std::vector<Point> slopeLeft;
  std::vector<Point> slopeRight;
  bool pastSlopePin = false;
  for (size_t i = 0; i < slopeFrame.curves.size(); ++i) {
    const Point start = i == 0 ? slopeFrame.start : slopeFrame.curves[i - 1][2];
    auto& targetVec = pastSlopePin ? slopeRight : slopeLeft;
    if (targetVec.empty()) targetVec.push_back(start);
    for (int s = 1; s <= 12; ++s) {
      const Point p = cubic(start, slopeFrame.curves[i][0], slopeFrame.curves[i][1], slopeFrame.curves[i][2], s / 12.0f);
      if (!pastSlopePin) assert(p.y >= 79.0f);
      targetVec.push_back(p);
    }
    if (distance(slopeFrame.curves[i][2], slopeFrame.pin) < 0.001) pastSlopePin = true;
  }
  assert(pastSlopePin && slopeLeft.size() > 2 && slopeRight.size() > 2);
  for (size_t i = 0; i + 2 < slopeLeft.size(); ++i) {
    for (size_t j = 1; j + 1 < slopeRight.size(); ++j) {
      assert(!segmentsCross(slopeLeft[i], slopeLeft[i + 1], slopeRight[j], slopeRight[j + 1]));
    }
  }
  peelReleaseDestroy(slope);

  // Replays captured from the viewer: corner edge cases on the same route.
  struct Legs {
    std::vector<Point> left;
    std::vector<Point> right;
    Point pin;
    Point leftSeam;
    Point rightSeam;
  };
  const auto replayLegs = [&](float px, float py, float tx, float ty) {
    auto* s = peelReleaseStart(sRoute, 7, nullptr, 0, true, px, py, px, py - 32);
    assert(s);
    assert(peelReleaseStep(s, tx, ty, sBuffer.data(), sBytes));
    const auto f = readReleaseFrame(sBuffer, 7);
    Legs legs;
    legs.pin = f.pin;
    legs.leftSeam = f.start;
    legs.rightSeam = f.curves.back()[2];
    bool past = false;
    for (size_t i = 0; i < f.curves.size(); ++i) {
      const Point start = i == 0 ? f.start : f.curves[i - 1][2];
      auto& vec = past ? legs.right : legs.left;
      if (vec.empty()) vec.push_back(start);
      for (int k = 1; k <= 12; ++k) {
        vec.push_back(cubic(start, f.curves[i][0], f.curves[i][1], f.curves[i][2], k / 12.0f));
      }
      if (distance(f.curves[i][2], f.pin) < 0.001) past = true;
    }
    assert(past && legs.left.size() > 2 && legs.right.size() > 2);
    peelReleaseDestroy(s);
    return legs;
  };

  {
    // 1 backward bend: the right leg stays on its own side of the held diagonal.
    const Legs legs = replayLegs(410.98f, 196.79f, 345.22f, 130.70f);
    for (size_t i = 0; i + 2 < legs.left.size(); ++i) {
      for (size_t j = 1; j + 1 < legs.right.size(); ++j) {
        assert(!segmentsCross(legs.left[i], legs.left[i + 1], legs.right[j], legs.right[j + 1]));
      }
    }
    for (const Point p : legs.right) {
      if (p.x < 400.0f || p.x > 500.0f) continue;
      assert(p.y < 180.0f + (p.x - 380.0f) * (95.0f / 140.0f) + 2.0f);
    }
  }
  {
    // 2 straight line at inverse corner: the valley leg keeps a visible curve.
    const Legs legs = replayLegs(491.28f, 251.70f, 478.00f, 145.85f);
    float maxDev = 0;
    for (const Point p : legs.right) {
      const float dev = std::abs((legs.pin.x - legs.rightSeam.x) * (p.y - legs.rightSeam.y) -
                                 (legs.pin.y - legs.rightSeam.y) * (p.x - legs.rightSeam.x)) /
          distance(legs.pin, legs.rightSeam);
      maxDev = std::max(maxDev, dev);
    }
    assert(maxDev > 12.0f);
  }
  {
    // 3 high radius bend at the corner: the U-turn wraps the valley corner without
    // dipping below the valley floor.
    const Legs legs = replayLegs(492.55f, 259.28f, 685.39f, 127.54f);
    float maxY = -1e9f;
    float maxDev = 0;
    for (const Point p : legs.right) {
      maxY = std::max(maxY, p.y);
      const float dev = std::abs((legs.pin.x - legs.rightSeam.x) * (p.y - legs.rightSeam.y) -
                                 (legs.pin.y - legs.rightSeam.y) * (p.x - legs.rightSeam.x)) /
          distance(legs.pin, legs.rightSeam);
      maxDev = std::max(maxDev, dev);
    }
    assert(maxY <= 281.0f);
    assert(maxDev > 8.0f);
  }
  {
    // 4 small outward slope when touching a corner: the left leg stays on its chord.
    const Legs legs = replayLegs(323.73f, 141.24f, 398.97f, 123.76f);
    const float chordLen = distance(legs.leftSeam, legs.pin);
    for (const Point p : legs.left) {
      const float offset = std::abs((legs.pin.x - legs.leftSeam.x) * (p.y - legs.leftSeam.y) -
                                    (legs.pin.y - legs.leftSeam.y) * (p.x - legs.leftSeam.x)) /
          chordLen;
      assert(offset < 1.0f);
    }
  }
  {
    // 1.peel: the valley leg does not dip below the valley floor.
    const Legs legs = replayLegs(546.29f, 273.80f, 636.71f, 171.10f);
    for (const Point p : legs.right) assert(p.y <= 280.5f);
  }
  {
    // 2.peel: the outer leg stays flat past the inner U-turn without crossing it,
    // and does not jump as the pin sweeps across the chord.
    const Legs legs = replayLegs(301.60f, 122.30f, 417.94f, 153.42f);
    for (size_t i = 0; i + 2 < legs.left.size(); ++i) {
      for (size_t j = 1; j + 1 < legs.right.size(); ++j) {
        assert(!segmentsCross(legs.left[i], legs.left[i + 1], legs.right[j], legs.right[j + 1]));
      }
    }
    float minLeftY = 1e9f;
    for (const Point p : legs.left) minLeftY = std::min(minLeftY, p.y);
    assert(minLeftY >= 115.0f);

    auto* sweep = peelReleaseStart(sRoute, 7, nullptr, 0, true, 301.60f, 122.30f, 301.60f, 90.30f);
    assert(sweep);
    assert(peelReleaseStep(sweep, 417.94f, 120.0f, sBuffer.data(), sBytes));
    auto previous = readReleaseFrame(sBuffer, 7);
    for (int y = 122; y <= 176; y += 2) {
      assert(peelReleaseStep(sweep, 417.94f, static_cast<float>(y), sBuffer.data(), sBytes));
      const auto current = readReleaseFrame(sBuffer, 7);
      if (current.curves.size() == previous.curves.size()) {
        for (size_t i = 0; i < current.curves.size(); ++i) {
          for (size_t c = 0; c < 3; ++c) {
            assert(distance(current.curves[i][c], previous.curves[i][c]) < 8.0f);
          }
        }
      }
      previous = current;
    }
    peelReleaseDestroy(sweep);
  }
  {
    // pull.peel: crossing the valley corner (600, 280) on a vertical pull stays smooth.
    auto* pull = peelReleaseStart(sRoute, 7, nullptr, 0, true, 512.15f, 264.33f, 512.15f, 232.33f);
    assert(pull);
    assert(peelReleaseStep(pull, 522.0f, 170.0f, sBuffer.data(), sBytes));
    auto previous = readReleaseFrame(sBuffer, 7);
    for (int y = 168; y >= 136; y -= 2) {
      assert(peelReleaseStep(pull, 522.0f, static_cast<float>(y), sBuffer.data(), sBytes));
      const auto current = readReleaseFrame(sBuffer, 7);
      assert(current.curves.size() == 2 && previous.curves.size() == 2);
      for (size_t i = 0; i < 2; ++i) {
        for (size_t c = 0; c < 3; ++c) {
          assert(distance(current.curves[i][c], previous.curves[i][c]) < 8.0f);
        }
      }
      previous = current;
    }
    peelReleaseDestroy(pull);
  }
  {
    // pull (1).peel: peeling just past (600, 280) holds the valley floor direction
    // without bulging below the corner.
    const Legs legs = replayLegs(549.45f, 275.06f, 594.34f, 184.35f);
    for (const Point p : legs.right) assert(p.y <= 280.5f);
  }
  {
    // pull (2).peel: pulling up-right from the flat top stays tangent to the held
    // segment instead of dipping downward toward the corner (240, 85).
    const Legs legs = replayLegs(283.26f, 115.36f, 338.90f, 51.80f);
    for (const Point p : legs.left) {
      const float lineY = 80.0f + (p.x - 160.0f) * (5.0f / 80.0f);
      assert(p.y <= lineY + 0.5f);
    }
  }
}

void checkMonotonicPeelAndStops() {
  const float route[]{0, 0, 100, 0, 200, 0, 300, 0, 400, 0};
  const float stops[]{80, 0, 320, 0};
  const size_t bytes = peelReleaseOutputBytes(5);
  std::vector<uint32_t> buffer(bytes / sizeof(uint32_t));

  // Monotonic peel: easing back keeps seams at their max peeled positions; pulling further resumes peeling up to stops.
  auto* peel = peelReleaseStart(route, 5, stops, 2, false, 200, 0, 200, 0);
  assert(peel);
  assert(peelReleaseStep(peel, 200, 45, buffer.data(), bytes));
  const auto pulled = readReleaseFrame(buffer, 5);
  assert(pulled.start.x < 176.0f && pulled.start.x > 80.0f);
  assert(pulled.curves.back()[2].x > 224.0f && pulled.curves.back()[2].x < 320.0f);

  // Ease back toward the route: seams must stay fixed at the pulled high-water marks.
  assert(peelReleaseStep(peel, 200, 10, buffer.data(), bytes));
  const auto eased = readReleaseFrame(buffer, 5);
  assert(std::abs(eased.start.x - pulled.start.x) < 0.01f);
  assert(std::abs(eased.curves.back()[2].x - pulled.curves.back()[2].x) < 0.01f);
  assert(eased.curves.size() == 2);

  // Pull much further: seams resume peeling but stop hard at the bracketing markers (80 and 320).
  assert(peelReleaseStep(peel, 200, 500, buffer.data(), bytes));
  const auto clamped = readReleaseFrame(buffer, 5);
  assert(std::abs(clamped.start.x - 80.0f) < 0.01f);
  assert(std::abs(clamped.curves.back()[2].x - 320.0f) < 0.01f);
  assert(clamped.leftHeldCount == 1);
  assert(clamped.rightHeldStart == 4);
  peelReleaseDestroy(peel);

  // Magnetic mode with stops: stops still clamp hard, and easing back reattaches.
  auto* magnetic = peelReleaseStart(route, 5, stops, 2, true, 200, 0, 200, 0);
  assert(magnetic);
  assert(peelReleaseStep(magnetic, 200, 500, buffer.data(), bytes));
  const auto magClamped = readReleaseFrame(buffer, 5);
  assert(std::abs(magClamped.start.x - 80.0f) < 0.01f);
  assert(std::abs(magClamped.curves.back()[2].x - 320.0f) < 0.01f);
  assert(peelReleaseStep(magnetic, 200, 20, buffer.data(), bytes));
  const auto magReattached = readReleaseFrame(buffer, 5);
  assert(magReattached.start.x > 170.0f);
  assert(magReattached.curves.back()[2].x < 230.0f);
  peelReleaseDestroy(magnetic);

  // Pressing directly on an intermediate stop marker stays finite and valid.
  auto* onStop = peelReleaseStart(route, 5, stops, 2, false, 80, 0, 80, 0);
  assert(onStop);
  assert(peelReleaseStep(onStop, 80, 10, buffer.data(), bytes));
  const auto onStopFrame = readReleaseFrame(buffer, 5);
  assert(onStopFrame.curves.size() == 2);
  peelReleaseDestroy(onStop);
}

} // namespace

int main(int argc, char** argv) {
  assert(argc >= 2);
  if (argc == 3 && std::string(argv[1]) == "--dump") {
    std::cout << std::setprecision(9);
    const auto replay = readReplay(argv[2]);
    if (replay.release) runReleaseReplay(replay, true);
    else runReplay(replay, true);
    return 0;
  }
  for (int i = 1; i < argc; ++i) {
    const auto replay = readReplay(argv[i]);
    if (replay.release) runReleaseReplay(replay);
    else runReplay(replay, false);
  }
  checkReleaseHandoff();
  checkSlackBow();
  checkConnectorAcrossCorner();
  checkLiftedLegsStayApart();
  checkMonotonicPeelAndStops();

  // A large pull straightens the original bend instead of carrying it intact.
  const float bentRoute[]{0, 0, 50, 100, 100, 0, 200, 0};
  Frame stretched{};
  auto* bent = peelDragStart(bentRoute, 4, 100, 0, 100, 0, &stretched, sizeof(stretched));
  assert(bent && stretched.count == 3);
  assert(distance(stretched.points[4], {50, 100}) < 0.001);
  assert(peelDragStep(bent, 100, 400, &stretched, sizeof(stretched)));
  assert(distance(stretched.points[4], {50, 200}) < 15);
  assert(distance(stretched.points[7], {100, 400}) < 0.001);
  peelDragDestroy(bent);

  {
    // A lifted first target leaves the route in place, and small target moves
    // produce small cord moves with no jump anywhere along a sweep.
    const float sCurve[]{0, 0, 50, 20, 100, 0, 150, -20, 200, 0};
    Frame previous{};
    auto* sweep = peelDragStart(sCurve, 5, 100, 0, 100, -32, &previous, sizeof(previous));
    assert(sweep);
    const Frame unloaded = previous;
    Frame next{};
    assert(peelDragStep(sweep, 100, -32, &next, sizeof(next)));
    for (size_t i = 2; i < 2 + 3 * next.count; ++i) {
      assert(distance(next.points[i], unloaded.points[i]) < 0.001);
    }
    for (int step = 1; step <= 1200; ++step) {
      const double angle = step / 150.0;
      const float x = static_cast<float>(100 + 150 * std::sin(angle));
      const float y = static_cast<float>(-32 - 150 * (1 - std::cos(angle)));
      assert(peelDragStep(sweep, x, y, &next, sizeof(next)));
      for (size_t i = 0; i < 2 + 3 * next.count; ++i) {
        assert(distance(next.points[i], previous.points[i]) < 3);
      }
      previous = next;
    }
    peelDragDestroy(sweep);
  }

  const float twoBends[]{0, 0, 50, 20, 100, 0, 150, -20, 200, 0};
  Frame asymmetric{};
  auto* cord = peelDragStart(twoBends, 5, 100, 0, 100, 0, &asymmetric, sizeof(asymmetric));
  assert(cord && asymmetric.count == 4);

  assert(peelDragStep(cord, 130, 0, &asymmetric, sizeof(asymmetric)));
  assert(distance(asymmetric.points[4], {65, 0}) < 16);
  assert(distance(asymmetric.points[10], {165, -20}) < 0.001);
  checkOrderedCurves(asymmetric, {0, 0});

  assert(peelDragStep(cord, 70, 0, &asymmetric, sizeof(asymmetric)));
  assert(distance(asymmetric.points[4], {35, 20}) < 0.001);
  assert(distance(asymmetric.points[10], {135, 0}) < 16);
  checkOrderedCurves(asymmetric, {0, 0});

  // As either side gets short, the bend shrinks into the anchor-to-pin chord.
  assert(peelDragStep(cord, 30, 0, &asymmetric, sizeof(asymmetric)));
  assert(distance(asymmetric.points[4], {15, 0}) < 0.001);
  checkOrderedCurves(asymmetric, {0, 0});
  assert(peelDragStep(cord, 170, -20, &asymmetric, sizeof(asymmetric)));
  assert(distance(asymmetric.points[10], {185, -10}) < 0.001);
  checkOrderedCurves(asymmetric, {0, 0});

  // At full tension the sides meet at a sharp V without overshooting the tip.
  const Point tip{100, -400};
  assert(peelDragStep(cord, tip.x, tip.y, &asymmetric, sizeof(asymmetric)));
  assert(distance(asymmetric.points[4], {50, -200}) < 0.001);
  assert(distance(asymmetric.points[10], {150, -200}) < 0.001);
  for (size_t i : {size_t{6}, size_t{7}, size_t{8}}) {
    assert(distance(asymmetric.points[i], tip) < 0.001);
  }
  checkOrderedCurves(asymmetric, {0, 0});
  peelDragDestroy(cord);

  std::vector<float> route;
  for (int i = 0; i < 2000; ++i) {
    route.push_back(static_cast<float>(i));
    route.push_back(i % 2 == 0 ? 0.0f : 20.0f);
  }
  Frame frame{};
  assert(!peelDragStart(route.data(), route.size() / 2, 800, 0, 800, -32, &frame, sizeof(frame) - 1));
  for (int cycle = 0; cycle < 25; ++cycle) {
    auto* session = peelDragStart(route.data(), route.size() / 2, 800, 0, 800, -32, &frame, sizeof(frame));
    assert(session && frame.count == peelDragMaxCurves);
    assert(!peelDragStep(session, 800, 100, &frame, sizeof(frame) - 1));
    assert(peelDragStep(session, 800, 100, &frame, sizeof(frame)));
    peelDragDestroy(session);
  }
}
