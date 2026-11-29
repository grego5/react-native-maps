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
  static func runs(from starts: [Double], pointCount: Int) -> [ColorRun] {
    guard pointCount >= 2 else { return [] }
    let end = Double(pointCount - 1)
    var kept: [(start: Double, color: Int)] = []
    kept.reserveCapacity(starts.count)
    for (index, raw) in starts.enumerated() where !raw.isNaN {
      let start = min(max(raw, 0), end)
      if let last = kept.last, start <= last.start { continue }
      kept.append((start, index))
    }
    var runs: [ColorRun] = []
    runs.reserveCapacity(kept.count + 1)
    let firstStart = kept.first?.start ?? end
    if firstStart > 0 { runs.append(ColorRun(start: 0, end: firstStart, color: -1)) }
    for (position, span) in kept.enumerated() {
      let stop = position + 1 < kept.count ? kept[position + 1].start : end
      if stop > span.start { runs.append(ColorRun(start: span.start, end: stop, color: span.color)) }
    }
    return runs
  }
}
