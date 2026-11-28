package com.margelo.nitro.mapssession;

/** Segment-distance helper for polyline hit testing, in screen pixels. */
final class PolylineHits {
  private PolylineHits() {}

  static double segmentDistanceSquared(double ax, double ay, double bx, double by, double x, double y) {
    double dx = bx - ax;
    double dy = by - ay;
    double lengthSquared = dx * dx + dy * dy;
    double t = lengthSquared == 0 ? 0 : ((x - ax) * dx + (y - ay) * dy) / lengthSquared;
    if (t < 0) {
      t = 0;
    } else if (t > 1) {
      t = 1;
    }
    double px = x - (ax + t * dx);
    double py = y - (ay + t * dy);
    return px * px + py * py;
  }
}
