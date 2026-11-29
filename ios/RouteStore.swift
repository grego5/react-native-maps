import CoreLocation

/// A route with Swift-owned fields. Nitro's `MapRoute` is a C++ struct whose getters convert on every read,
/// so the store converts each route once, and copies share the coordinate array.
struct StoredRoute {
  let id: String
  let coordinates: [CLLocationCoordinate2D]
  private(set) var hitSlop: Double?
  private(set) var strokeColor: String?
  private(set) var strokeWidth: Double?
  private(set) var zIndex: Double?
  private(set) var dashPattern: [Double]?
  private(set) var spans: [RouteSpan]?
  private(set) var drag: RouteDrag?

  init(_ route: MapRoute) {
    id = route.id
    coordinates = route.coordinates.map(\.location)
    hitSlop = route.hitSlop
    strokeColor = route.strokeColor
    strokeWidth = route.strokeWidth
    zIndex = route.zIndex
    dashPattern = route.dashPattern
    spans = route.spans
    drag = route.drag
  }

  /// The same geometry with `style`.
  func restyled(_ style: RouteStyle) -> StoredRoute {
    var next = self
    next.hitSlop = style.hitSlop
    next.strokeColor = style.strokeColor
    next.strokeWidth = style.strokeWidth
    next.zIndex = style.zIndex
    next.dashPattern = style.dashPattern
    next.spans = style.spans
    next.drag = style.drag
    return next
  }
}

/// What one `RouteChanges` value changed, for presenters and the drag gesture.
struct RouteDelta {
  var removed: [String] = []
  /// New routes and routes with new geometry. `old` is the stored route an existing ID replaces.
  var geometry: [(old: StoredRoute?, new: StoredRoute)] = []
  var restyled: [(old: StoredRoute, new: StoredRoute)] = []
  /// Every route in draw order, present only when ranks changed.
  var ranked: [StoredRoute]?

  /// True when the route with `id` was removed, got new geometry, or was restyled.
  func touches(_ id: String) -> Bool {
    removed.contains(id) || geometry.contains { $0.new.id == id } || restyled.contains { $0.new.id == id }
  }
}

/// The surface's current routes by ID and their input order. Main thread only.
final class RouteStore {
  private(set) var byId: [String: StoredRoute] = [:]
  private(set) var order: [String] = []

  /// Routes in input order.
  var routes: [StoredRoute] { order.compactMap { byId[$0] } }

  func apply(_ changes: RouteChanges) -> RouteDelta {
    var delta = RouteDelta()
    var rerank = false

    for id in changes.remove {
      if byId.removeValue(forKey: id) != nil { delta.removed.append(id) }
    }
    if !delta.removed.isEmpty {
      let removed = Set(delta.removed)
      order.removeAll { removed.contains($0) }
      rerank = true
    }

    for input in changes.set {
      let route = StoredRoute(input)
      let old = byId.updateValue(route, forKey: route.id)
      if let old {
        if old.zIndex != route.zIndex { rerank = true }
      } else {
        order.append(route.id)
        rerank = true
      }
      delta.geometry.append((old: old, new: route))
    }

    for change in changes.restyle {
      guard let old = byId[change.id] else { continue }
      let route = old.restyled(change.style)
      byId[change.id] = route
      if old.zIndex != route.zIndex { rerank = true }
      delta.restyled.append((old: old, new: route))
    }

    if let next = changes.order {
      var placed = Set<String>()
      var reordered: [String] = []
      reordered.reserveCapacity(order.count)
      for id in next where byId[id] != nil && placed.insert(id).inserted { reordered.append(id) }
      for id in order where !placed.contains(id) { reordered.append(id) }
      order = reordered
      rerank = true
    }

    if rerank { delta.ranked = orderedRoutes(routes) }
    return delta
  }

  /// Every route as new, for a freshly created presenter.
  func full() -> RouteDelta {
    let routes = routes
    return RouteDelta(geometry: routes.map { (old: nil, new: $0) }, ranked: orderedRoutes(routes))
  }

  func removeAll() {
    byId.removeAll()
    order.removeAll()
  }
}
