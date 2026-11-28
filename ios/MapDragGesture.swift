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

  private struct HoverPresentation {
    let id: String
    let point: CGPoint
    let anchor: CGPoint
    let iconWidth: CGFloat
    let overlayImage: UIImage?
  }

  private struct Drag {
    let route: MapRoute?
    let anchors: [Coordinate]
    var projectedAnchors: [CGPoint]
    /// Every draggable route under the press, nearest first, fixed for the whole drag.
    let routeIds: [String]
    var point: CGPoint
    let preview: DragPreview?
    let image: PreviewImage?
    let cord: Cord?
    var dropCandidates: [DropTargets.Candidate]? = nil
    var hoverMatch = DropTargets.Match(target: nil, markerIds: [])
    var hoverPresentation: HoverPresentation? = nil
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
  /// Connectors, hovered target highlight, the default circle, and the optional pin image.
  private let preview = CAShapeLayer()
  private let hoverHaloLayer = CALayer()
  private let hoverMarkerLayer = CALayer()
  private let dot = CAShapeLayer()
  private let pinLayer = CALayer()
  private var pinOffset = CGSize.zero
  /// Configured previews own these entries. An active drag retains its entry separately.
  private var previewImages: [MarkerImages.Key: PreviewImage] = [:]
  private var routePreviewImages: Set<MarkerImages.Key> = []
  private var routes: [MapRoute] = []
  /// Markers in input order, for drop and query hits.
  private var markers: [MapMarker] = []
  private var markerCoordinates: [String: Coordinate] = [:]
  private var dropTargetIds = Set<String>()
  /// The delegate's hit result for the current long-press recognition attempt.
  private var acceptedRouteIds: [String]?
  /// Display points added around each eligible drop-target marker's icon bounds for hover and end hit testing.
  var dropRadius: Double = 0
  private var active: Drag?
  private var cameraMoving = false
  private var pendingDraw: CADisplayLink?
  private var restoreCameraGestures: (() -> Void)?

  var pinEnabled = false {
    didSet {
      if !pinEnabled, let active, active.route == nil { cancel() }
    }
  }
  /// Styles a standalone pin drag; route drags use their route's `drag.preview`.
  var pinPreview: DragPreview? {
    didSet {
      let previous = oldValue?.image.map(MarkerImages.Key.init)
      let key = pinPreview?.image.map(MarkerImages.Key.init)
      guard previous != key else { return }
      if let previous { releaseUnusedPreviewImage(previous) }
      if let key { preparePreviewImage(key) }
    }
  }
  var onDrag: ((MapDragEvent) -> Void)?
  var onTap: ((MapTap) -> Void)?
  var onCamera: ((MapCameraPhase) -> Void)?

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
    presenter.onSDKTap = { [weak self] coordinate, markerId in
      guard let self, let presenter = self.presenter else { return }
      self.emitTap(at: presenter.project(coordinate), coordinate: coordinate, markerId: markerId)
    }
    presenter.onMarkerImageLoaded = { [weak self] id in
      guard let self, self.active != nil, self.dropTargetIds.contains(id) else { return }
      self.active?.dropCandidates = nil
      self.updateHover()
    }
    preview.fillColor = nil
    preview.lineCap = .round
    preview.lineJoin = .round
    hoverHaloLayer.isHidden = true
    hoverMarkerLayer.isHidden = true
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
    overlay.layer.addSublayer(hoverHaloLayer)
    overlay.layer.addSublayer(hoverMarkerLayer)
    overlay.layer.addSublayer(dot)
    overlay.layer.addSublayer(pinLayer)
    overlay.viewportChanged = { [weak self] in self?.viewportChanged() }
    presenter.view.addSubview(overlay)
  }

  func updateRoutes(_ routes: [MapRoute]) {
    self.routes = routes
    acceptedRouteIds = nil
    let previousImages = routePreviewImages
    routePreviewImages = Set(routes.compactMap { $0.drag?.preview?.image.map(MarkerImages.Key.init) })
    for key in previousImages where !routePreviewImages.contains(key) { releaseUnusedPreviewImage(key) }
    for key in routePreviewImages where !previousImages.contains(key) { preparePreviewImage(key) }
    if let drag = active, let route = drag.route {
      guard let updated = routes.first(where: { $0.id == route.id }),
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
    finish(.cancel, match: DropTargets.Match(target: nil, markerIds: []))
    recognizer.isEnabled = false
    recognizer.isEnabled = true
  }

  func close() {
    cancel()
    presenter?.view.removeGestureRecognizer(recognizer)
    presenter?.view.removeGestureRecognizer(tap)
    presenter?.onCamera = nil
    presenter?.onSDKTap = nil
    presenter?.onMarkerImageLoaded = nil
    overlay.viewportChanged = nil
    overlay.removeFromSuperview()
    onDrag = nil
    onTap = nil
    onCamera = nil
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
      let route = routeIds.first.flatMap { id in routes.first { $0.id == id } }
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
      let drag = Drag(
        route: route, anchors: anchors, projectedAnchors: anchors.map { presenter.project($0.location) },
        routeIds: routeIds, point: offsetPoint(finger, preview: preview), preview: preview, image: image,
        cord: route.flatMap { startCord($0, press: finger, target: offsetPoint(finger, preview: preview), presenter: presenter) }
      )
      active = drag
      style(for: drag)
      displayPin(for: drag)
      draw(drag)
      emit(drag, phase: .start)
      if active != nil { updateHover() }
    case .changed:
      guard gesture.numberOfTouches == 1 else { cancel(); return }
      guard var drag = active else { return }
      let point = offsetPoint(finger, preview: drag.preview)
      if point != drag.point {
        drag.point = point
        if let cord = drag.cord, !cord.move(to: point) { cancel(); return }
        active = drag
        updateHover()
        scheduleDraw()
      }
      if let current = active { emit(current, phase: .move) }
    case .ended:
      acceptedRouteIds = nil
      if var drag = active {
        drag.point = offsetPoint(finger, preview: drag.preview)
        let finalMatch = matchHover(&drag, presenter: presenter)
        active = drag
        finish(.end, match: finalMatch)
      }
    case .cancelled, .failed:
      acceptedRouteIds = nil
      finish(.cancel, match: DropTargets.Match(target: nil, markerIds: []))
    default:
      break
    }
  }

  private func dragRouteIds(at point: CGPoint, presenter: any MapPresenter) -> [String] {
    let draggable = routes.filter { route in
      guard let config = route.drag else { return false }
      if config.preview?.style == .peel { return true }
      return config.anchorMarkerIds?.allSatisfy { markerCoordinates[$0] != nil } ?? (config.anchors != nil)
    }
    return routeHits(routes: draggable, near: point, forDrag: true, project: presenter.project)
  }

  private func viewportChanged() {
    acceptedRouteIds = nil
    guard let presenter, var drag = active else { return }
    guard drag.cord == nil, !overlay.bounds.isEmpty else {
      cancel()
      return
    }
    drag.projectedAnchors = drag.anchors.map { presenter.project($0.location) }
    drag.dropCandidates = nil
    active = drag
    updateHover()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.frame = overlay.bounds
    CATransaction.commit()
    draw(drag)
  }

  private func offsetPoint(_ finger: CGPoint, preview: DragPreview?) -> CGPoint {
    let offset = preview?.offset
    return CGPoint(x: finger.x + CGFloat(offset?.x ?? 0), y: finger.y + CGFloat(offset?.y ?? -32))
  }

  func updateMarkers(_ markers: [MapMarker]) {
    self.markers = markers
    markerCoordinates.removeAll(keepingCapacity: true)
    dropTargetIds.removeAll(keepingCapacity: true)
    for marker in markers {
      if markerCoordinates[marker.id] == nil { markerCoordinates[marker.id] = marker.coordinate }
      if marker.dropTarget == true { dropTargetIds.insert(marker.id) }
    }
    acceptedRouteIds = nil
    if let drag = active, let route = drag.route,
       route.drag?.preview?.style != .peel, route.drag?.anchorMarkerIds != nil {
      guard let anchors = resolveAnchors(route), sameRouteGeometry(anchors, drag.anchors) else {
        cancel()
        return
      }
    }
    if active != nil {
      active?.dropCandidates = nil
      updateHover()
    }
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
      guard let coordinate = markerCoordinates[id] else { return nil }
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
    guard radius > 0, let presenter else { return [] }
    return markers.enumerated().compactMap { index, marker -> (id: String, distance: CGFloat, index: Int)? in
      let projected = presenter.project(marker.coordinate.location)
      let distance = hypot(projected.x - point.x, projected.y - point.y)
      return distance <= CGFloat(radius) ? (marker.id, distance, index) : nil
    }.sorted {
      $0.distance == $1.distance ? $0.index < $1.index : $0.distance < $1.distance
    }.map(\.id)
  }

  private func finish(_ phase: MapDragPhase, match: DropTargets.Match) {
    guard var drag = active else { return }
    active = nil
    pendingDraw?.invalidate()
    pendingDraw = nil
    clearHoverPresentation(&drag)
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
    if !routePreviewImages.contains(key), pinPreview?.image.map(MarkerImages.Key.init) != key {
      previewImages.removeValue(forKey: key)
    }
  }

  private func preparePreviewImage(_ key: MarkerImages.Key) {
    guard previewImages[key] == nil else { return }
    if let retained = active?.image, retained.key == key {
      previewImages[key] = retained
      return
    }
    let entry = PreviewImage(key: key)
    previewImages[key] = entry
    MarkerImages.shared.load(key) { [weak self, weak entry] result in
      guard let self, let entry, let image = try? result.get() else { return }
      entry.bitmap = image
      if let drag = self.active, drag.image === entry {
        self.displayPin(for: drag)
      }
    }
  }

  private func samePreview(_ a: DragPreview?, _ b: DragPreview?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?):
      return a.style == b.style &&
        a.strokeColor == b.strokeColor && a.strokeWidth == b.strokeWidth && a.dashPattern == b.dashPattern &&
        a.highlightColor == b.highlightColor &&
        a.offset?.x == b.offset?.x && a.offset?.y == b.offset?.y &&
        a.anchor?.x == b.anchor?.x && a.anchor?.y == b.anchor?.y &&
        a.image.map(MarkerImages.Key.init) == b.image.map(MarkerImages.Key.init)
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
      let path = UIBezierPath()
      for anchor in drag.projectedAnchors {
        path.move(to: anchor)
        path.addLine(to: drag.point)
      }
      preview.path = path.cgPath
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

  private func emit(_ drag: Drag, phase: MapDragPhase, match: DropTargets.Match? = nil) {
    guard let presenter, let onDrag else { return }
    let includeTarget = phase == .hover || phase == .end
    let target = includeTarget ? match?.target : nil
    let targetId = target?.id
    let targetPoint = target.map { MapPoint(x: $0.x, y: $0.y) }
    let markerIds = includeTarget ? (match?.markerIds ?? []) : []
    onDrag(MapDragEvent(
      phase: phase, coordinate: presenter.unproject(drag.point).mapCoordinate,
      point: MapPoint(x: drag.point.x, y: drag.point.y), routeId: drag.route?.id,
      routeIds: drag.routeIds, targetId: targetId, targetPoint: targetPoint, markerIds: markerIds
    ))
  }

  private func buildDropCandidates(presenter: any MapPresenter) -> [DropTargets.Candidate] {
    var candidates: [DropTargets.Candidate] = []
    candidates.reserveCapacity(markers.count)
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

  private func matchHover(_ drag: inout Drag, presenter: any MapPresenter) -> DropTargets.Match {
    let candidates: [DropTargets.Candidate]
    if let cached = drag.dropCandidates {
      candidates = cached
    } else {
      let built = buildDropCandidates(presenter: presenter)
      drag.dropCandidates = built
      candidates = built
    }
    return DropTargets.find(
      candidates: candidates,
      px: Double(drag.point.x),
      py: Double(drag.point.y),
      radius: dropRadius
    )
  }

  private func updateHover() {
    guard let presenter, var drag = active else { return }
    let match = matchHover(&drag, presenter: presenter)
    let oldMatch = drag.hoverMatch
    applyHoverPresentation(&drag, target: match.target, presenter: presenter)
    let selectionChanged = match.markerIds != oldMatch.markerIds
    drag.hoverMatch = match
    active = drag
    if selectionChanged {
      emit(drag, phase: .hover, match: match)
    }
  }

  private func applyHoverPresentation(
    _ drag: inout Drag,
    target: DropTargets.Candidate?,
    presenter: any MapPresenter
  ) {
    let previous = drag.hoverPresentation
    guard let target else {
      if previous != nil { clearHoverPresentation(&drag) }
      return
    }

    let point = CGPoint(x: target.x, y: target.y)
    let anchor = CGPoint(x: target.anchorX, y: target.anchorY)
    let iconWidth = CGFloat(target.width)
    let overlayImage = presenter.overlayMarkerImage(for: target.id)
    let next = HoverPresentation(
      id: target.id,
      point: point,
      anchor: anchor,
      iconWidth: iconWidth,
      overlayImage: overlayImage
    )

    if previous?.id != target.id {
      if let previous { presenter.restoreMarker(previous.id) }
      if overlayImage != nil { presenter.hideMarker(target.id) }
      drag.hoverPresentation = next
      updateHoverLayers(drag: drag, presentation: next, animate: true)
      return
    }

    guard let previous else { return }
    let imageChanged = overlayImage !== previous.overlayImage
    let styleChanged = imageChanged || anchor != previous.anchor || iconWidth != previous.iconWidth
    if styleChanged {
      if imageChanged {
        if overlayImage != nil {
          presenter.hideMarker(target.id)
        } else {
          presenter.restoreMarker(target.id)
        }
      }
      drag.hoverPresentation = next
      updateHoverLayers(drag: drag, presentation: next, animate: false)
    } else if point != previous.point {
      drag.hoverPresentation = next
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      hoverHaloLayer.position = point
      hoverMarkerLayer.position = point
      CATransaction.commit()
    }
  }

  private func clearHoverPresentation(_ drag: inout Drag) {
    if let previous = drag.hoverPresentation {
      drag.hoverPresentation = nil
      presenter?.restoreMarker(previous.id)
    }
    hideHoverLayers()
  }

  private func hideHoverLayers() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hoverHaloLayer.removeAllAnimations()
    hoverHaloLayer.isHidden = true
    hoverHaloLayer.contents = nil
    hoverMarkerLayer.removeAllAnimations()
    hoverMarkerLayer.isHidden = true
    hoverMarkerLayer.contents = nil
    hoverMarkerLayer.transform = CATransform3DIdentity
    CATransaction.commit()
  }

  private func updateHoverLayers(drag: Drag, presentation: HoverPresentation, animate: Bool) {
    let color = (drag.preview?.highlightColor ?? drag.preview?.strokeColor).map(parseHexColor) ?? UIColor.systemBlue
    let haloRadius = min(max(presentation.iconWidth * 0.55, 18), 36)
    let haloImage = renderHaloImage(color: color, radius: haloRadius, iconWidth: presentation.iconWidth)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hoverHaloLayer.removeAllAnimations()
    hoverHaloLayer.contents = haloImage.cgImage
    hoverHaloLayer.contentsScale = haloImage.scale
    hoverHaloLayer.bounds = CGRect(origin: .zero, size: haloImage.size)
    hoverHaloLayer.position = presentation.point
    hoverHaloLayer.isHidden = false
    hoverHaloLayer.opacity = 1
    hoverHaloLayer.transform = CATransform3DIdentity

    hoverMarkerLayer.removeAllAnimations()
    if let overlayImage = presentation.overlayImage {
      hoverMarkerLayer.contents = overlayImage.cgImage
      hoverMarkerLayer.contentsScale = overlayImage.scale
      hoverMarkerLayer.bounds = CGRect(origin: .zero, size: overlayImage.size)
      hoverMarkerLayer.anchorPoint = presentation.anchor
      hoverMarkerLayer.position = presentation.point
      hoverMarkerLayer.isHidden = false
      let lifted = CATransform3DConcat(
        CATransform3DMakeScale(1.18, 1.18, 1),
        CATransform3DMakeTranslation(0, -4.5, 0)
      )
      hoverMarkerLayer.transform = lifted
    } else {
      hoverMarkerLayer.isHidden = true
      hoverMarkerLayer.contents = nil
      hoverMarkerLayer.transform = CATransform3DIdentity
    }
    CATransaction.commit()

    if animate {
      let timing = CAMediaTimingFunction(name: .easeOut)
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.duration = 0.12
      fade.timingFunction = timing
      hoverHaloLayer.add(fade, forKey: "hoverFade")

      let haloScale = CABasicAnimation(keyPath: "transform.scale")
      haloScale.fromValue = 0.75
      haloScale.toValue = 1
      haloScale.duration = 0.12
      haloScale.timingFunction = timing
      hoverHaloLayer.add(haloScale, forKey: "hoverScale")

      if presentation.overlayImage != nil {
        let liftAnim = CABasicAnimation(keyPath: "transform")
        liftAnim.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        liftAnim.toValue = NSValue(caTransform3D: hoverMarkerLayer.transform)
        liftAnim.duration = 0.12
        liftAnim.timingFunction = timing
        hoverMarkerLayer.add(liftAnim, forKey: "hoverLift")
      }
    }
  }

  private func renderHaloImage(color: UIColor, radius: CGFloat, iconWidth: CGFloat) -> UIImage {
    let diameter = ceil(radius * 2)
    let size = CGSize(width: diameter, height: diameter)
    let center = CGPoint(x: diameter / 2, y: diameter / 2)
    var baseAlpha: CGFloat = 1
    color.getRed(nil, green: nil, blue: nil, alpha: &baseAlpha)
    return UIGraphicsImageRenderer(size: size).image { renderer in
      let ctx = renderer.cgContext
      if baseAlpha > 0 {
        let colors = [
          color.withAlphaComponent(0.34 * baseAlpha).cgColor,
          color.withAlphaComponent(0.14 * baseAlpha).cgColor,
          color.withAlphaComponent(0).cgColor,
        ] as CFArray
        let locations: [CGFloat] = [0, 0.55, 1]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
          ctx.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
          )
        }
      }
      let shadowRx = min(max(iconWidth * 0.28, 7), 14)
      let shadowRy = shadowRx * 0.42
      ctx.setFillColor(UIColor.black.withAlphaComponent(0.19).cgColor)
      ctx.fillEllipse(in: CGRect(
        x: center.x - shadowRx,
        y: center.y - shadowRy,
        width: shadowRx * 2,
        height: shadowRy * 2
      ))
    }
  }

}

