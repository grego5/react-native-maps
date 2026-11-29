import CoreLocation
import UIKit

final class MapDragGesture: NSObject, UIGestureRecognizerDelegate {
  private final class PreviewImage {
    let key: MarkerImages.Key
    var bitmap: UIImage?

    init(key: MarkerImages.Key) {
      self.key = key
    }
  }

  private final class Drag {
    let route: MapRoute?
    let anchors: [Coordinate]
    var projectedAnchors: [CGPoint]
    /// Every draggable route under the press, nearest first, fixed for the whole drag.
    let routeIds: [String]
    var point: CGPoint
    let preview: DragPreview?
    let image: PreviewImage?
    let hoverImage: PreviewImage?
    let cord: Cord?
    var currentCoordinate: Coordinate?
    var dropCandidates: [DropTargets.Candidate]? = nil
    var publishedHoverMarkerIds: [String] = []
    var hoveredMarkerIds = Set<String>()

    init(
      route: MapRoute?,
      anchors: [Coordinate],
      projectedAnchors: [CGPoint],
      routeIds: [String],
      point: CGPoint,
      preview: DragPreview?,
      image: PreviewImage?,
      hoverImage: PreviewImage?,
      cord: Cord?
    ) {
      self.route = route
      self.anchors = anchors
      self.projectedAnchors = projectedAnchors
      self.routeIds = routeIds
      self.point = point
      self.preview = preview
      self.image = image
      self.hoverImage = hoverImage
      self.cord = cord
    }
  }

  private final class Cord {
    let bridge: PeelDragBridge
    let points: [CGPoint]
    var hidden = false

    init(bridge: PeelDragBridge, points: [CGPoint]) {
      self.bridge = bridge
      self.points = points
    }

    func move(to point: CGPoint) -> Bool {
      bridge.step(targetX: Float(point.x), targetY: Float(point.y))
    }
  }

  private final class PreviewOverlay: UIView {
    var viewportChanged: (() -> Void)?
    private var previousBounds = CGRect.null

    override func layoutSubviews() {
      super.layoutSubviews()
      guard bounds != previousBounds else { return }
      previousBounds = bounds
      viewportChanged?()
    }
  }

  private weak var presenter: (any MapPresenter)?
  private let recognizer = UILongPressGestureRecognizer()
  private let tap = UITapGestureRecognizer()
  private let overlay = PreviewOverlay()
  /// Connectors, the default circle, and the optional pin image.
  private let preview = CAShapeLayer()
  private let dot = CAShapeLayer()
  private let pinLayer = CALayer()
  private var pinOffset = CGSize.zero
  /// Configured previews own these entries. An active drag retains its entry separately.
  private var previewImages: [MarkerImages.Key: PreviewImage] = [:]
  private var routePreviewImages: Set<MarkerImages.Key> = []
  private var routes: [MapRoute] = []
  private var routesById: [String: MapRoute] = [:]
  /// Markers in input order, for drop and query hits.
  private var markers: [MapMarker] = []
  private var markersById: [String: MapMarker] = [:]
  /// The delegate's hit result for the current long-press recognition attempt.
  private var acceptedRouteIds: [String]?
  /// Display points added around each eligible drop-target marker's icon bounds for hover and end hit testing.
  var dropRadius: Double = 0
  private var active: Drag?
  private var cameraMoving = false
  private var pendingDraw: CADisplayLink?
  private var pendingRest: DispatchWorkItem?
  private var restoreCameraGestures: (() -> Void)?

