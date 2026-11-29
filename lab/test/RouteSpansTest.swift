import Foundation

private func expect(_ condition: Bool, _ message: String) {
  if !condition {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
  }
}

private typealias Run = RouteSpans.ColorRun

private func runs(_ starts: [Double], _ count: Int) -> [Run] {
  RouteSpans.runs(from: starts, pointCount: count)
}

private func covers(_ result: [Run], _ count: Int) -> Bool {
  let total = result.reduce(0) { $0 + ($1.end - $1.start) }
  return abs(total - Double(count - 1)) < 1e-9 && result.allSatisfy { $0.end > $0.start }
}

@main
enum RouteSpansTest {
  static func main() {
    // 1. No spans: one base run.
    expect(runs([], 5) == [Run(start: 0, end: 4, color: -1)], "no spans")

    // 2. Span inside the route.
    expect(runs([2], 5) == [Run(start: 0, end: 2, color: -1), Run(start: 2, end: 4, color: 0)], "one span")

    // 3. Span at 0 and a fractional start, no base run.
    expect(runs([0, 1.5], 4) == [Run(start: 0, end: 1.5, color: 0), Run(start: 1.5, end: 3, color: 1)], "fractional span")

    // 4. Out-of-order and out-of-range starts.
    expect(
      runs([1, 0.5, 2], 4) == [Run(start: 0, end: 1, color: -1), Run(start: 1, end: 2, color: 0), Run(start: 2, end: 3, color: 2)],
      "out of order keeps original indexes"
    )
    expect(runs([-3], 3) == [Run(start: 0, end: 2, color: 0)], "negative start clamps to 0")
    expect(runs([1, 9], 3) == [Run(start: 0, end: 1, color: -1), Run(start: 1, end: 2, color: 0)], "start past the end is dropped")
    expect(runs([1, 1], 3) == [Run(start: 0, end: 1, color: -1), Run(start: 1, end: 2, color: 0)], "repeated start is dropped")
    expect(runs([.nan, 1], 3) == [Run(start: 0, end: 1, color: -1), Run(start: 1, end: 2, color: 1)], "NaN start is dropped")

    // 5. Coverage and positive lengths.
    for (starts, count) in [([], 2), ([2], 5), ([0, 1.5], 4), ([1, 0.5, 2], 4), ([-1, 0, 7, 3.25, 3.5], 6), ([4], 5)] as [([Double], Int)] {
      expect(covers(runs(starts, count), count), "coverage \(starts) \(count)")
    }

    // 6. Too few points.
    expect(runs([1], 1).isEmpty, "one point")
    expect(runs([], 0).isEmpty, "no points")

    // 7. Run points interpolate fractional ends and keep whole indexes inside.
    let line = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0)]
    expect(
      RouteSpans.points(line, in: Run(start: 0.5, end: 1.5, color: 0)) == [CGPoint(x: 5, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 15, y: 0)],
      "fractional run points"
    )
    expect(RouteSpans.points(line, in: Run(start: 0, end: 2, color: 0)) == line, "whole run points")
    expect(
      RouteSpans.points(line, in: Run(start: 1, end: 2, color: 0)) == [CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0)],
      "last segment points"
    )

    print("RouteSpans Swift tests passed")
  }
}