private func routeHits(
  routes: [MapRoute],
  near tap: CGPoint,
  forDrag: Bool = false,
  minRadius: CGFloat = 0,
  project: (CLLocationCoordinate2D) -> CGPoint
) -> [String] {
  var hits: [(id: String, index: Int, distance: CGFloat)] = []
  for (index, route) in routes.enumerated() {
    if forDrag && route.drag == nil { continue }
    // The larger of `minRadius` and the route's slop: `hitSlop`, or 20 points for drags.
    let radius = max(route.hitSlop.map { CGFloat($0) } ?? (forDrag ? 20 : 0), minRadius)
    guard radius > 0 else { continue }
    let points = route.coordinates.map { project($0.location) }
    var nearest = CGFloat.infinity
    for (a, b) in zip(points, points.dropFirst()) {
      let dx = b.x - a.x
      let dy = b.y - a.y
      let lengthSquared = dx * dx + dy * dy
      let projection = lengthSquared == 0
        ? 0 : ((tap.x - a.x) * dx + (tap.y - a.y) * dy) / lengthSquared
      let t = min(1, max(0, projection))
      nearest = min(nearest, hypot(tap.x - (a.x + t * dx), tap.y - (a.y + t * dy)))
    }
    if nearest <= radius { hits.append((route.id, index, nearest)) }
  }
  return hits.sorted {
    $0.distance == $1.distance ? $0.index < $1.index : $0.distance < $1.distance
  }.map(\.id)
}