  var pinEnabled = false {
    didSet {
      if !pinEnabled, let active, active.route == nil { cancel() }
    }
  }
  /// Styles a standalone pin drag; route drags use their route's `drag.preview`.
  var pinPreview: DragPreview? {
    didSet {
      let prevImage = oldValue?.image.map(MarkerImages.Key.init)
      let prevHover = oldValue?.hoverImage.map(MarkerImages.Key.init)
      let nextImage = pinPreview?.image.map(MarkerImages.Key.init)
      let nextHover = pinPreview?.hoverImage.map(MarkerImages.Key.init)
      guard prevImage != nextImage || prevHover != nextHover else { return }
      if let prevImage, prevImage != nextImage, prevImage != nextHover { releaseUnusedPreviewImage(prevImage) }
      if let prevHover, prevHover != nextImage, prevHover != nextHover, prevHover != prevImage {
        releaseUnusedPreviewImage(prevHover)
      }
      if let nextImage { preparePreviewImage(nextImage) }
      if let nextHover, nextHover != nextImage { preparePreviewImage(nextHover) }
    }
  }
  var onDrag: ((MapDragEvent) -> Void)?
  var dragRestMs: Double = 0 {
    didSet {
      if dragRestMs <= 0 { cancelRest() }
    }
  }
  var onTap: ((MapTap) -> Void)?
  var onCamera: ((MapCameraPhase) -> Void)?
  var onViewportChanged: (() -> Void)?

