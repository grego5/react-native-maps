import MapKit
import UIKit

final class AppleMapPresenter: NSObject, MapPresenter, MKMapViewDelegate {
  private final class IconRequest {
    let key: MarkerImages.Key
    init(_ key: MarkerImages.Key) { self.key = key }
  }

  private final class Annotation: MKPointAnnotation {
    var id = ""
    var iconRequest: IconRequest?
    var icon: UIImage?
    var hoverIconRequest: IconRequest?
    var hoverIcon: UIImage?
    var anchor = CGPoint(x: 0.5, y: 1)
    var hoverAnchor: CGPoint?
    var rank = 0
    /// False until the first image result for a marker created with an image, so it never shows the default pin first.
    var shown = false
  }

  private let map = MKMapView()
  private let defaultIcon: UIImage? = {
    guard let symbol = UIImage(
      systemName: "mappin.circle.fill",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)
    )?.withTintColor(.systemRed, renderingMode: .alwaysOriginal) else { return nil }
    return UIGraphicsImageRenderer(size: symbol.size).image { _ in
      symbol.draw(at: .zero)
    }
  }()
  private var markers = [String: Annotation]()
  private var lines = [String: MKPolyline]()
  private var hiddenDragLine: MKPolyline?
  /// `paint` is set for routes with spans, which draw with `RouteSpanRenderer`.
  private typealias LineStyle = (color: UIColor, width: CGFloat, dash: [NSNumber]?, paint: SpanPaint?)
  private var routeStyles = [ObjectIdentifier: LineStyle]()
  private var snapshotters = [UUID: MKMapSnapshotter]()
  private var rendered = false
  private var closed = false
  private var configured: MapOptions?
  private var gesturesSuspended = false

  var onRendered: (() -> Void)?
  var onSDKTap: ((CLLocationCoordinate2D, CLLocationCoordinate2D, String?) -> Void)?
  var onPOITap: ((MapPoiTap) -> Void)?
  var onCalloutClose: ((String) -> Void)?
  var onMarkerImageLoaded: (() -> Void)?

  private var poiSelectedAt: CFTimeInterval?
  private var openCalloutMarkerId: String?
  private var calloutOpenedAt: CFTimeInterval = 0
  private var hoveredMarkerIds = Set<String>()
  private var hoverFallbackImage: UIImage?
  private var hoverFallbackAnchor: CGPoint?
  private var applyingMarkers = false
  var needsMapTapRecognizer: Bool { true }
  var onCamera: ((MapCameraPhase) -> Void)?
  var view: UIView { map }

  override init() {
    super.init()
    map.delegate = self
  }

  func applyMarkerChanges(_ delta: MarkerDelta) {
    applyingMarkers = true
    defer { applyingMarkers = false }
    let countBefore = markers.count
    for id in delta.removed {
      if hoveredMarkerIds.remove(id) != nil && hoveredMarkerIds.isEmpty {
        hoverFallbackImage = nil
        hoverFallbackAnchor = nil
      }
      if openCalloutMarkerId == id { notifyCalloutClosed(id) }
      if let removed = markers.removeValue(forKey: id) { map.removeAnnotation(removed) }
    }
    for (_, spec) in delta.set { updateMarker(spec) }
    guard let ranked = delta.ranked else { return }
    // `configure` derives `zPriority` from `rank / (count - 1)`, so a count change moves every marker.
    let countChanged = markers.count != countBefore
    for (rank, spec) in ranked.enumerated() {
      guard let marker = markers[spec.id], countChanged || marker.rank != rank else { continue }
      marker.rank = rank
      if let view = map.view(for: marker) { configure(view, for: marker) }
    }
  }

  /// Creates the marker, or updates its fields and icons. A new marker gets its rank from `ranked`.
  private func updateMarker(_ spec: StoredMarker) {
    let location = spec.coordinate
    guard let marker = markers[spec.id] else {
      let marker = Annotation()
      marker.id = spec.id
      marker.coordinate = location
      marker.title = spec.title
      marker.subtitle = spec.description
      marker.anchor = spec.anchorPoint
      marker.hoverAnchor = spec.hoverAnchorPoint
      marker.shown = spec.image == nil
      markers[spec.id] = marker
      map.addAnnotation(marker)
      updateMarkerIcon(marker, key: spec.image)
      updateMarkerHoverIcon(spec.id, marker: marker, key: spec.hoverImage)
      return
    }
    if marker.coordinate.latitude != location.latitude || marker.coordinate.longitude != location.longitude {
      marker.coordinate = location
    }
    if marker.title != spec.title { marker.title = spec.title }
    if marker.subtitle != spec.description { marker.subtitle = spec.description }
    let anchorChanged = marker.anchor != spec.anchorPoint
    let hoverAnchorChanged = marker.hoverAnchor != spec.hoverAnchorPoint
    if anchorChanged { marker.anchor = spec.anchorPoint }
    if hoverAnchorChanged { marker.hoverAnchor = spec.hoverAnchorPoint }
    if anchorChanged || (hoverAnchorChanged && hoveredMarkerIds.contains(spec.id)) {
      if let view = map.view(for: marker) { configure(view, for: marker) }
    }
    updateMarkerIcon(marker, key: spec.image)
    updateMarkerHoverIcon(spec.id, marker: marker, key: spec.hoverImage)
  }

  /// Keeps the current icon until the new image loads, so a swap never shows the default pin in between.
  /// A new marker's view stays hidden until its first result; a failed load shows the default pin.
  private func updateMarkerIcon(_ marker: Annotation, key: MarkerImages.Key?) {
    guard marker.iconRequest?.key != key else { return }
    guard let key else {
      marker.iconRequest = nil
      marker.icon = nil
      applyIcon(marker)
      return
    }
    let request = IconRequest(key)
    marker.iconRequest = request
    MarkerImages.shared.load(key) { [weak self, weak marker] result in
      guard let self, let marker, marker.iconRequest === request else { return }
      marker.icon = try? result.get()
      self.applyIcon(marker)
      if !self.applyingMarkers { self.onMarkerImageLoaded?() }
    }
  }

  private func updateMarkerHoverIcon(_ id: String, marker: Annotation, key: MarkerImages.Key?) {
    guard marker.hoverIconRequest?.key != key else { return }
    guard let key else {
      marker.hoverIconRequest = nil
      marker.hoverIcon = nil
      if hoveredMarkerIds.contains(id), let view = map.view(for: marker) { configure(view, for: marker) }
      return
    }
    let request = IconRequest(key)
    marker.hoverIconRequest = request
    MarkerImages.shared.load(key) { [weak self, weak marker] result in
      guard let self, let marker, marker.hoverIconRequest === request else { return }
      marker.hoverIcon = try? result.get()
      if self.hoveredMarkerIds.contains(id), let view = self.map.view(for: marker) {
        self.configure(view, for: marker)
      }
    }
  }

  private func configure(_ view: MKAnnotationView, for marker: Annotation) {
    let hovered = hoveredMarkerIds.contains(marker.id)
    let ownHover = hovered ? marker.hoverIcon : nil
    let fallbackHover = (hovered && ownHover == nil) ? hoverFallbackImage : nil
    let icon = ownHover ?? fallbackHover ?? marker.icon ?? defaultIcon
    let anchor: CGPoint
    if ownHover != nil {
      anchor = marker.hoverAnchor ?? marker.anchor
    } else if fallbackHover != nil {
      anchor = marker.hoverAnchor ?? hoverFallbackAnchor ?? marker.anchor
    } else {
      anchor = marker.anchor
    }
    let size = icon?.size ?? .zero
    view.image = icon
    // Places the anchor point of the image on the coordinate.
    view.centerOffset = CGPoint(x: (0.5 - anchor.x) * size.width, y: (0.5 - anchor.y) * size.height)
    let count = max(1, markers.count)
    let fraction = count > 1 ? Float(marker.rank) / Float(count - 1) : 0
    let priority: Float = hovered ? (900 + fraction * 100) : (fraction * 899)
    view.zPriority = MKAnnotationViewZPriority(rawValue: priority)
    view.canShowCallout = true
    view.isHidden = !marker.shown
  }

  func applyRouteChanges(_ delta: RouteDelta) {
    var currentOverlays = map.overlays(in: .aboveRoads)
    var removedLines = Set<ObjectIdentifier>()
    for id in delta.removed {
      guard let removed = lines.removeValue(forKey: id) else { continue }
      let key = ObjectIdentifier(removed)
      routeStyles.removeValue(forKey: key)
      map.removeOverlay(removed)
      removedLines.insert(key)
    }
    if !removedLines.isEmpty { currentOverlays.removeAll { removedLines.contains(ObjectIdentifier($0 as AnyObject)) } }

    for (_, route) in delta.geometry {
      // A new line is placed by the `ranked` step, which every added ID produces.
      replaceLine(route, overlays: &currentOverlays)
    }

    for (old, route) in delta.restyled {
      guard let line = lines[route.id] else { continue }
      if old.hasSpans != route.hasSpans {
        // The renderer class changes, so the overlay is replaced in place.
        replaceLine(route, overlays: &currentOverlays)
        continue
      }
      guard old.strokeColor != route.strokeColor || old.strokeWidth != route.strokeWidth ||
              old.dashPattern != route.dashPattern || !sameRouteSpans(old.spans, route.spans) else { continue }
      let style = lineStyle(route, pointCount: line.pointCount)
      routeStyles[ObjectIdentifier(line)] = style
      if let renderer = map.renderer(for: line) as? MKOverlayPathRenderer {
        applyStyle(style, to: renderer)
        if let spanRenderer = renderer as? RouteSpanRenderer {
          let repaint = old.strokeColor != route.strokeColor || !sameRouteSpans(old.spans, route.spans)
          spanRenderer.setStyle(paint: repaint ? style.paint : nil, width: style.width)
        }
        renderer.setNeedsDisplay()
      }
    }

    guard let ranked = delta.ranked else { return }
    let rankedLines = ranked.compactMap { lines[$0.id] }
    let routeLines = Set(rankedLines.map(ObjectIdentifier.init))
    let placedOrder = currentOverlays.lazy.map { ObjectIdentifier($0 as AnyObject) }.filter(routeLines.contains)
    let placed = Set(placedOrder)
    let targetOrder = rankedLines.lazy.map(ObjectIdentifier.init).filter(placed.contains)
    let reorder = !placedOrder.elementsEqual(targetOrder)
    if reorder {
      map.removeOverlays(rankedLines.filter { placed.contains(ObjectIdentifier($0)) })
      currentOverlays.removeAll { placed.contains(ObjectIdentifier($0 as AnyObject)) }
    }
    // Only the first line looks ahead, before any insert, when the placed lines are still on the map
    // unless they were removed to reorder.
    var previousLine: MKPolyline?
    for (index, line) in rankedLines.enumerated() {
      let following = previousLine == nil && !reorder
        ? rankedLines[(index + 1)...].first { placed.contains(ObjectIdentifier($0)) }
        : nil
      insertIfNeeded(line, after: previousLine, before: following, overlays: &currentOverlays)
      previousLine = line
    }
  }

  /// Stores a new line for `route` and puts it at the old line's `.aboveRoads` index, if any.
  private func replaceLine(_ route: StoredRoute, overlays currentOverlays: inout [MKOverlay]) {
    let points = route.coordinates
    let line = MKPolyline(coordinates: points, count: points.count)
    routeStyles[ObjectIdentifier(line)] = lineStyle(route, pointCount: points.count)
    guard let old = lines.updateValue(line, forKey: route.id) else { return }
    routeStyles.removeValue(forKey: ObjectIdentifier(old))
    if let index = levelIndex(old, in: currentOverlays) {
      map.insertOverlay(line, at: index, level: .aboveRoads)
      currentOverlays.insert(line, at: index)
      map.removeOverlay(old)
      currentOverlays.remove(at: index + 1)
    }
  }

  var flatNorthUp: Bool { map.camera.heading == 0 && map.camera.pitch == 0 }

  func hideDraggedRoute(_ id: String) {
    guard let line = lines[id] else { return }
    hiddenDragLine = line
    map.renderer(for: line)?.alpha = 0
  }

  func restoreDraggedRoute(_ id: String) {
    if let line = lines[id] { map.renderer(for: line)?.alpha = 1 }
    hiddenDragLine = nil
  }

  func markerIconSize(for id: String) -> CGSize? {
    guard let marker = markers[id], marker.shown else { return nil }
    return (marker.icon ?? defaultIcon)?.size
      ?? CGSize(width: DropTargets.defaultPinWidth, height: DropTargets.defaultPinHeight)
  }

  func setHoverTargets(_ ids: Set<String>, fallbackImage: UIImage?, fallbackAnchor: CGPoint?) {
    let nextFallback = ids.isEmpty ? nil : fallbackImage
    let nextFallbackAnchor = ids.isEmpty ? nil : fallbackAnchor
    let fallbackChanged = hoverFallbackImage !== nextFallback || hoverFallbackAnchor != nextFallbackAnchor
    if hoveredMarkerIds == ids && !fallbackChanged { return }
    let previousIds = hoveredMarkerIds
    hoveredMarkerIds = ids
    hoverFallbackImage = nextFallback
    hoverFallbackAnchor = nextFallbackAnchor
    for id in previousIds where !ids.contains(id) {
      if let marker = markers[id], let view = map.view(for: marker) {
        configure(view, for: marker)
      }
    }
    for id in ids where fallbackChanged || !previousIds.contains(id) {
      if let marker = markers[id], let view = map.view(for: marker) {
        configure(view, for: marker)
      }
    }
  }

  private func levelIndex(_ line: MKPolyline, in overlays: [MKOverlay]) -> Int? {
    overlays.firstIndex { $0 as AnyObject === line }
  }

  private func insertIfNeeded(
    _ line: MKPolyline,
    after previous: MKPolyline?,
    before following: MKPolyline?,
    overlays: inout [MKOverlay]
  ) {
    if levelIndex(line, in: overlays) != nil { return }
    if let previous, let index = levelIndex(previous, in: overlays) {
      map.insertOverlay(line, at: index + 1, level: .aboveRoads)
      overlays.insert(line, at: index + 1)
    } else if let following, let index = levelIndex(following, in: overlays) {
      map.insertOverlay(line, at: index, level: .aboveRoads)
      overlays.insert(line, at: index)
    } else {
      map.addOverlay(line, level: .aboveRoads)
      overlays.append(line)
    }
  }

  func clearFeatures() {
    map.removeAnnotations(markers.values.map { $0 })
    map.removeOverlays(lines.values.map { $0 })
    markers.removeAll()
    hoveredMarkerIds.removeAll()
    hoverFallbackImage = nil
    hoverFallbackAnchor = nil
    openCalloutMarkerId = nil
    calloutOpenedAt = 0
    lines.removeAll()
    routeStyles.removeAll()
  }

  func moveCamera(_ center: CLLocationCoordinate2D, zoom: Double, duration: Double) {
    guard CLLocationCoordinate2DIsValid(center), zoom.isFinite, !map.bounds.isEmpty else { return }
    let worldWidth = MKMapRect.world.size.width
    let width = min(worldWidth, max(1, worldWidth * Double(map.bounds.width) / (256 * pow(2, zoom))))
    let height = width * Double(map.bounds.height / map.bounds.width)
    let point = MKMapPoint(center)
    let rect = MKMapRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    guard duration > 0 else {
      map.setVisibleMapRect(rect, animated: false)
      return
    }
    // Unverified on a simulator: if MapKit ignores the UIView duration, switch to `animated: true`.
    UIView.animate(withDuration: duration / 1000) {
      self.map.setVisibleMapRect(rect, animated: false)
    }
  }

  /// Inverse of `moveCamera`'s 256-point tile conversion.
  var camera: MapCamera {
    let zoom = log2(MKMapRect.world.size.width * Double(map.bounds.width) / (256 * map.visibleMapRect.size.width))
    return MapCamera(center: map.centerCoordinate.mapCoordinate, zoom: zoom)
  }

  func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
    map.convert(coordinate, toPointTo: map)
  }

  func unproject(_ point: CGPoint) -> CLLocationCoordinate2D {
    map.convert(point, toCoordinateFrom: map)
  }

  func marker(at point: CGPoint) -> (id: String, coordinate: CLLocationCoordinate2D)? {
    var best: Annotation?
    for marker in markers.values {
      if let best, marker.rank <= best.rank { continue }
      guard let view = map.view(for: marker), !view.isHidden else { continue }
      if view.point(inside: view.convert(point, from: map), with: nil) { best = marker }
    }
    return best.map { ($0.id, $0.coordinate) }
  }

  /// MapKit ignores `mapStyle`, `mapType`, and `showsIndoors`.
  func apply(_ options: MapOptions?) {
    configured = options
    map.showsBuildings = options?.showsBuildings ?? true
    if !gesturesSuspended { applyGestures() }
  }

  private func applyGestures() {
    map.isScrollEnabled = configured?.scrollEnabled ?? true
    map.isZoomEnabled = configured?.zoomEnabled ?? true
    map.isRotateEnabled = configured?.rotateEnabled ?? true
    map.isPitchEnabled = configured?.pitchEnabled ?? true
  }

  func suspendCameraGestures() -> () -> Void {
    gesturesSuspended = true
    map.isScrollEnabled = false
    map.isZoomEnabled = false
    map.isRotateEnabled = false
    map.isPitchEnabled = false
    return { [weak self] in
      guard let self else { return }
      self.gesturesSuspended = false
      self.applyGestures()
    }
  }

  func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
    onCamera?(.start)
  }

  func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
    onCamera?(.idle)
  }

  func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
    if fullyRendered && !rendered {
      rendered = true
      onRendered?()
    }
  }

  private func notifyCalloutClosed(_ id: String) {
    guard openCalloutMarkerId == id else { return }
    openCalloutMarkerId = nil
    calloutOpenedAt = 0
    onCalloutClose?(id)
  }

  func calloutTapped(_ markerId: String?) {
    guard let openId = openCalloutMarkerId, let open = markers[openId] else { return }
    guard openId == markerId else {
      // MapKit's deselection closes a selected callout. One it never selected, waiting for its marker or
      // requested off screen, has no selection to clear.
      if !map.selectedAnnotations.contains(where: { $0 === open }) { notifyCalloutClosed(openId) }
      return
    }
    guard CACurrentMediaTime() - calloutOpenedAt > 0.15 else { return }
    map.deselectAnnotation(open, animated: true)
    notifyCalloutClosed(openId)
  }

  /// A hidden marker opens the callout when its first image result shows it.
  func showCallout(_ id: String) throws {
    guard let marker = markers[id] else { throw MapSurfaceError.unknownMarker }
    if let previous = openCalloutMarkerId, previous != id { notifyCalloutClosed(previous) }
    openCalloutMarkerId = id
    calloutOpenedAt = 0
    if marker.shown {
      map.selectAnnotation(marker, animated: true)
    } else {
      for annotation in map.selectedAnnotations where annotation is Annotation {
        map.deselectAnnotation(annotation, animated: true)
      }
    }
  }

  /// Applies a new base icon result. It shows a hidden marker and opens its pending callout.
  private func applyIcon(_ marker: Annotation) {
    let appearing = !marker.shown
    marker.shown = true
    if let view = map.view(for: marker) { configure(view, for: marker) }
    if appearing, openCalloutMarkerId == marker.id { map.selectAnnotation(marker, animated: true) }
  }

  func hideCallout() {
    let openId = openCalloutMarkerId
    for annotation in map.selectedAnnotations where annotation is Annotation {
      map.deselectAnnotation(annotation, animated: true)
    }
    if let openId { notifyCalloutClosed(openId) }
  }

  func setPOITapsEnabled(_ enabled: Bool) {
    let features: MKMapFeatureOptions = enabled ? [.pointsOfInterest] : []
    if map.selectableMapFeatures != features { map.selectableMapFeatures = features }
  }

  func consumePOITap() -> Bool {
    guard let selectedAt = poiSelectedAt else { return false }
    poiSelectedAt = nil
    return CACurrentMediaTime() - selectedAt < 0.5
  }

  func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
    if let marker = annotation as? Annotation {
      if let previous = openCalloutMarkerId, previous != marker.id { notifyCalloutClosed(previous) }
      // A marker without a title has no callout, so it closes the previous one like the Google providers.
      guard marker.title?.isEmpty == false else {
        mapView.deselectAnnotation(marker, animated: false)
        return
      }
      openCalloutMarkerId = marker.id
      calloutOpenedAt = CACurrentMediaTime()
      return
    }
    guard let feature = annotation as? MKMapFeatureAnnotation else { return }
    // Deselect at once so the default POI card does not stay open.
    mapView.deselectAnnotation(feature, animated: false)
    poiSelectedAt = CACurrentMediaTime()
    let name = feature.title ?? ""
    let coordinate = feature.coordinate.mapCoordinate
    guard #available(iOS 18.0, *) else {
      onPOITap?(MapPoiTap(placeId: nil, name: name, coordinate: coordinate))
      return
    }
    MKMapItemRequest(mapFeatureAnnotation: feature).getMapItem { [weak self] item, _ in
      DispatchQueue.main.async {
        guard let self, !self.closed else { return }
        self.onPOITap?(MapPoiTap(placeId: item?.identifier?.rawValue, name: name, coordinate: coordinate))
      }
    }
  }

  func mapView(_ mapView: MKMapView, didDeselect annotation: any MKAnnotation) {
    if let marker = annotation as? Annotation {
      notifyCalloutClosed(marker.id)
    }
  }

  func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
    guard let annotation = annotation as? Annotation else { return nil }
    let reuseID = "NitroMapMarker"
    let marker = mapView.dequeueReusableAnnotationView(withIdentifier: reuseID)
      ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseID)
    marker.annotation = annotation
    configure(marker, for: annotation)
    return marker
  }

  func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
    guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
    let style = routeStyles[ObjectIdentifier(line)]
    let renderer: MKOverlayPathRenderer
    if let style, let paint = style.paint {
      renderer = RouteSpanRenderer(polyline: line, paint: paint, width: style.width)
    } else {
      renderer = MKPolylineRenderer(polyline: line)
    }
    if let style { applyStyle(style, to: renderer) }
    if line === hiddenDragLine { renderer.alpha = 0 }
    renderer.lineJoin = .round
    renderer.lineCap = .round
    return renderer
  }

  private func lineStyle(_ spec: StoredRoute, pointCount: Int) -> LineStyle {
    let paint = spec.spanPaint(pointCount: pointCount)
    let dash = paint == nil ? spec.lineDash?.map { NSNumber(value: Double($0)) } : nil
    return (spec.lineColor, spec.lineWidth, dash, paint)
  }

  private func applyStyle(_ style: LineStyle, to renderer: MKOverlayPathRenderer) {
    renderer.strokeColor = style.color
    renderer.lineWidth = style.width
    renderer.lineDashPattern = style.dash
  }

  func snapshot(_ complete: @escaping (Result<UIImage, Error>) -> Void) throws {
    guard rendered, map.window?.windowScene?.activationState == .foregroundActive else { throw MapSurfaceError.notReady }
    let options = MKMapSnapshotter.Options()
    options.camera = map.camera
    options.size = map.bounds.size
    options.traitCollection = map.traitCollection
    let snapshotter = MKMapSnapshotter(options: options)
    let id = UUID()
    snapshotters[id] = snapshotter
    let points = markers.values.sorted { $0.rank < $1.rank }.compactMap { marker -> (CLLocationCoordinate2D, UIImage, CGPoint)? in
      guard marker.shown, let icon = marker.icon ?? defaultIcon else { return nil }
      return (marker.coordinate, icon, marker.anchor)
    }
    // Route lines in draw order, captured now so later route changes do not affect this snapshot.
    let routes = map.overlays(in: .aboveRoads).compactMap { overlay -> ([CLLocationCoordinate2D], LineStyle)? in
      guard let line = overlay as? MKPolyline, let style = routeStyles[ObjectIdentifier(line)] else { return nil }
      let points = UnsafeBufferPointer(start: line.points(), count: line.pointCount)
      return (points.map(\.coordinate), style)
    }
    snapshotter.start(with: .main) { [weak self] result, error in
      guard let self, self.snapshotters.removeValue(forKey: id) != nil else { return }
      if let result {
        let format = UIGraphicsImageRendererFormat()
        format.scale = result.image.scale
        let image = UIGraphicsImageRenderer(size: result.image.size, format: format).image { renderer in
          result.image.draw(at: .zero)
          let context = renderer.cgContext

          context.setLineJoin(.round)
          for (coordinates, style) in routes {
            let routePoints = coordinates.map(result.point(for:))
            context.setLineWidth(style.width)
            if let paint = style.paint {
              SpanStroke(paint, points: routePoints).draw(width: style.width, clip: nil, in: context)
              continue
            }
            context.setLineCap(.round)
            context.setStrokeColor(style.color.cgColor)
            context.setLineDash(phase: 0, lengths: style.dash?.map { CGFloat($0.doubleValue) } ?? [])
            context.addLines(between: routePoints)
            context.strokePath()
          }
          for (coordinate, icon, anchor) in points {
            let point = result.point(for: coordinate)
            let size = icon.size
            icon.draw(at: CGPoint(x: point.x - anchor.x * size.width, y: point.y - anchor.y * size.height))
          }
        }
        complete(.success(image))
      } else {
        complete(.failure(error ?? MapSurfaceError.snapshotFailed))
      }
    }
  }

  func close() {
    if closed { return }
    closed = true
    onRendered = nil
    onSDKTap = nil
    onPOITap = nil
    onCalloutClose = nil
    onMarkerImageLoaded = nil
    onCamera = nil
    map.delegate = nil
    snapshotters.values.forEach { $0.cancel() }
    snapshotters.removeAll()
    clearFeatures()
  }
}
