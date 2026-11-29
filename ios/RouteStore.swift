import Foundation

/// What one `RouteChanges` value changed, for presenters and the drag gesture.
struct RouteDelta {
  var removed: [String] = []
  /// New routes and routes with new geometry. `old` is the stored route an existing ID replaces.
  var geometry: [(old: MapRoute?, new: MapRoute)] = []
  var restyled: [(old: MapRoute, new: MapRoute)] = []
  /// Every route in draw order, present only when ranks changed.
  var ranked: [MapRoute]?
}

/// The surface's current routes by ID and their input order. Main thread only.
final class RouteStore {
  private(set) var byId: [String: MapRoute] = [:]
  private(set) var order: [String] = []

  /// Routes in input order.
  var routes: [MapRoute] { order.compactMap { byId[$0] } }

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

    for route in changes.set {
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
      let style = change.style
      let route = MapRoute(
        id: old.id, coordinates: old.coordinates, hitSlop: style.hitSlop, strokeColor: style.strokeColor,
        strokeWidth: style.strokeWidth, zIndex: style.zIndex, dashPattern: style.dashPattern,
        spans: style.spans, drag: style.drag
      )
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
