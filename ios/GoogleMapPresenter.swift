#if REACT_NATIVE_MAPS_GOOGLE && canImport(GoogleMaps)
import GoogleMaps
import UIKit

final class GoogleMapPresenter: NSObject, MapPresenter, GMSMapViewDelegate {
  private let map = GMSMapView(options: GMSMapViewOptions())
  private var markers = [String: GMSMarker]()
  private final class IconRequest {
    let key: MarkerImages.Key
    init(_ key: MarkerImages.Key) { self.key = key }
  }
  private static let hoverZOffset: Int32 = 1_000_000

  private final class MarkerState {
    var baseAnchor = CGPoint(x: 0.5, y: 1)
    var hoverAnchor: CGPoint?
    var appliedAnchor = CGPoint(x: 0.5, y: 1)
    var appliedIcon: UIImage?
    var rank: Int32 = 0
    var hoverIconRequest: IconRequest?
    var hoverBitmap: UIImage?
  }
  private var markerIcons = [String: IconRequest]()
  private var markerBitmaps = [String: UIImage]()
  private var markerStates = [String: MarkerState]()
  private var hoveredMarkerIds = Set<String>()
  private var hoverFallbackImage: UIImage?
  private var hoverFallbackAnchor: CGPoint?
  private var openCalloutMarkerId: String?
  private let defaultPinImage = GMSMarker.markerImage(with: nil)
  private var lines = [String: GMSPolyline]()
  /// Dashed routes by ID, re-dashed when the camera settles.
  private var dashedRoutes = [String: Dashes]()
  private var rendered = false
  private var configured: MapOptions?
  private var gesturesSuspended = false
  private var appliedStyle: String?
  private var applyingMarkers = false

  var onRendered: (() -> Void)?
  var onSDKTap: ((CLLocationCoordinate2D, CLLocationCoordinate2D, String?) -> Void)?
  var onPOITap: ((MapPoiTap) -> Void)?
  var onCalloutClose: ((String) -> Void)?
  var onMarkerImageLoaded: (() -> Void)?
  var onCamera: ((MapCameraPhase) -> Void)?
  var view: UIView { map }

  override init() {
    super.init()
    // GoogleMaps 9.x defaults GMSMapView to `.light`; `.unspecified` opts into inheriting appearance.
    map.overrideUserInterfaceStyle = .unspecified
    map.delegate = self
  }

  func applyMarkerChanges(_ delta: MarkerDelta) {
    applyingMarkers = true
    defer { applyingMarkers = false }
    for id in delta.removed {
      markerIcons.removeValue(forKey: id)
      markerBitmaps.removeValue(forKey: id)
      markerStates.removeValue(forKey: id)
      if hoveredMarkerIds.remove(id) != nil && hoveredMarkerIds.isEmpty {
        hoverFallbackImage = nil
        hoverFallbackAnchor = nil
      }
      if openCalloutMarkerId == id { notifyCalloutClosed(id) }
      markers.removeValue(forKey: id)?.map = nil
    }
    for (_, spec) in delta.set { updateMarker(spec) }
    guard let ranked = delta.ranked else { return }
    for (index, spec) in ranked.enumerated() {
      let rank = Int32(index)
      guard let marker = markers[spec.id], let state = markerStates[spec.id], state.rank != rank else { continue }
      state.rank = rank
      let targetZ = hoveredMarkerIds.contains(spec.id) ? Self.hoverZOffset + rank : rank
      if marker.zIndex != targetZ { marker.zIndex = targetZ }
    }
  }

  /// Creates the marker, or updates its fields and icons. A new marker gets its rank from `ranked`.
  private func updateMarker(_ spec: StoredMarker) {
    let location = spec.coordinate
    let anchor = spec.anchorPoint
    let hoverAnchor = spec.hoverAnchorPoint
    if let marker = markers[spec.id], let state = markerStates[spec.id] {
      if marker.position.latitude != location.latitude || marker.position.longitude != location.longitude {
        marker.position = location
      }
      if marker.title != spec.title { marker.title = spec.title }
      if marker.snippet != spec.description { marker.snippet = spec.description }
      let anchorChanged = state.baseAnchor != anchor
      let hoverAnchorChanged = state.hoverAnchor != hoverAnchor
      if anchorChanged { state.baseAnchor = anchor }
      if hoverAnchorChanged { state.hoverAnchor = hoverAnchor }
      if anchorChanged || (hoverAnchorChanged && hoveredMarkerIds.contains(spec.id)) {
        applyMarkerIcon(spec.id)
      }
      updateMarkerIcon(spec.id, key: spec.image)
      updateMarkerHoverIcon(spec.id, state: state, key: spec.hoverImage)
      return
    }
    let marker = GMSMarker(position: location)
    let state = MarkerState()
    marker.title = spec.title
    marker.snippet = spec.description
    marker.userData = spec.id
    marker.groundAnchor = anchor
    state.baseAnchor = anchor
    state.hoverAnchor = hoverAnchor
    state.appliedAnchor = anchor
    markerStates[spec.id] = state
    // A marker with an image joins the map in `showMarker` on its first image result.
    if spec.image == nil { marker.map = map }
    markers[spec.id] = marker
    updateMarkerIcon(spec.id, key: spec.image)
    updateMarkerHoverIcon(spec.id, state: state, key: spec.hoverImage)
  }

