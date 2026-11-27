#pragma once

#include <stddef.h>

struct PeelDragSession;

// Native byte order: uint32 curve count, two float32 connector points (grab, target),
// then six float32 values per cubic (control 1, control 2, end). Start at route[0].
constexpr size_t peelDragMaxCurves = 24;
constexpr size_t peelDragOutputBytes = 20 + 24 * peelDragMaxCurves;

extern "C" {
// Start writes the unloaded fit and records the first target. Step moves the grab by
// the target's displacement from that first target, so the first target leaves the
// route undeformed. The connector points join the grab to the target.
PeelDragSession* peelDragStart(const float* routeXY, size_t pointCount,
                              float pressX, float pressY, float targetX, float targetY,
                              void* output, size_t outputBytes) noexcept;
bool peelDragStep(const PeelDragSession* session, float targetX, float targetY,
                  void* output, size_t outputBytes) noexcept;
void peelDragDestroy(PeelDragSession* session) noexcept;
}

struct PeelReleaseSession;

// Per-route output capacity. Native byte order: uint32 curve count, first free
// curve, and one past the last free curve, followed by the same two indices
// for the visible lift; float32 pin x/y; then six float32
// coordinates per cubic. The first curve begins at the route's first point.
extern "C" {
size_t peelReleaseOutputBytes(size_t pointCount) noexcept;
PeelReleaseSession* peelReleaseStart(const float* routeXY, size_t pointCount,
                                    float pressX, float pressY, float targetX, float targetY) noexcept;
bool peelReleaseStep(PeelReleaseSession* session, float targetX, float targetY,
                     void* output, size_t outputBytes) noexcept;
void peelReleaseDestroy(PeelReleaseSession* session) noexcept;
}