  init(presenter: any MapPresenter) {
    self.presenter = presenter
    super.init()
    recognizer.minimumPressDuration = 0.4
    recognizer.allowableMovement = 10
    recognizer.cancelsTouchesInView = true
    recognizer.addTarget(self, action: #selector(handle(_:)))
    recognizer.delegate = self
    presenter.view.addGestureRecognizer(recognizer)
    if presenter.needsMapTapRecognizer {
      tap.cancelsTouchesInView = false
      tap.addTarget(self, action: #selector(handleTap(_:)))
      tap.delegate = self
      tap.require(toFail: recognizer)
      presenter.view.addGestureRecognizer(tap)
    }
    presenter.onCamera = { [weak self] phase in self?.cameraDidMove(phase) }
    presenter.onSDKTap = { [weak self] coordinate, pointCoordinate, markerId in
      guard let self, let presenter = self.presenter else { return }
      self.emitTap(at: presenter.project(pointCoordinate), coordinate: coordinate, markerId: markerId)
    }
    preview.fillColor = nil
    preview.lineCap = .round
    preview.lineJoin = .round
    dot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
    dot.path = UIBezierPath(ovalIn: dot.bounds).cgPath
    dot.isHidden = true
    pinLayer.isHidden = true
    overlay.frame = presenter.view.bounds
    overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    overlay.isUserInteractionEnabled = false
    overlay.clipsToBounds = true
    overlay.layer.zPosition = 1
    overlay.layer.addSublayer(preview)
    overlay.layer.addSublayer(dot)
    overlay.layer.addSublayer(pinLayer)
    overlay.viewportChanged = { [weak self] in self?.onViewportChanged?() }
    presenter.view.addSubview(overlay)
  }

  func commitFeatures(
    markers: [MapMarker]? = nil,
    routes: [MapRoute]? = nil,
    geometryChanged: Bool = false,
    radiusChanged: Bool = false
  ) {
    if let markers {
      self.markers = markers
      markersById.removeAll(keepingCapacity: true)
      for marker in markers {
        if markersById[marker.id] == nil { markersById[marker.id] = marker }
      }
      acceptedRouteIds = nil
    }

    if let routes {
      self.routes = routes
      routesById.removeAll(keepingCapacity: true)
      for route in routes { routesById[route.id] = route }
      acceptedRouteIds = nil
      let previousImages = routePreviewImages
      var nextImages: Set<MarkerImages.Key> = []
      for route in routes {
        if let image = route.drag?.preview?.image { nextImages.insert(MarkerImages.Key(image)) }
        if let hoverImage = route.drag?.preview?.hoverImage { nextImages.insert(MarkerImages.Key(hoverImage)) }
      }
      routePreviewImages = nextImages
      for key in previousImages where !routePreviewImages.contains(key) { releaseUnusedPreviewImage(key) }
      for key in routePreviewImages where !previousImages.contains(key) { preparePreviewImage(key) }
    }

    guard let drag = active else { return }
    if let route = drag.route {
      guard let updated = routesById[route.id],
            updated.drag?.anchorMarkerIds == route.drag?.anchorMarkerIds,
            sameRouteGeometry(updated.coordinates, route.coordinates),
            updated.strokeWidth == route.strokeWidth, updated.strokeColor == route.strokeColor,
            updated.zIndex == route.zIndex, updated.dashPattern == route.dashPattern,
            samePreview(updated.drag?.preview, route.drag?.preview),
            let anchors = resolveAnchors(updated), sameRouteGeometry(anchors, drag.anchors) else {
        cancel()
        return
      }
    }

    let invalidateCandidates = markers != nil || geometryChanged
    if invalidateCandidates { drag.dropCandidates = nil }
    if invalidateCandidates || radiusChanged {
      updateHover()
    }
  }

  /// SDKs can report several starts during one animation; forward one `.start` per `.idle`.
  private func cameraDidMove(_ phase: MapCameraPhase) {
    let moving = phase == .start
    if moving { cancel() }
    guard cameraMoving != moving else { return }
    cameraMoving = moving
    onCamera?(phase)
  }

  func cancel() {
    acceptedRouteIds = nil
    finish(.cancel, match: DropTargets.emptyMatch)
    recognizer.isEnabled = false
    recognizer.isEnabled = true
  }

  func close() {
    cancel()
    presenter?.view.removeGestureRecognizer(recognizer)
    presenter?.view.removeGestureRecognizer(tap)
    presenter?.onCamera = nil
    presenter?.onSDKTap = nil
    overlay.viewportChanged = nil
    overlay.removeFromSuperview()
    onDrag = nil
    onTap = nil
    onCamera = nil
    onViewportChanged = nil
  }

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    if gestureRecognizer === tap { return active == nil }
    acceptedRouteIds = nil
    guard let presenter, !cameraMoving else { return false }
    if pinEnabled { return true }
    let routeIds = dragRouteIds(at: gestureRecognizer.location(in: presenter.view), presenter: presenter)
    guard !routeIds.isEmpty else { return false }
    acceptedRouteIds = routeIds
    return true
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    (gestureRecognizer === tap || otherGestureRecognizer === tap)
      && gestureRecognizer !== recognizer && otherGestureRecognizer !== recognizer
  }

  var isActive: Bool { active != nil }

  @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
    guard let presenter else { return }
    let point = gesture.location(in: presenter.view)
    let marker = presenter.marker(at: point)
    if let id = marker?.id {
      presenter.toggleCalloutIfOpen(id)
    }
    // MapKit selects a point of interest during the same touch; wait one main-queue turn so a
    // POI selection can claim the tap instead of it also becoming a map tap.
    DispatchQueue.main.async { [weak self, weak presenter] in
      guard let self, let presenter, self.presenter === presenter, !presenter.consumePOITap() else { return }
      self.emitTap(at: point, coordinate: marker?.coordinate ?? presenter.unproject(point), markerId: marker?.id)
    }
  }

  private func emitTap(at point: CGPoint, coordinate: CLLocationCoordinate2D, markerId: String?) {
    guard active == nil, let onTap, let presenter else { return }
    let ids = markerId == nil ? routeHits(routes: routes, near: point, project: presenter.project) : []
    onTap(MapTap(
      coordinate: coordinate.mapCoordinate,
      point: MapPoint(x: point.x, y: point.y),
      markerId: markerId,
      routeIds: ids
    ))
  }