  func applyRouteChanges(_ delta: RouteDelta) {
    for id in delta.removed {
      lines.removeValue(forKey: id)?.map = nil
      dashedRoutes.removeValue(forKey: id)
    }
    for (_, route) in delta.geometry {
      let existing = lines[route.id]
      let line = existing ?? GMSPolyline()
      let path = GMSMutablePath()
      for coordinate in route.coordinates { path.add(coordinate) }
      line.path = path
      line.strokeColor = route.lineColor
      line.strokeWidth = route.lineWidth
      applyStyleSpans(route, to: line)
      if existing == nil {
        line.map = map
        lines[route.id] = line
      }
    }
    for (old, route) in delta.restyled {
      guard let line = lines[route.id] else { continue }
      if old.strokeColor != route.strokeColor { line.strokeColor = route.lineColor }
      if old.strokeWidth != route.strokeWidth { line.strokeWidth = route.lineWidth }
      if old.dashPattern != route.dashPattern || old.strokeColor != route.strokeColor ||
          !sameRouteSpans(old.spans, route.spans) {
        applyStyleSpans(route, to: line)
      }
    }
    if let ranked = delta.ranked {
      for (index, route) in ranked.enumerated() {
        let rank = Int32(index)
        if let line = lines[route.id], line.zIndex != rank { line.zIndex = rank }
      }
    }
  }

  /// Color spans, dashes, or neither. `strokeColor` is ignored while `spans` is set, so the base color is
  /// an explicit run. Spans win if a route bypassed the wrapper and set both.
  private func applyStyleSpans(_ route: StoredRoute, to line: GMSPolyline) {
    if let spans = route.spans, !spans.isEmpty, let path = line.path {
      dashedRoutes.removeValue(forKey: route.id)
      let base = route.lineColor
      let runs = RouteSpans.runs(from: spans.lazy.map(\.from), pointCount: Int(path.count()))
      line.spans = runs.map { run in
        let color = run.color < 0 ? base : parseHexColor(spans[run.color].strokeColor)
        return GMSStyleSpan(style: .solidColor(color), segments: run.end - run.start)
      }
    } else if let pattern = route.dashPattern {
      let dashes = Dashes(pattern: pattern, styles: [.solidColor(route.lineColor), .solidColor(.clear)])
      dashedRoutes[route.id] = dashes
      applyDashes(dashes, to: line, metersPerPoint: metersPerPoint(map.camera))
    } else {
      dashedRoutes.removeValue(forKey: route.id)
      line.spans = nil
    }
  }

  var flatNorthUp: Bool { map.camera.bearing == 0 && map.camera.viewingAngle == 0 }

  func hideDraggedRoute(_ id: String) {
    lines[id]?.map = nil
  }

  func restoreDraggedRoute(_ id: String) {
    lines[id]?.map = map
  }

