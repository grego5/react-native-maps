import CoreLocation
import NitroModules
import UIKit

final class HybridMapSurface: HybridMapSurfaceSpec {
  private final class Host: UIView {
    var windowChanged: (() -> Void)?
    var layoutChanged: (() -> Void)?

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutChanged?()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      windowChanged?()
    }
  }

  private final class DisplayFrameRelay: NSObject {
    weak var owner: HybridMapSurface?

    init(_ owner: HybridMapSurface) {
      self.owner = owner
    }

    @objc func tickRefresh(_ link: CADisplayLink) {
      owner?.handleScheduledMarkerRefresh(link)
    }

    @objc func tickLayout(_ link: CADisplayLink) {
      owner?.stepMarkerLayoutAnimation(link)
    }
  }

  private final class LayoutState {
    var baseCoordinate: Coordinate
    var anchor: CGPoint
    var zIndex: Double
    var inputIndex: Int
    var imageKey: MarkerImages.Key?
    var dropTarget: Bool
    var currentDx: Double = 0
    var currentDy: Double = 0
    var startDx: Double = 0
    var startDy: Double = 0
    var targetDx: Double = 0
    var targetDy: Double = 0
    var animStartTime: CFTimeInterval = 0
    var animating = false

    init(
      baseCoordinate: Coordinate,
      anchor: CGPoint,
      zIndex: Double,
      inputIndex: Int,
      imageKey: MarkerImages.Key?,
      dropTarget: Bool
    ) {
      self.baseCoordinate = baseCoordinate
      self.anchor = anchor
      self.zIndex = zIndex
      self.inputIndex = inputIndex
      self.imageKey = imageKey
      self.dropTarget = dropTarget
    }
  }

  private static let layoutAnimDuration: CFTimeInterval = 0.18

  private let host = Host()
  private var presenter: (any MapPresenter)?
  private var drag: MapDragGesture?
  private var currentProvider: MapProvider?
  private var optionsDirty = true
  private var markersDirty = true
  private var routesDirty = true
  private var layoutDirty = false
  private var pendingMarkerRefresh: CADisplayLink?
  private var layoutAnimLink: CADisplayLink?
  private var layoutStates: [String: LayoutState] = [:]
  private var lastLayoutZoom: Double = .nan
  private var hasFeatures = false
  /// The initial camera read at presenter creation, until the first nonempty layout applies it.
  private var pendingInitialCamera: InitialCameraRequest?
  private var signalledReady = false
  private var rendered = false
  private var signalledRendered = false
  private var dropped = false
  private var pendingSnapshots: [UUID: Promise<String>] = [:]

  var markers: [MapMarker] = [] {
    didSet { markersDirty = true }
  }
  var routes: [MapRoute] = [] {
    didSet { routesDirty = true }
  }
  var provider: MapProvider = .apple
  var options: MapOptions? {
    didSet { optionsDirty = true }
  }
  var initialCamera: InitialCamera?
  var initialFit: InitialFit?
  var onCameraMove: ((MapCameraEvent) -> Void)?
  var onReady: (() -> Void)?
  var onRendered: (() -> Void)?
  var onTap: ((MapTap) -> Void)?
  var onPoiTap: ((MapPoiTap) -> Void)?
  var onCalloutClose: ((String) -> Void)?
  var pinDragEnabled: Bool?
  var pinDragPreview: DragPreview?
  var dropRadius: Double?
  var dragRestMs: Double?
  var clusterMarkers: Bool? {
    didSet {
      if clusterMarkers != oldValue { layoutDirty = true }
    }
  }
  var onDrag: ((MapDragEvent) -> Void)? {
    didSet { drag?.onDrag = onDrag }
  }
  var view: UIView { host }

  override init() {
    super.init()
    host.windowChanged = { [weak self] in self?.updatePresentation() }
    host.layoutChanged = { [weak self] in
      guard let self else { return }
      if self.applyInitialCamera() {
        self.refreshLayoutGeometry(animate: false)
      }
      self.signalReady()
    }
  }

  func afterUpdate() { updatePresentation() }

  private func updatePresentation() {
    guard !dropped, host.window != nil else {
      releasePresenter()
      return
    }

    if currentProvider != provider {
      releasePresenter()
      currentProvider = provider
      presenter = makePresenter()
      if let presenter {
        let drag = MapDragGesture(presenter: presenter)
        self.drag = drag
        drag.onDrag = onDrag
        drag.onCamera = { [weak self, weak presenter] phase in
          guard let self, let presenter, self.presenter === presenter, self.host.window != nil else { return }
          if phase == .idle { self.refreshLayoutGeometry(animate: true) }
          self.onCameraMove?(MapCameraEvent(phase: phase, camera: presenter.camera))
        }
        presenter.onCameraFrame = { [weak self, weak presenter] in
          guard let self, let presenter, self.presenter === presenter, self.host.window != nil, !self.dropped else { return }
          self.handleCameraFrame(presenter)
        }
        drag.onViewportChanged = { [weak self, weak presenter] in
          guard let self, let presenter, self.presenter === presenter, self.host.window != nil, !self.dropped else { return }
          self.refreshLayoutGeometry(animate: false, viewportChanged: true)
        }
        presenter.onMarkerImageLoaded = { [weak self, weak presenter] in
          guard let self, let presenter, self.presenter === presenter, self.host.window != nil, !self.dropped else { return }
          self.scheduleMarkerRefresh()
        }
        if let initialFit {
          pendingInitialCamera = .fit(initialFit)
        } else if let initialCamera {
          pendingInitialCamera = .camera(initialCamera)
        }
        presenter.onRendered = { [weak self, weak presenter] in
          guard let self, self.presenter === presenter else { return }
          self.rendered = true
          self.signalReady()
        }
        presenter.onPOITap = { [weak self, weak presenter] event in
          guard let self, self.presenter === presenter, self.host.window != nil, self.drag?.isActive != true else { return }
          self.onPoiTap?(event)
        }
        presenter.onCalloutClose = { [weak self, weak presenter] markerId in
          guard let self, self.presenter === presenter, self.host.window != nil, !self.dropped else { return }
          self.onCalloutClose?(markerId)
        }
        drag.onTap = { [weak self, weak presenter] event in
          guard let self, self.presenter === presenter, self.host.window != nil else { return }
          self.onTap?(event)
        }
        let view = presenter.view
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
          view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
          view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
          view.topAnchor.constraint(equalTo: host.topAnchor),
          view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
      }
    }

    let nextDropRadius = dropRadius ?? 0
    let radiusChanged = drag.map { $0.dropRadius != nextDropRadius } ?? false
    drag?.pinEnabled = pinDragEnabled == true
    drag?.pinPreview = pinDragPreview
    drag?.dropRadius = nextDropRadius
    drag?.dragRestMs = max(0, dragRestMs ?? 0)
    presenter?.setPOITapsEnabled(onPoiTap != nil)
    let didInitialCamera = applyInitialCamera()
    if let presenter {
      if optionsDirty {
        optionsDirty = false
        presenter.apply(options)
      }
      let initialMount = layoutStates.isEmpty
      let hadMarkersChange = markersDirty
      let hadRoutesChange = routesDirty
      let hadLayoutChange = layoutDirty
      var markersLayoutChanged = false
      if hadMarkersChange {
        markersDirty = false
        presenter.applyMarkers(markers)
        markersLayoutChanged = syncLayoutStates()
      }
      if hadRoutesChange {
        routesDirty = false
        presenter.applyRoutes(routes)
      }
      let needsLayout = markersLayoutChanged || hadLayoutChange || didInitialCamera
      if needsLayout {
        cancelScheduledMarkerRefresh()
        updateMarkerLayout(presenter: presenter, animate: !initialMount && !didInitialCamera, notifyDrag: false)
      }
      if hadMarkersChange || hadRoutesChange {
        drag?.commitFeatures(
          markers: hadMarkersChange ? markers : nil,
          routes: hadRoutesChange ? routes : nil,
          geometryChanged: needsLayout,
          radiusChanged: radiusChanged
        )
      } else if hadLayoutChange || didInitialCamera {
        drag?.geometryChanged(viewportChanged: false)
      } else if radiusChanged {
        drag?.dropRadiusChanged()
      }
      hasFeatures = true
    }
    signalReady()
  }

  private func syncLayoutStates() -> Bool {
    if markers.isEmpty {
      let hadAny = !layoutStates.isEmpty
      layoutStates.removeAll()
      stopLayoutAnimation()
      return hadAny
    }
    var layoutAffected = false
    var seen = Set<String>(minimumCapacity: markers.count)
    for (index, marker) in markers.enumerated() {
      seen.insert(marker.id)
      let anchor = marker.anchorPoint
      let zIndex = marker.zIndex ?? 0
      let imageKey = marker.image.map(MarkerImages.Key.init)
      if let state = layoutStates[marker.id] {
        if state.baseCoordinate.latitude != marker.coordinate.latitude ||
            state.baseCoordinate.longitude != marker.coordinate.longitude {
          state.baseCoordinate = marker.coordinate
          layoutAffected = true
        }
        if state.anchor != anchor {
          state.anchor = anchor
          layoutAffected = true
        }
        if state.zIndex != zIndex {
          state.zIndex = zIndex
          layoutAffected = true
        }
        if state.inputIndex != index {
          state.inputIndex = index
          layoutAffected = true
        }
        if state.imageKey != imageKey {
          state.imageKey = imageKey
          layoutAffected = true
        }
        state.dropTarget = marker.dropTarget == true
      } else {
        layoutStates[marker.id] = LayoutState(
          baseCoordinate: marker.coordinate,
          anchor: anchor,
          zIndex: zIndex,
          inputIndex: index,
          imageKey: imageKey,
          dropTarget: marker.dropTarget == true
        )
        layoutAffected = true
      }
    }
    if layoutStates.count > seen.count {
      layoutAffected = true
      for id in layoutStates.keys where !seen.contains(id) {
        layoutStates.removeValue(forKey: id)
      }
    }
    return layoutAffected
  }

  private func scheduleMarkerRefresh() {
    guard pendingMarkerRefresh == nil else { return }
    let link = CADisplayLink(target: DisplayFrameRelay(self), selector: #selector(DisplayFrameRelay.tickRefresh(_:)))
    pendingMarkerRefresh = link
    link.add(to: .main, forMode: .common)
  }

  private func cancelScheduledMarkerRefresh() {
    pendingMarkerRefresh?.invalidate()
    pendingMarkerRefresh = nil
  }

  private func handleScheduledMarkerRefresh(_ link: CADisplayLink) {
    guard pendingMarkerRefresh === link else {
      link.invalidate()
      return
    }
    cancelScheduledMarkerRefresh()
    guard !dropped, host.window != nil else { return }
    refreshLayoutGeometry(animate: true)
  }

  private func startLayoutAnimation() {
    guard layoutAnimLink == nil else { return }
    let link = CADisplayLink(target: DisplayFrameRelay(self), selector: #selector(DisplayFrameRelay.tickLayout(_:)))
    layoutAnimLink = link
    link.add(to: .main, forMode: .common)
  }

  private func stopLayoutAnimation() {
    layoutAnimLink?.invalidate()
    layoutAnimLink = nil
  }

  private func handleCameraFrame(_ presenter: any MapPresenter) {
    guard presenter.flatNorthUp, !presenter.view.bounds.isEmpty, markers.count > 1 else { return }
    guard clusterMarkers != false || layoutAnimLink != nil else { return }
    let zoom = presenter.camera.zoom
    if !lastLayoutZoom.isNaN && abs(zoom - lastLayoutZoom) <= 0.005 { return }
    updateMarkerLayout(presenter: presenter, animate: true, notifyDrag: false)
  }

  private func stepMarkerLayoutAnimation(_ link: CADisplayLink) {
    guard layoutAnimLink === link else {
      link.invalidate()
      return
    }
    guard !dropped, host.window != nil, let presenter, !presenter.view.bounds.isEmpty else {
      stopLayoutAnimation()
      return
    }
    let now = CACurrentMediaTime()
    let flatNorthUp = presenter.flatNorthUp
    let zoom = presenter.camera.zoom
    var anyAnimating = false
    var dropTargetMoved = false

    for (id, state) in layoutStates where state.animating {
      if state.dropTarget { dropTargetMoved = true }
      let elapsed = max(0, now - state.animStartTime)
      let t = min(1.0, elapsed / Self.layoutAnimDuration)
      let inv = 1.0 - t
      let eased = 1.0 - inv * inv * inv
      if t >= 1.0 {
        state.animating = false
        state.currentDx = state.targetDx
        state.currentDy = state.targetDy
      } else {
        state.currentDx = state.startDx + (state.targetDx - state.startDx) * eased
        state.currentDy = state.startDy + (state.targetDy - state.startDy) * eased
        anyAnimating = true
      }
      applyDisplayedPosition(id: id, state: state, presenter: presenter, flatNorthUp: flatNorthUp, zoom: zoom)
    }

    if !anyAnimating { stopLayoutAnimation() }
    if dropTargetMoved, drag?.isActive == true {
      drag?.geometryChanged(viewportChanged: false)
    }
  }

  private func refreshLayoutGeometry(animate: Bool = false, viewportChanged: Bool = false) {
    cancelScheduledMarkerRefresh()
    guard let presenter, let drag else { return }
    if presenter.view.bounds.isEmpty {
      drag.geometryChanged(viewportChanged: viewportChanged)
      return
    }
    updateMarkerLayout(presenter: presenter, animate: animate, notifyDrag: true, viewportChanged: viewportChanged)
  }

  private func updateMarkerLayout(
    presenter: any MapPresenter,
    animate: Bool,
    notifyDrag: Bool,
    viewportChanged: Bool = false
  ) {
    guard !presenter.view.bounds.isEmpty else { return }
    layoutDirty = false
    let flatNorthUp = presenter.flatNorthUp
    let camera = presenter.camera
    let zoom = camera.zoom
    let center = camera.center
    lastLayoutZoom = zoom
    let enabled = clusterMarkers != false

    let offsets: [String: MarkerLayout.Offset]
    if !enabled || markers.count <= 1 {
      offsets = [:]
    } else {
      var items: [MarkerLayout.Item] = []
      items.reserveCapacity(markers.count)
      for (index, marker) in markers.enumerated() {
        let px: Double
        let py: Double
        if flatNorthUp {
          let offset = CameraMath.pointOffset(from: center, to: marker.coordinate, zoom: zoom)
          px = offset.x
          py = offset.y
        } else {
          let projected = presenter.project(marker.coordinate.location)
          px = Double(projected.x)
          py = Double(projected.y)
        }
        let size = presenter.markerIconSize(for: marker.id)
        let width = size.map { Double($0.width) } ?? DropTargets.defaultPinWidth
        let height = size.map { Double($0.height) } ?? DropTargets.defaultPinHeight
        let anchor = marker.anchorPoint
        items.append(MarkerLayout.Item(
          id: marker.id,
          x: px,
          y: py,
          width: width,
          height: height,
          anchorX: Double(anchor.x),
          anchorY: Double(anchor.y),
          zIndex: marker.zIndex ?? 0,
          index: index
        ))
      }
      offsets = MarkerLayout.layout(items, margin: MarkerLayout.defaultMargin)
    }

    let now = CACurrentMediaTime()
    var anyAnimating = false
    for (id, state) in layoutStates {
      let next = offsets[id] ?? MarkerLayout.zero
      let snappingZero = next == MarkerLayout.zero && (state.targetDx != 0 || state.targetDy != 0)
      let targetChanged = snappingZero || abs(next.dx - state.targetDx) > 0.25 || abs(next.dy - state.targetDy) > 0.25
      if targetChanged {
        if animate {
          state.startDx = state.currentDx
          state.startDy = state.currentDy
          state.targetDx = next.dx
          state.targetDy = next.dy
          state.animStartTime = now
          state.animating = true
        } else {
          state.currentDx = next.dx
          state.currentDy = next.dy
          state.targetDx = next.dx
          state.targetDy = next.dy
          state.animating = false
        }
      } else if !animate && state.animating {
        state.currentDx = next.dx
        state.currentDy = next.dy
        state.targetDx = next.dx
        state.targetDy = next.dy
        state.animating = false
      }
      if state.animating { anyAnimating = true }
      applyDisplayedPosition(id: id, state: state, presenter: presenter, flatNorthUp: flatNorthUp, zoom: zoom)
    }

    if anyAnimating { startLayoutAnimation() } else { stopLayoutAnimation() }

    if notifyDrag {
      drag?.geometryChanged(viewportChanged: viewportChanged)
    }
  }

  private func applyDisplayedPosition(
    id: String,
    state: LayoutState,
    presenter: any MapPresenter,
    flatNorthUp: Bool,
    zoom: Double
  ) {
    let nextCoordinate: CLLocationCoordinate2D
    if state.currentDx == 0 && state.currentDy == 0 {
      nextCoordinate = state.baseCoordinate.location
    } else if flatNorthUp {
      nextCoordinate = CameraMath.offset(state.baseCoordinate, zoom: zoom, dx: state.currentDx, dy: state.currentDy).location
    } else {
      let baseScreen = presenter.project(state.baseCoordinate.location)
      nextCoordinate = presenter.unproject(CGPoint(
        x: baseScreen.x + CGFloat(state.currentDx),
        y: baseScreen.y + CGFloat(state.currentDy)
      ))
    }
    presenter.setMarkerDisplayedCoordinate(id, coordinate: nextCoordinate)
  }

  private func makePresenter() -> (any MapPresenter)? {
    if provider == .apple { return AppleMapPresenter() }
    #if REACT_NATIVE_MAPS_GOOGLE && canImport(GoogleMaps)
    return GoogleMapPresenter()
    #else
    return nil
    #endif
  }

  private enum InitialCameraRequest {
    case camera(InitialCamera)
    case fit(InitialFit)
  }

  /// Applies `initialFit` or `initialCamera` once the provider view has a size; `signalReady` waits for it.
  @discardableResult
  private func applyInitialCamera() -> Bool {
    guard let request = pendingInitialCamera, let presenter, !presenter.view.bounds.isEmpty else { return false }
    pendingInitialCamera = nil
    switch request {
    case .camera(let camera):
      do {
        let target = try CameraMath.paddedCenter(camera.center, zoom: camera.zoom, padding: camera.padding)
        presenter.moveCamera(target.location, zoom: camera.zoom, duration: 0)
      } catch {
        NSLog("MapSurface initialCamera ignored: %@", error.localizedDescription)
        presenter.moveCamera(camera.center.location, zoom: camera.zoom, duration: 0)
      }
    case .fit(let fit):
      do {
        let camera = try fitCamera(presenter, coordinates: fit.coordinates, padding: fit.padding, maxZoom: fit.maxZoom)
        presenter.moveCamera(camera.center.location, zoom: camera.zoom, duration: 0)
      } catch {
        NSLog("MapSurface initialFit ignored: %@", error.localizedDescription)
      }
    }
    return true
  }

  private func fitCamera(
    _ presenter: any MapPresenter, coordinates: [Coordinate], padding: EdgePadding?, maxZoom: Double?
  ) throws -> MapCamera {
    let size = presenter.view.bounds.size
    return try CameraMath.fit(
      CameraMath.bounds(coordinates), width: Double(size.width), height: Double(size.height),
      padding: padding, maxZoom: maxZoom, currentZoom: presenter.camera.zoom
    )
  }

  private func signalReady() {
    guard hasFeatures, pendingInitialCamera == nil, let presenter, presenter.view.window != nil,
          !presenter.view.bounds.isEmpty else { return }
    if !signalledReady, let onReady {
      signalledReady = true
      onReady()
    }
    if rendered, !signalledRendered, let onRendered {
      signalledRendered = true
      onRendered()
    }
  }

  private func releasePresenter() {
    cancelScheduledMarkerRefresh()
    stopLayoutAnimation()
    layoutStates.removeAll()
    lastLayoutZoom = .nan
    presenter?.onMarkerImageLoaded = nil
    presenter?.onCameraFrame = nil
    drag?.close()
    drag = nil
    optionsDirty = true
    markersDirty = true
    routesDirty = true
    layoutDirty = false
    hasFeatures = false
    pendingInitialCamera = nil
    let snapshots = pendingSnapshots.values
    pendingSnapshots.removeAll()
    snapshots.forEach { $0.reject(withError: MapSurfaceError.detached) }
    presenter?.close()
    presenter?.view.removeFromSuperview()
    presenter = nil
    currentProvider = nil
    signalledReady = false
    rendered = false
    signalledRendered = false
  }

  func onDropView() {
    if Thread.isMainThread {
      drop()
    } else {
      DispatchQueue.main.async { self.drop() }
    }
  }

  private func drop() {
    dropped = true
    releasePresenter()
    host.windowChanged = nil
    host.layoutChanged = nil
    onReady = nil
    onRendered = nil
    onTap = nil
    onPoiTap = nil
    onCalloutClose = nil
    onDrag = nil
    onCameraMove = nil
    markers = []
    routes = []
  }

  private func requirePresenter() throws -> any MapPresenter {
    guard host.window != nil, !dropped else { throw MapSurfaceError.detached }
    guard let presenter else { throw MapSurfaceError.providerUnavailable }
    guard hasFeatures, !presenter.view.bounds.isEmpty else { throw MapSurfaceError.notReady }
    return presenter
  }

  private func withPresenter<Result>(_ operation: @escaping (any MapPresenter) throws -> Result) -> Promise<Result> {
    let promise = Promise<Result>()
    DispatchQueue.main.async { [weak self] in
      do {
        guard let self else { throw MapSurfaceError.detached }
        promise.resolve(withResult: try operation(self.requirePresenter()))
      } catch {
        promise.reject(withError: error)
      }
    }
    return promise
  }

  func setCamera(center: Coordinate, zoom: Double, move: CameraMove?) -> Promise<Void> {
    withPresenter { [weak self] presenter in
      try CameraMath.requireCoordinate(center)
      try CameraMath.requireZoom(zoom)
      let duration = try CameraMath.duration(move?.duration)
      let target = try CameraMath.paddedCenter(center, zoom: zoom, padding: move?.padding)
      self?.drag?.cancel()
      presenter.moveCamera(target.location, zoom: zoom, duration: duration)
    }
  }

  func getCamera() -> Promise<MapCamera> {
    withPresenter { $0.camera }
  }

  func fitCoordinates(coordinates: [Coordinate], fit: CameraFit?) -> Promise<Void> {
    withPresenter { [weak self] presenter in
      guard let self else { throw MapSurfaceError.detached }
      let duration = try CameraMath.duration(fit?.duration)
      let camera = try self.fitCamera(presenter, coordinates: coordinates, padding: fit?.padding, maxZoom: fit?.maxZoom)
      self.drag?.cancel()
      presenter.moveCamera(camera.center.location, zoom: camera.zoom, duration: duration)
    }
  }

  func cameraFor(coordinates: [Coordinate], fit: CameraFit?) -> Promise<MapCamera> {
    withPresenter { [weak self] presenter -> MapCamera in
      guard let self else { throw MapSurfaceError.detached }
      return try self.fitCamera(presenter, coordinates: coordinates, padding: fit?.padding, maxZoom: fit?.maxZoom)
    }
  }

  func revealCoordinates(coordinates: [Coordinate], fit: CameraFit?) -> Promise<CameraReveal> {
    withPresenter { [weak self] presenter -> CameraReveal in
      guard let self else { throw MapSurfaceError.detached }
      let duration = try CameraMath.duration(fit?.duration)
      // Computed first so invalid input rejects before anything moves.
      let target = try self.fitCamera(presenter, coordinates: coordinates, padding: fit?.padding, maxZoom: fit?.maxZoom)
      let size = presenter.view.bounds.size
      let points = coordinates.map { coordinate -> MapPoint in
        let point = presenter.project(coordinate.location)
        return MapPoint(x: Double(point.x), y: Double(point.y))
      }
      switch try CameraMath.reveal(points, width: Double(size.width), height: Double(size.height), padding: fit?.padding) {
      case .none:
        return .none
      case .fit:
        self.drag?.cancel()
        presenter.moveCamera(target.center.location, zoom: target.zoom, duration: duration)
        return .fit
      case .pan(let dx, let dy):
        let current = presenter.camera
        let center = CameraMath.offset(current.center, zoom: current.zoom, dx: dx, dy: dy)
        self.drag?.cancel()
        presenter.moveCamera(center.location, zoom: current.zoom, duration: duration)
        return .pan
      }
    }
  }

  func project(coordinate: Coordinate) -> Promise<MapPoint> {
    withPresenter {
      let point = $0.project(coordinate.location)
      return MapPoint(x: point.x, y: point.y)
    }
  }

  func unproject(point: MapPoint) -> Promise<Coordinate> {
    withPresenter { $0.unproject(CGPoint(x: point.x, y: point.y)).mapCoordinate }
  }

  func showCallout(markerId: String) -> Promise<Void> {
    withPresenter { try $0.showCallout(markerId) }
  }

  func hideCallout() -> Promise<Void> {
    withPresenter { $0.hideCallout() }
  }

  func queryFeatures(point: MapPoint, radius: Double) -> Promise<MapFeatureHits> {
    withPresenter { [weak self] _ in
      guard let drag = self?.drag else { throw MapSurfaceError.detached }
      return try drag.queryFeatures(CGPoint(x: point.x, y: point.y), radius: radius)
    }
  }

  func cancelDrag() -> Promise<Void> {
    withPresenter { [weak self] _ in
      self?.drag?.cancel()
      return ()
    }
  }

  func takeSnapshot() -> Promise<String> {
    let promise = Promise<String>()
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        promise.reject(withError: MapSurfaceError.detached)
        return
      }
      let id = UUID()
      do {
        let presenter = try self.requirePresenter()
        self.pendingSnapshots[id] = promise
        try presenter.snapshot { [weak self] result in
          guard let self, self.pendingSnapshots[id] != nil else { return }
          switch result {
          case .failure(let error):
            self.pendingSnapshots.removeValue(forKey: id)?.reject(withError: error)
          case .success(let image):
            self.writeSnapshot(image, id: id)
          }
        }
      } catch {
        self.pendingSnapshots.removeValue(forKey: id)
        promise.reject(withError: error)
      }
    }
    return promise
  }

  private func writeSnapshot(_ image: UIImage, id: UUID) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("nitro-map-\(id).png")
      let result = Result {
        guard let data = image.pngData() else { throw MapSurfaceError.snapshotFailed }
        try data.write(to: url, options: .atomic)
        return url.absoluteString
      }
      DispatchQueue.main.async { [weak self] in
        guard let promise = self?.pendingSnapshots.removeValue(forKey: id) else {
          try? FileManager.default.removeItem(at: url)
          return
        }
        switch result {
        case .success(let uri): promise.resolve(withResult: uri)
        case .failure(let error): promise.reject(withError: error)
        }
      }
    }
  }
}