  @objc private func handle(_ gesture: UILongPressGestureRecognizer) {
    guard let presenter else { return }
    let finger = gesture.location(in: presenter.view)
    switch gesture.state {
    case .began:
      let accepted = acceptedRouteIds
      acceptedRouteIds = nil
      guard gesture.numberOfTouches == 1, !cameraMoving else { return }
      let routeIds = accepted ?? dragRouteIds(at: finger, presenter: presenter)
      let route = routeIds.first.flatMap { routesById[$0] }
      guard route != nil || pinEnabled else { return }
      let anchors = route.flatMap(resolveAnchors) ?? []
      let preview = route != nil ? route?.drag?.preview : pinPreview
      let restore = presenter.suspendCameraGestures()
      guard recognizer.state == .began, !cameraMoving else {
        restore()
        return
      }
      restoreCameraGestures = restore
      let image = preview?.image.flatMap { previewImages[MarkerImages.Key($0)] }
      let hoverImage = preview?.hoverImage.flatMap { previewImages[MarkerImages.Key($0)] }
      let point = offsetPoint(finger, preview: preview)
      let drag = Drag(
        route: route, anchors: anchors, projectedAnchors: anchors.map { presenter.project($0.location) },
        routeIds: routeIds, point: point, preview: preview, image: image, hoverImage: hoverImage,
        cord: route.flatMap { startCord($0, press: finger, target: point, presenter: presenter) }
      )
      active = drag
      style(for: drag)
      displayPin(for: drag)
      draw(drag)
      let startCoordinate = onDrag != nil ? presenter.unproject(point).mapCoordinate : nil
      drag.currentCoordinate = startCoordinate
      emit(drag, phase: .start, coordinate: startCoordinate)
      if active === drag {
        updateHover(coordinate: startCoordinate)
        if active === drag { scheduleRest(drag) }
      }
    case .changed:
      guard gesture.numberOfTouches == 1 else { cancel(); return }
      guard let drag = active else { return }
      let point = offsetPoint(finger, preview: drag.preview)
      if point != drag.point {
        drag.point = point
        drag.currentCoordinate = nil
        if let cord = drag.cord, !cord.move(to: point) { cancel(); return }
        updateHover()
        scheduleRest(drag)
        scheduleDraw()
      }
    case .ended:
      acceptedRouteIds = nil
      if let drag = active {
        drag.point = offsetPoint(finger, preview: drag.preview)
        drag.dropCandidates = nil
        let finalMatch = matchHover(drag, presenter: presenter)
        finish(.end, match: finalMatch)
      }
    case .cancelled, .failed:
      acceptedRouteIds = nil
      finish(.cancel, match: DropTargets.emptyMatch)
    default:
      break
    }
  }

  private func dragRouteIds(at point: CGPoint, presenter: any MapPresenter) -> [String] {
    routeHits(routes: routes, near: point, forDrag: true, project: presenter.project) { route in
      guard let config = route.drag else { return false }
      if config.preview?.style == .peel { return true }
      return config.anchorMarkerIds?.allSatisfy { self.markersById[$0] != nil } ?? (config.anchors != nil)
    }
  }

  func geometryChanged(viewportChanged: Bool = false) {
    guard let presenter, let drag = active else { return }
    if viewportChanged {
      if drag.cord != nil || overlay.bounds.isEmpty {
        cancel()
        return
      }
      drag.projectedAnchors = drag.anchors.map { presenter.project($0.location) }
      drag.currentCoordinate = nil
    }
    drag.dropCandidates = nil
    updateHover()
    if viewportChanged, active === drag {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      preview.frame = overlay.bounds
      CATransaction.commit()
      draw(drag)
    }
  }

  func dropRadiusChanged() {
    guard active != nil else { return }
    updateHover()
  }

  private func offsetPoint(_ finger: CGPoint, preview: DragPreview?) -> CGPoint {
    let offset = preview?.offset
    return CGPoint(x: finger.x + CGFloat(offset?.x ?? 0), y: finger.y + CGFloat(offset?.y ?? -32))
  }

  /// A route with marker anchors can drag once every connected marker is present.
  private func resolveAnchors(_ route: MapRoute) -> [Coordinate]? {
    guard let config = route.drag else { return nil }
    if config.preview?.style == .peel {
      guard let first = route.coordinates.first, let last = route.coordinates.last else { return nil }
      return [first, last]
    }
    guard let ids = config.anchorMarkerIds else { return config.anchors }
    var anchors: [Coordinate] = []
    anchors.reserveCapacity(ids.count)
    for id in ids {
      guard let coordinate = markersById[id]?.coordinate else { return nil }
      anchors.append(coordinate)
    }
    return anchors
  }

