import MapKit

/// Color runs of one route and their colors. `RouteSpans.ColorRun.color` indexes `colors`; -1 uses `base`.
struct SpanPaint {
  let runs: [RouteSpans.ColorRun]
  let colors: [CGColor]
  let base: CGColor

  func color(for run: RouteSpans.ColorRun) -> CGColor {
    colors.indices.contains(run.color) ? colors[run.color] : base
  }
}

/// Strokes each color run of a polyline in its own color, with round route ends.
/// MapKit calls `draw` on background threads, so it reads only `points` and a locked copy of the paint.
final class RouteSpanRenderer: MKOverlayPathRenderer {
  /// Assigned once in `init`, before MapKit can draw; geometry changes create a new renderer.
  private var points: [CGPoint] = []
  private let lock = NSLock()
  private var paint: SpanPaint

  init(polyline: MKPolyline, paint: SpanPaint) {
    self.paint = paint
    super.init(overlay: polyline)
    // `point(for:)` needs the initialized renderer.
    points = UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount).map { point(for: $0) }
  }

  /// Main thread only.
  func setPaint(_ next: SpanPaint) {
    lock.lock()
    paint = next
    lock.unlock()
    setNeedsDisplay()
  }

  override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
    let width = lineWidth
    lock.lock()
    let paint = paint
    lock.unlock()
    guard points.count >= 2, let first = paint.runs.first, let last = paint.runs.last else { return }
    applyStrokeProperties(to: context, atZoomScale: zoomScale)
    context.setLineCap(.butt)
    context.setLineDash(phase: 0, lengths: [])
    for run in paint.runs {
      let runPoints = RouteSpans.points(points, in: run)
      guard runPoints.count >= 2 else { continue }
      let path = CGMutablePath()
      path.addLines(between: runPoints)
      context.addPath(path)
      context.setStrokeColor(paint.color(for: run))
      context.strokePath()
    }
    let radius = width / zoomScale / 2
    for (point, run) in [(points[0], first), (points[points.count - 1], last)] {
      context.setFillColor(paint.color(for: run))
      context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }
  }
}
