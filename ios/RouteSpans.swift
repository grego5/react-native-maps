import Foundation

/// Color runs over coordinate-index positions, shared by the route presenters.
enum RouteSpans {
  /// One colored stretch of a route. `color` is -1 for the base `strokeColor`, otherwise the span's index.
  struct ColorRun: Equatable {
    var start: Double
    var end: Double
    var color: Int
  }

  /// Runs covering `0...pointCount - 1`. Starts are clamped to the route; a start not above the previous
  /// kept start is dropped. Zero-length runs are omitted, and no starts give one base run.
  static func runs(from starts: some Sequence<Double>, pointCount: Int) -> [ColorRun] {
    guard pointCount >= 2 else { return [] }
    let end = Double(pointCount - 1)
    var runs: [ColorRun] = []
    runs.reserveCapacity(starts.underestimatedCount + 1)
    // The open run; `kept` is the last kept start, below every clamped start until one is kept.
    var open = (start: 0.0, color: -1)
    var kept = -1.0
    for (index, raw) in starts.enumerated() where !raw.isNaN {
      let start = min(max(raw, 0), end)
      guard start > kept else { continue }
      if start > open.start { runs.append(ColorRun(start: open.start, end: start, color: open.color)) }
      open = (start, index)
      kept = start
    }
    if end > open.start { runs.append(ColorRun(start: open.start, end: end, color: open.color)) }
    return runs
  }

  /// The points of `run`: its interpolated fractional ends and every whole index strictly inside it.
  static func points(_ points: [CGPoint], in run: ColorRun) -> [CGPoint] {
    guard points.count >= 2, run.end > run.start else { return [] }
    var result: [CGPoint] = [point(points, at: run.start)]
    var index = Int(run.start.rounded(.down)) + 1
    while index < points.count - 1 && Double(index) < run.end {
      result.append(points[index])
      index += 1
    }
    result.append(point(points, at: run.end))
    return result
  }

  /// The point at a coordinate-index position, interpolated inside its segment.
  private static func point(_ points: [CGPoint], at position: Double) -> CGPoint {
    let last = points.count - 1
    let clamped = min(max(position, 0), Double(last))
    let index = min(Int(clamped.rounded(.down)), last - 1)
    let t = CGFloat(clamped - Double(index))
    let a = points[index], b = points[index + 1]
    return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
  }
}