  /// Markers and routes near `point` in display points, nearest first.
  func queryFeatures(_ point: CGPoint, radius: Double) throws -> MapFeatureHits {
    guard radius.isFinite, radius >= 0 else {
      throw MapSurfaceError.invalidArgument("Radius must be finite and nonnegative")
    }
    guard let presenter else { throw MapSurfaceError.detached }
    return MapFeatureHits(
      markerIds: markersNear(point, radius: radius),
      routeIds: routeHits(routes: routes, near: point, minRadius: CGFloat(radius), project: presenter.project)
    )
  }

  /// Markers whose coordinate projects within `radius` points of `point`, nearest first, then input order.
  private func markersNear(_ point: CGPoint, radius: Double) -> [String] {
    guard radius > 0, !markers.isEmpty, let presenter else { return [] }
    let limit = CGFloat(radius)
    let limitSq = limit * limit
    var first: (id: String, distanceSq: CGFloat, index: Int)?
    var hits: [(id: String, distanceSq: CGFloat, index: Int)]?
    for (index, marker) in markers.enumerated() {
      let projected = presenter.project(marker.coordinate.location)
      let dx = projected.x - point.x
      let dy = projected.y - point.y
      let distSq = dx * dx + dy * dy
      if distSq <= limitSq {
        if let existing = first {
          if hits == nil { hits = [existing] }
          hits?.append((marker.id, distSq, index))
        } else {
          first = (marker.id, distSq, index)
        }
      }
    }
    guard let single = first else { return [] }
    guard var multi = hits else { return [single.id] }
    multi.sort { $0.distanceSq == $1.distanceSq ? $0.index < $1.index : $0.distanceSq < $1.distanceSq }
    return multi.map(\.id)
  }

  private func scheduleRest(_ drag: Drag) {
    cancelRest()
    guard dragRestMs > 0, onDrag != nil, active === drag else { return }
    let item = DispatchWorkItem { [weak self, weak drag] in
      guard let self, let drag, self.active === drag, let presenter = self.presenter, self.onDrag != nil else { return }
      self.pendingRest = nil
      let coordinate = drag.currentCoordinate ?? presenter.unproject(drag.point).mapCoordinate
      drag.currentCoordinate = coordinate
      self.emit(drag, phase: .rest, coordinate: coordinate)
    }
    pendingRest = item
    DispatchQueue.main.asyncAfter(deadline: .now() + dragRestMs / 1000, execute: item)
  }

  private func cancelRest() {
    pendingRest?.cancel()
    pendingRest = nil
  }

  private func finish(_ phase: MapDragPhase, match: DropTargets.Match) {
    cancelRest()
    guard let drag = active else { return }
    active = nil
    pendingDraw?.invalidate()
    pendingDraw = nil
    if !drag.hoveredMarkerIds.isEmpty {
      drag.hoveredMarkerIds.removeAll()
      presenter?.setHoverTargets([], fallbackImage: nil, fallbackAnchor: nil)
    }
    if drag.cord != nil, let route = drag.route { presenter?.restoreDraggedRoute(route.id) }
    let restore = restoreCameraGestures
    restoreCameraGestures = nil
    restore?()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.path = nil
    dot.isHidden = true
    pinLayer.isHidden = true
    pinLayer.contents = nil
    CATransaction.commit()
    emit(drag, phase: phase, match: match)
  }

  private func releaseUnusedPreviewImage(_ key: MarkerImages.Key) {
    if !routePreviewImages.contains(key),
       pinPreview?.image.map(MarkerImages.Key.init) != key,
       pinPreview?.hoverImage.map(MarkerImages.Key.init) != key {
      previewImages.removeValue(forKey: key)
    }
  }

