import CoreLocation
import UIKit

protocol MapPresenter: AnyObject {
  var view: UIView { get }
  var onRendered: (() -> Void)? { get set }
  var onSDKTap: ((CLLocationCoordinate2D, CLLocationCoordinate2D, String?) -> Void)? { get set }
  var needsMapTapRecognizer: Bool { get }
  var onPOITap: ((MapPoiTap) -> Void)? { get set }
  var onCalloutClose: ((String) -> Void)? { get set }
  func setPOITapsEnabled(_ enabled: Bool)
  /// True once, shortly after the SDK selected a point of interest, so the tap recognizer skips that touch.
  func consumePOITap() -> Bool
  func marker(at point: CGPoint) -> (id: String, coordinate: CLLocationCoordinate2D)?
  /// Closes the marker's callout if it was already open prior to the current tap.
  func toggleCalloutIfOpen(_ id: String)
  func suspendCameraGestures() -> () -> Void
  /// Called by the SDK; `MapDragGesture` owns it and forwards one `.start` per `.idle`.
  var onCamera: ((MapCameraPhase) -> Void)? { get set }
  var camera: MapCamera { get }
  var flatNorthUp: Bool { get }
  func hideDraggedRoute(_ id: String)
  func restoreDraggedRoute(_ id: String)
  /// Base icon size in display points for drop-target hit testing.
  func markerIconSize(for id: String) -> CGSize?
  /// Sets the currently hovered markers and the active drag's fallback `hoverImage` / `hoverAnchor` (empty clears hover).
  func setHoverTargets(_ ids: Set<String>, fallbackImage: UIImage?, fallbackAnchor: CGPoint?)
  var onMarkerImageLoaded: (() -> Void)? { get set }

  func apply(_ options: MapOptions?)
  func applyMarkers(_ specs: [MapMarker])
  /// Applies one route delta. `geometry` entries set the path and full style; `restyled` entries diff style fields.
  func applyRouteChanges(_ delta: RouteDelta)
  func clearFeatures()
  /// Opens the marker's callout through the SDK selection, closing any other. Throws `unknownMarker`.
  func showCallout(_ id: String) throws
  func hideCallout()
  /// The single camera move every surface method uses: north-up, flat, `duration` in milliseconds.
  func moveCamera(_ center: CLLocationCoordinate2D, zoom: Double, duration: Double)
  func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint
  func unproject(_ point: CGPoint) -> CLLocationCoordinate2D
  /// `routes` are the current routes in draw order, for providers that draw them into the image.
  func snapshot(routes: [StoredRoute], _ complete: @escaping (Result<UIImage, Error>) -> Void) throws
  func close()
}

extension MapPresenter {
  var needsMapTapRecognizer: Bool { false }

  func consumePOITap() -> Bool { false }

  func marker(at point: CGPoint) -> (id: String, coordinate: CLLocationCoordinate2D)? { nil }

  func toggleCalloutIfOpen(_ id: String) {}
}

enum MapSurfaceError: LocalizedError {
  case detached
  case notReady
  case providerUnavailable
  case snapshotFailed
  case invalidArgument(String)
  case unknownMarker

  var errorDescription: String? {
    switch self {
    case .detached: return "MapSurface is detached"
    case .notReady: return "MapSurface is not ready"
    case .providerUnavailable: return "This map provider is unavailable in the current build"
    case .snapshotFailed: return "The map snapshot could not be created"
    case .invalidArgument(let message): return message
    case .unknownMarker: return "Unknown marker"
    }
  }
}

extension Coordinate {
  var location: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }
}

extension CLLocationCoordinate2D {
  var mapCoordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
}

func orderedRoutes(_ specs: [StoredRoute]) -> [StoredRoute] {
  var prev = -Double.infinity
  var sorted = true
  for spec in specs {
    let z = spec.zIndex ?? 0
    if z < prev {
      sorted = false
      break
    }
    prev = z
  }
  if sorted { return specs }
  return specs.enumerated().sorted {
    let lhs = $0.element.zIndex ?? 0
    let rhs = $1.element.zIndex ?? 0
    return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
  }.map(\.element)
}

/// Markers sorted by `zIndex`; input order breaks ties, as for routes.
func orderedMarkers(_ specs: [MapMarker]) -> [MapMarker] {
  var prev = -Double.infinity
  var sorted = true
  for spec in specs {
    let z = spec.zIndex ?? 0
    if z < prev {
      sorted = false
      break
    }
    prev = z
  }
  if sorted { return specs }
  return specs.enumerated().sorted {
    let lhs = $0.element.zIndex ?? 0
    let rhs = $1.element.zIndex ?? 0
    return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
  }.map(\.element)
}

extension MapMarker {
  /// The image point placed on the coordinate, as fractions of the image size.
  var anchorPoint: CGPoint {
    guard let anchor else { return CGPoint(x: 0.5, y: 1) }
    return CGPoint(x: anchor.x, y: anchor.y)
  }

  var hoverAnchorPoint: CGPoint? {
    hoverAnchor.map { CGPoint(x: $0.x, y: $0.y) }
  }
}

extension DragPreview {
  var hoverAnchorPoint: CGPoint? {
    hoverAnchor.map { CGPoint(x: $0.x, y: $0.y) }
  }
}

/// `#RRGGBB` or `#RRGGBBAA` to a color; blue when malformed.
func parseHexColor(_ hex: String) -> UIColor {
  guard let rgba = UInt32(hex.dropFirst(), radix: 16) else {
    return UIColor(red: 0, green: 122 / 255, blue: 1, alpha: 1)
  }
  let value = hex.count == 7 ? (rgba << 8) | 255 : rgba
  return UIColor(
    red: CGFloat((value >> 24) & 255) / 255,
    green: CGFloat((value >> 16) & 255) / 255,
    blue: CGFloat((value >> 8) & 255) / 255,
    alpha: CGFloat(value & 255) / 255
  )
}

extension StoredRoute {
  var lineColor: UIColor {
    parseHexColor(strokeColor ?? "#007AFF")
  }

  var lineWidth: CGFloat { strokeWidth ?? 4 }

  /// Dash and gap lengths in display points, or nil for a solid line.
  var lineDash: [CGFloat]? { dashPattern.map { $0.map { CGFloat($0) } } }

  var hasSpans: Bool { spans?.isEmpty == false }

  /// Color runs for a route with spans over `pointCount` points, or nil without spans.
  func spanPaint(pointCount: Int) -> SpanPaint? {
    guard let spans, !spans.isEmpty else { return nil }
    return SpanPaint(
      runs: RouteSpans.runs(from: spans.lazy.map(\.from), pointCount: pointCount),
      colors: spans.map { parseHexColor($0.strokeColor).cgColor },
      base: lineColor.cgColor
    )
  }
}

func sameRouteSpans(_ a: [RouteSpan]?, _ b: [RouteSpan]?) -> Bool {
  let a = a ?? [], b = b ?? []
  return a.count == b.count && zip(a, b).allSatisfy { $0.0.from == $0.1.from && $0.0.strokeColor == $0.1.strokeColor }
}

func sameRouteGeometry(_ a: [Coordinate], _ b: [Coordinate]) -> Bool {
  a.count == b.count && zip(a, b).allSatisfy {
    $0.0.latitude == $0.1.latitude && $0.0.longitude == $0.1.longitude
  }
}
