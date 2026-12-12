#pragma once

#include <stddef.h>

struct PeelReleaseSession;

// Per-route output capacity. Native byte order: uint32 active lifted curve count,
// uint32 leftHeldCount (leading source vertices before the left seam; 0 when lifted
// to route start), uint32 rightHeldStart (first trailing source vertex after the
// right seam; pointCount when lifted to route end); float32 pin x/y and active
// start x/y (the left seam); then six float32 coordinates per active cubic (control
// 1, control 2, end). The last cubic ends at the right seam.
extern "C" {
size_t peelReleaseOutputBytes(size_t pointCount) noexcept;
PeelReleaseSession* peelReleaseStart(const float* routeXY, size_t pointCount,
                                     const float* stopXY, size_t stopCount,
                                     bool reattach,
                                     float pressX, float pressY, float targetX, float targetY) noexcept;
bool peelReleaseStep(PeelReleaseSession* session, float targetX, float targetY,
                     void* output, size_t outputBytes) noexcept;
void peelReleaseDestroy(PeelReleaseSession* session) noexcept;
}