  private func preparePreviewImage(_ key: MarkerImages.Key) {
    guard previewImages[key] == nil else { return }
    if let retained = active?.image, retained.key == key {
      previewImages[key] = retained
      return
    }
    if let retained = active?.hoverImage, retained.key == key {
      previewImages[key] = retained
      return
    }
    let entry = PreviewImage(key: key)
    previewImages[key] = entry
    MarkerImages.shared.load(key) { [weak self, weak entry] result in
      guard let self, let entry, let image = try? result.get() else { return }
      entry.bitmap = image
      if let drag = self.active {
        if drag.image === entry {
          self.displayPin(for: drag)
        }
        if drag.hoverImage === entry, !drag.hoveredMarkerIds.isEmpty {
          self.presenter?.setHoverTargets(
            drag.hoveredMarkerIds,
            fallbackImage: image,
            fallbackAnchor: drag.preview?.hoverAnchorPoint
          )
        }
      }
    }
  }

  private func samePreview(_ a: DragPreview?, _ b: DragPreview?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?):
      return a.style == b.style &&
        a.strokeColor == b.strokeColor && a.strokeWidth == b.strokeWidth && a.dashPattern == b.dashPattern &&
        a.offset?.x == b.offset?.x && a.offset?.y == b.offset?.y &&
        a.anchor?.x == b.anchor?.x && a.anchor?.y == b.anchor?.y &&
        a.hoverAnchor?.x == b.hoverAnchor?.x && a.hoverAnchor?.y == b.hoverAnchor?.y &&
        a.image.map(MarkerImages.Key.init) == b.image.map(MarkerImages.Key.init) &&
        a.hoverImage.map(MarkerImages.Key.init) == b.hoverImage.map(MarkerImages.Key.init)
    default: return false
    }
  }

  private func scheduleDraw() {
    guard pendingDraw == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(drawOnDisplay(_:)))
    pendingDraw = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func drawOnDisplay(_ link: CADisplayLink) {
    link.invalidate()
    pendingDraw = nil
    if let drag = active { draw(drag) }
  }

  private func startCord(_ route: MapRoute, press: CGPoint, target: CGPoint, presenter: any MapPresenter) -> Cord? {
    guard let preview = route.drag?.preview, preview.style == .peel,
          presenter.flatNorthUp, route.dashPattern == nil, route.lineColor.cgColor.alpha == 1 else { return nil }
    let points = route.coordinates.map { presenter.project($0.location) }
    guard !points.isEmpty else { return nil }
    guard let bridge = PeelDragBridge(
      route: points.flatMap { [Float($0.x), Float($0.y)] },
      pressX: Float(press.x), pressY: Float(press.y),
      targetX: Float(target.x), targetY: Float(target.y)
    ) else { return nil }
    return Cord(bridge: bridge, points: points)
  }

  private func style(for drag: Drag) {
    let preview = drag.preview
    let color = preview?.strokeColor.map(parseHexColor) ?? UIColor.systemBlue
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    self.preview.frame = overlay.bounds
    self.preview.strokeColor = (drag.cord != nil ? drag.route?.lineColor ?? color : color).cgColor
    self.preview.lineWidth = drag.cord != nil ? drag.route?.lineWidth ?? 4 : CGFloat(preview?.strokeWidth ?? 3)
    self.preview.lineCap = .round
    self.preview.lineDashPattern = drag.cord == nil ? preview?.dashPattern?.map { NSNumber(value: $0) } : nil
    dot.fillColor = color.cgColor
    CATransaction.commit()
  }

  private func draw(_ drag: Drag) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let cord = drag.cord, let route = drag.route, let presenter {
      let output = cord.bridge.output
      func point(_ index: Int) -> CGPoint {
        CGPoint(x: CGFloat(output.load(fromByteOffset: index * 4, as: Float.self)),
                y: CGFloat(output.load(fromByteOffset: (index + 1) * 4, as: Float.self)))
      }
      let count = Int(output.load(as: UInt32.self))
      let path = CGMutablePath()
      let leftCount = min(Int(output.load(fromByteOffset: 4, as: UInt32.self)), cord.points.count)
      let rightStart = min(Int(output.load(fromByteOffset: 8, as: UInt32.self)), cord.points.count)
      let start = point(5)
      if leftCount > 0 {
        path.move(to: cord.points[0])
        for index in 1..<leftCount { path.addLine(to: cord.points[index]) }
        path.addLine(to: start)
      } else {
        path.move(to: start)
      }
      for index in 0..<count {
        let i = 7 + index * 6
        path.addCurve(to: point(i + 4), control1: point(i), control2: point(i + 2))
      }
      for index in rightStart..<cord.points.count {
        path.addLine(to: cord.points[index])
      }
      preview.path = path
      if !cord.hidden {
        cord.hidden = true
        presenter.hideDraggedRoute(route.id)
      }
    } else if !drag.projectedAnchors.isEmpty {
      let path = CGMutablePath()
      for anchor in drag.projectedAnchors {
        path.move(to: anchor)
        path.addLine(to: drag.point)
      }
      preview.path = path
    }
    positionPin(at: drag.point)
    CATransaction.commit()
  }

  private func displayPin(for drag: Drag) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let image = drag.image?.bitmap {
      let anchor = drag.preview?.anchor
      let size = image.size
      pinOffset = CGSize(
        width: (0.5 - CGFloat(anchor?.x ?? 0.5)) * size.width,
        height: (0.5 - CGFloat(anchor?.y ?? 1)) * size.height
      )
      pinLayer.contents = image.cgImage
      pinLayer.contentsScale = image.scale
      pinLayer.bounds = CGRect(origin: .zero, size: size)
      pinLayer.isHidden = false
      dot.isHidden = true
    } else {
      pinLayer.isHidden = true
      dot.isHidden = false
    }
    positionPin(at: drag.point)
    CATransaction.commit()
  }

  private func positionPin(at point: CGPoint) {
    if pinLayer.isHidden {
      dot.position = point
    } else {
      pinLayer.position = CGPoint(x: point.x + pinOffset.width, y: point.y + pinOffset.height)
    }
  }

  private func emit(
    _ drag: Drag,
    phase: MapDragPhase,
    match: DropTargets.Match? = nil,
    coordinate: Coordinate? = nil
  ) {
    guard let presenter, let onDrag else { return }
    let resolvedCoordinate = coordinate ?? presenter.unproject(drag.point).mapCoordinate
    let includeTarget = phase == .hover || phase == .end
    let target = includeTarget ? match?.target : nil
    let targetId = target?.id
    let targetPoint = target.map { MapPoint(x: $0.x, y: $0.y) }
    let markerIds = includeTarget ? (match?.markerIds ?? []) : []
    onDrag(MapDragEvent(
      phase: phase, coordinate: resolvedCoordinate,
      point: MapPoint(x: drag.point.x, y: drag.point.y), routeId: drag.route?.id,
      routeIds: drag.routeIds, targetId: targetId, targetPoint: targetPoint, markerIds: markerIds
    ))
  }

  private func buildDropCandidates(presenter: any MapPresenter) -> [DropTargets.Candidate] {
    var candidates: [DropTargets.Candidate] = []
    for (index, marker) in markers.enumerated() where marker.dropTarget == true {
      let projected = presenter.project(marker.coordinate.location)
      let size = presenter.markerIconSize(for: marker.id)
      let width = size.map { Double($0.width) } ?? DropTargets.defaultPinWidth
      let height = size.map { Double($0.height) } ?? DropTargets.defaultPinHeight
      let anchor = marker.anchorPoint
      candidates.append(DropTargets.Candidate(
        id: marker.id,
        x: Double(projected.x),
        y: Double(projected.y),
        width: width,
        height: height,
        anchorX: Double(anchor.x),
        anchorY: Double(anchor.y),
        zIndex: marker.zIndex ?? 0,
        index: index
      ))
    }
    return candidates
  }

  private func matchHover(_ drag: Drag, presenter: any MapPresenter) -> DropTargets.Match {
    let candidates: [DropTargets.Candidate]
    if let cached = drag.dropCandidates {
      candidates = cached
    } else {
      let resolved = buildDropCandidates(presenter: presenter)
      drag.dropCandidates = resolved
      candidates = resolved
    }
    return DropTargets.find(
      candidates: candidates,
      px: Double(drag.point.x),
      py: Double(drag.point.y),
      radius: dropRadius
    )
  }

  private func updateHover(coordinate: Coordinate? = nil) {
    guard let presenter, let drag = active else { return }
    let match = matchHover(drag, presenter: presenter)
    let sameHoverSet = drag.hoveredMarkerIds.count == match.markerIds.count &&
      match.markerIds.allSatisfy { drag.hoveredMarkerIds.contains($0) }
    if !sameHoverSet {
      let nextIds = Set(match.markerIds)
      drag.hoveredMarkerIds = nextIds
      presenter.setHoverTargets(
        nextIds,
        fallbackImage: drag.hoverImage?.bitmap,
        fallbackAnchor: drag.preview?.hoverAnchorPoint
      )
    }
    if match.markerIds != drag.publishedHoverMarkerIds {
      drag.publishedHoverMarkerIds = match.markerIds
      emit(drag, phase: .hover, match: match, coordinate: coordinate)
    }
  }

}