  func markerIconSize(for id: String) -> CGSize? {
    guard markers[id]?.map != nil else { return nil }
    return (markerBitmaps[id] ?? defaultPinImage).size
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
      applyMarkerIcon(id)
    }
    for id in ids where fallbackChanged || !previousIds.contains(id) {
      applyMarkerIcon(id)
    }
  }

  private func applyMarkerIcon(_ id: String) {
    guard let marker = markers[id] else { return }
    let state = markerStates[id]
    let hovered = hoveredMarkerIds.contains(id)
    let ownHover = hovered ? state?.hoverBitmap : nil
    let fallbackHover = (hovered && ownHover == nil) ? hoverFallbackImage : nil
    let baseAnchor = state?.baseAnchor ?? CGPoint(x: 0.5, y: 1)
    let nextAnchor: CGPoint
    if ownHover != nil {
      nextAnchor = state?.hoverAnchor ?? baseAnchor
    } else if fallbackHover != nil {
      nextAnchor = state?.hoverAnchor ?? hoverFallbackAnchor ?? baseAnchor
    } else {
      nextAnchor = baseAnchor
    }
    let nextIcon = ownHover ?? fallbackHover ?? markerBitmaps[id]
    if let state {
      if state.appliedIcon !== nextIcon {
        state.appliedIcon = nextIcon
        marker.icon = nextIcon
      }
    } else {
      marker.icon = nextIcon
    }
    if state?.appliedAnchor != nextAnchor || marker.groundAnchor != nextAnchor {
      state?.appliedAnchor = nextAnchor
      marker.groundAnchor = nextAnchor
    }
    if let rank = state?.rank {
      let targetZ = hovered ? Self.hoverZOffset + rank : rank
      if marker.zIndex != targetZ { marker.zIndex = targetZ }
    }
  }

  /// A dashed route's pattern in display points and its dash and gap styles.
  private struct Dashes {
    let pattern: [Double]
    let styles: [GMSStrokeStyle]
  }

  private func metersPerPoint(_ camera: GMSCameraPosition) -> Double {
    40_075_016.686 * cos(camera.target.latitude * .pi / 180) / (256 * pow(2, Double(camera.zoom)))
  }

  /// GMSPolyline dashes are geographic lengths, so they are converted at the camera's current
  /// scale and recomputed when the camera settles.
  private func applyDashes(_ dashes: Dashes, to line: GMSPolyline, metersPerPoint: Double) {
    guard let path = line.path else { return }
    let lengths = dashes.pattern.map { NSNumber(value: $0 * metersPerPoint) }
    line.spans = GMSStyleSpans(path, dashes.styles, lengths, .rhumb)
  }

  /// Keeps the current icon until the new image loads, so a swap never shows the SDK's default pin in between.
  /// A new marker stays off the map until its first result; a failed load shows the default pin.
  private func updateMarkerIcon(_ id: String, key: MarkerImages.Key?) {
    guard markerIcons[id]?.key != key else { return }
    guard let key else {
      markerIcons.removeValue(forKey: id)
      markerBitmaps.removeValue(forKey: id)
      applyMarkerIcon(id)
      showMarker(id)
      return
    }
    let request = IconRequest(key)
    markerIcons[id] = request
    MarkerImages.shared.load(key) { [weak self] result in
      guard let self, self.markerIcons[id] === request else { return }
      self.markerBitmaps[id] = try? result.get()
      self.applyMarkerIcon(id)
      self.showMarker(id)
      if !self.applyingMarkers { self.onMarkerImageLoaded?() }
    }
  }

  private func showMarker(_ id: String) {
    guard let marker = markers[id], marker.map == nil else { return }
    marker.map = map
    if openCalloutMarkerId == id { map.selectedMarker = marker }
  }

  private func updateMarkerHoverIcon(_ id: String, state: MarkerState, key: MarkerImages.Key?) {
    guard state.hoverIconRequest?.key != key else { return }
    guard let key else {
      state.hoverIconRequest = nil
      state.hoverBitmap = nil
      if hoveredMarkerIds.contains(id) { applyMarkerIcon(id) }
      return
    }
    let request = IconRequest(key)
    state.hoverIconRequest = request
    MarkerImages.shared.load(key) { [weak self, weak state] result in
      guard let self, let state, state.hoverIconRequest === request else { return }
      state.hoverBitmap = try? result.get()
      if self.hoveredMarkerIds.contains(id) { self.applyMarkerIcon(id) }
    }
  }

  func clearFeatures() {
    markers.values.forEach { $0.map = nil }
    lines.values.forEach { $0.map = nil }
    markers.removeAll()
    markerIcons.removeAll()
    markerBitmaps.removeAll()
    markerStates.removeAll()
    hoveredMarkerIds.removeAll()
    hoverFallbackImage = nil
    hoverFallbackAnchor = nil
    openCalloutMarkerId = nil
    lines.removeAll()
    dashedRoutes.removeAll()
    map.selectedMarker = nil
  }

  func moveCamera(_ center: CLLocationCoordinate2D, zoom: Double, duration: Double) {
    let camera = GMSCameraPosition(target: center, zoom: Float(zoom), bearing: 0, viewingAngle: 0)
    guard duration > 0 else {
      map.camera = camera
      return
    }
    CATransaction.begin()
    CATransaction.setAnimationDuration(duration / 1000)
    map.animate(to: camera)
    CATransaction.commit()
  }

  var camera: MapCamera {
    MapCamera(center: map.camera.target.mapCoordinate, zoom: Double(map.camera.zoom))
  }

  func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
    map.projection.point(for: coordinate)
  }

  func unproject(_ point: CGPoint) -> CLLocationCoordinate2D {
    map.projection.coordinate(for: point)
  }

  func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
    onCamera?(.start)
  }

  func mapView(_ mapView: GMSMapView, idleAt position: GMSCameraPosition) {
    let scale = metersPerPoint(position)
    for (id, dashes) in dashedRoutes {
      if let line = lines[id] { applyDashes(dashes, to: line, metersPerPoint: scale) }
    }
    onCamera?(.idle)
  }


  func mapViewSnapshotReady(_ mapView: GMSMapView) {
    if !rendered {
      rendered = true
      onRendered?()
    }
  }

  func mapView(_ mapView: GMSMapView, didTapAt coordinate: CLLocationCoordinate2D) {
    cancelWaitingCallout()
    onSDKTap?(coordinate, coordinate, nil)
  }

  /// Ends a callout still waiting for its marker; the SDK closes a shown info window itself.
  private func cancelWaitingCallout() {
    if let id = openCalloutMarkerId, let marker = markers[id], marker.map == nil { notifyCalloutClosed(id) }
  }

  /// The SDK reports POI taps here instead of `didTapAt`, so they are never map taps.
  func setPOITapsEnabled(_ enabled: Bool) {}

  func mapView(_ mapView: GMSMapView, didTapPOIWithPlaceID placeID: String, name: String, location: CLLocationCoordinate2D) {
    // Closed here rather than relying on the SDK to close an info window on a POI tap.
    hideCallout()
    onPOITap?(MapPoiTap(placeId: placeID, name: name, coordinate: location.mapCoordinate))
  }

  private func notifyCalloutClosed(_ id: String) {
    guard openCalloutMarkerId == id else { return }
    openCalloutMarkerId = nil
    onCalloutClose?(id)
  }

  /// Returning true stops the SDK's camera move, so the selection that opens or toggles the info window happens here.
  func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
    let id = marker.userData as? String
    onSDKTap?(marker.position, marker.position, id)
    if marker.title != nil {
      if map.selectedMarker === marker {
        map.selectedMarker = nil
        if let id { notifyCalloutClosed(id) }
      } else {
        if let previous = openCalloutMarkerId, previous != id { notifyCalloutClosed(previous) }
        openCalloutMarkerId = id
        map.selectedMarker = marker
      }
    } else {
      if let previous = openCalloutMarkerId { notifyCalloutClosed(previous) }
      map.selectedMarker = nil
    }
    return true
  }

  func mapView(_ mapView: GMSMapView, didCloseInfoWindowOf marker: GMSMarker) {
    if let id = marker.userData as? String {
      notifyCalloutClosed(id)
    }
  }

  /// A marker still off the map opens the callout when its first image result adds it.
  func showCallout(_ id: String) throws {
    guard let marker = markers[id] else { throw MapSurfaceError.unknownMarker }
    if let previous = openCalloutMarkerId, previous != id { notifyCalloutClosed(previous) }
    openCalloutMarkerId = id
    map.selectedMarker = marker.map == nil ? nil : marker
  }

  func hideCallout() {
    let openId = openCalloutMarkerId
    map.selectedMarker = nil
    if let openId { notifyCalloutClosed(openId) }
  }

  func apply(_ options: MapOptions?) {
    configured = options
    if options?.mapStyle != appliedStyle {
      appliedStyle = options?.mapStyle
      if let json = options?.mapStyle {
        do {
          map.mapStyle = try GMSMapStyle(jsonString: json)
        } catch {
          NSLog("MapSurface: Google Maps rejected mapStyle: %@", error.localizedDescription)
          map.mapStyle = nil
        }
      } else {
        map.mapStyle = nil
      }
    }
    map.mapType = options?.mapType == MapType.none ? .none : .normal
    map.isBuildingsEnabled = options?.showsBuildings ?? true
    map.isIndoorEnabled = options?.showsIndoors ?? true
    if !gesturesSuspended { applyGestures() }
  }

  private func applyGestures() {
    let settings = map.settings
    settings.scrollGestures = configured?.scrollEnabled ?? true
    settings.zoomGestures = configured?.zoomEnabled ?? true
    settings.rotateGestures = configured?.rotateEnabled ?? true
    settings.tiltGestures = configured?.pitchEnabled ?? true
  }

  func suspendCameraGestures() -> () -> Void {
    gesturesSuspended = true
    map.settings.setAllGesturesEnabled(false)
    return { [weak self] in
      guard let self else { return }
      self.gesturesSuspended = false
      self.applyGestures()
    }
  }

  func snapshot(_ complete: @escaping (Result<UIImage, Error>) -> Void) throws {
    guard rendered, map.window?.windowScene?.activationState == .foregroundActive,
          !map.bounds.isEmpty else { throw MapSurfaceError.notReady }
    var drawn = false
    let image = UIGraphicsImageRenderer(bounds: map.bounds).image { _ in
      drawn = map.drawHierarchy(in: map.bounds, afterScreenUpdates: false)
    }
    complete(drawn ? .success(image) : .failure(MapSurfaceError.snapshotFailed))
  }

  func close() {
    onRendered = nil
    onSDKTap = nil
    onPOITap = nil
    onCalloutClose = nil
    onMarkerImageLoaded = nil
    onCamera = nil
    map.delegate = nil
    clearFeatures()
  }
}
#endif
