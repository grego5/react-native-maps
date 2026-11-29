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

/// A span paint laid out on points: one path per run and the two route ends. Strokes butt-capped runs,
/// then fills outward half discs at the route ends, so translucent colors never overlap themselves.
struct SpanStroke {
  private var runs: [(color: CGColor, path: CGPath, bounds: CGRect)] = []
  private var ends: [(center: CGPoint, facing: CGFloat, color: CGColor)] = []

  init() {}

  init(_ paint: SpanPaint, points: [CGPoint]) {
    guard points.count >= 2, let first = paint.runs.first, let last = paint.runs.last else { return }
    runs.reserveCapacity(paint.runs.count)
    for run in paint.runs {
      let runPoints = RouteSpans.points(points, in: run)
      guard runPoints.count >= 2 else { continue }
      let path = CGMutablePath()
      path.addLines(between: runPoints)
      runs.append((paint.color(for: run), path, path.boundingBoxOfPath))
    }
    let start = points[0], end = points[points.count - 1]
    for (center, neighbor, run) in [(start, points.dropFirst().first { $0 != start }, first),
                                    (end, points.dropLast().last { $0 != end }, last)] {
      guard let neighbor else { continue }
      ends.append((center, atan2(center.y - neighbor.y, center.x - neighbor.x), paint.color(for: run)))
    }
  }

  /// Strokes runs whose bounds meet `clip`, or every run when `clip` is nil.
  func draw(width: CGFloat, clip: CGRect?, in context: CGContext) {
    context.setLineWidth(width)
    context.setLineCap(.butt)
    context.setLineDash(phase: 0, lengths: [])
    for run in runs {
      if let clip, !Self.overlaps(run.bounds, clip) { continue }
      context.setStrokeColor(run.color)
      context.addPath(run.path)
      context.strokePath()
    }
    for end in ends {
      context.move(to: end.center)
      context.addArc(center: end.center, radius: width / 2, startAngle: end.facing - .pi / 2,
                     endAngle: end.facing + .pi / 2, clockwise: false)
      context.closePath()
      context.setFillColor(end.color)
      context.fillPath()
    }
  }

  /// Inclusive overlap. `CGRect.intersects` is false for the zero-width or zero-height bounds of a
  /// vertical or horizontal run.
  private static func overlaps(_ bounds: CGRect, _ clip: CGRect) -> Bool {
    !bounds.isNull && bounds.maxX >= clip.minX && bounds.minX <= clip.maxX
      && bounds.maxY >= clip.minY && bounds.minY <= clip.maxY
  }
}

/// Strokes each color run of a polyline in its own color, with round route ends.
/// MapKit calls `draw` once per tile on background threads, so it reads only a locked copy of the stroke
/// and its width, published together; it ignores the renderer's own stroke properties.
final class RouteSpanRenderer: MKOverlayPathRenderer {
  /// Assigned once in `init`, before MapKit can draw; geometry changes create a new renderer.
  private var points: [CGPoint] = []
  private let lock = NSLock()
  private var stroke = SpanStroke()
  /// Display points.
  private var width: CGFloat

  init(polyline: MKPolyline, paint: SpanPaint, width: CGFloat) {
    self.width = width
    super.init(overlay: polyline)
    // `point(for:)` needs the initialized renderer.
    points = UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount).map { point(for: $0) }
    stroke = SpanStroke(paint, points: points)
  }

  /// Main thread only. A nil `paint` keeps the laid-out runs. The caller calls `setNeedsDisplay()`.
  func setStyle(paint: SpanPaint?, width: CGFloat) {
    let laidOut = paint.map { SpanStroke($0, points: points) }
    lock.lock()
    if let laidOut { stroke = laidOut }
    self.width = width
    lock.unlock()
  }

  override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
    lock.lock()
    let stroke = stroke, width = width / zoomScale
    lock.unlock()
    context.setLineJoin(.round)
    stroke.draw(width: width, clip: rect(for: mapRect).insetBy(dx: -width, dy: -width), in: context)
  }
}