private func routeHits(
  routes: [MapRoute],
  near tap: CGPoint,
  forDrag: Bool = false,
  minRadius: CGFloat = 0,
  project: (CLLocationCoordinate2D) -> CGPoint,
  predicate: ((MapRoute) -> Bool)? = nil
) -> [String] {
  var first: (id: String, index: Int, distanceSq: CGFloat)?
  var hits: [(id: String, index: Int, distanceSq: CGFloat)]?
  for (index, route) in routes.enumerated() {
    if forDrag && route.drag == nil { continue }
    if let predicate, !predicate(route) { continue }
    // The larger of `minRadius` and the route's slop: `hitSlop`, or 20 points for drags.
    let radius = max(route.hitSlop.map { CGFloat($0) } ?? (forDrag ? 20 : 0), minRadius)
    guard radius > 0, let firstCoord = route.coordinates.first else { continue }
    let radiusSq = radius * radius
    var prev = project(firstCoord.location)
    var nearestSq = CGFloat.infinity
    if route.coordinates.count < 2 {
      let dx = tap.x - prev.x
      let dy = tap.y - prev.y
      nearestSq = dx * dx + dy * dy
    } else {
      for coord in route.coordinates.dropFirst() {
        let cur = project(coord.location)
        let dx = cur.x - prev.x
        let dy = cur.y - prev.y
        let lengthSquared = dx * dx + dy * dy
        let projection = lengthSquared == 0
          ? 0 : ((tap.x - prev.x) * dx + (tap.y - prev.y) * dy) / lengthSquared
        let t = min(1, max(0, projection))
        let px = tap.x - (prev.x + t * dx)
        let py = tap.y - (prev.y + t * dy)
        let distSq = px * px + py * py
        if distSq < nearestSq { nearestSq = distSq }
        prev = cur
      }
    }
    if nearestSq <= radiusSq {
      if let existing = first {
        if hits == nil { hits = [existing] }
        hits?.append((route.id, index, nearestSq))
      } else {
        first = (route.id, index, nearestSq)
      }
    }
  }
  guard let single = first else { return [] }
  guard var multi = hits else { return [single.id] }
  multi.sort {
    $0.distanceSq == $1.distanceSq ? $0.index < $1.index : $0.distanceSq < $1.distanceSq
  }
  return multi.map(\.id)
}
