package com.margelo.nitro.mapssession

/** What one `RouteChanges` value changed, for the map and the drag coordinator. */
internal class RouteDelta(
  val removed: List<String> = emptyList(),
  /** New routes and routes with new geometry. `first` is the stored route an existing ID replaces. */
  val geometry: List<Pair<MapRoute?, MapRoute>> = emptyList(),
  val restyled: List<Pair<MapRoute, MapRoute>> = emptyList(),
  /** Every route in draw order, present only when ranks changed. */
  val ranked: List<MapRoute>? = null,
) {
  /** True when the route with [id] was removed, got new geometry, or was restyled. */
  fun touches(id: String): Boolean =
    id in removed || geometry.any { it.second.id == id } || restyled.any { it.second.id == id }

  /** Removed and new-geometry routes may change the preview image set; a restyle only when it changes an image. */
  val changesPreviewImages: Boolean
    get() = removed.isNotEmpty() || geometry.isNotEmpty() || restyled.any { (old, new) ->
      old.drag?.preview?.image != new.drag?.preview?.image ||
        old.drag?.preview?.hoverImage != new.drag?.preview?.hoverImage
    }
}

/** The surface's current routes; iteration order is input order. UI thread only. */
internal class RouteStore {
  private var byId = LinkedHashMap<String, MapRoute>()

  /** A live view in input order; read it again after [apply] or [clear], which may replace it. */
  val routesById: Map<String, MapRoute> get() = byId
  val ids: Collection<String> get() = byId.keys

  fun apply(changes: RouteChanges): RouteDelta {
    var rerank = false

    val removed = ArrayList<String>()
    for (id in changes.remove) {
      if (byId.remove(id) != null) removed.add(id)
    }
    if (removed.isNotEmpty()) rerank = true

    val geometry = ArrayList<Pair<MapRoute?, MapRoute>>(changes.set.size)
    for (route in changes.set) {
      val old = byId.put(route.id, route)
      if (old == null || old.zIndex != route.zIndex) rerank = true
      geometry.add(old to route)
    }

    val restyled = ArrayList<Pair<MapRoute, MapRoute>>(changes.restyle.size)
    for (change in changes.restyle) {
      val old = byId[change.id] ?: continue
      val style = change.style
      val route = MapRoute(
        old.id, old.coordinates, style.hitSlop, style.strokeColor, style.strokeWidth, style.zIndex,
        style.dashPattern, style.spans, style.drag,
      )
      byId[change.id] = route
      if (old.zIndex != route.zIndex) rerank = true
      restyled.add(old to route)
    }

    changes.order?.let { order ->
      val reordered = LinkedHashMap<String, MapRoute>(byId.size)
      for (id in order) byId[id]?.let { reordered.putIfAbsent(id, it) }
      for ((id, route) in byId) reordered.putIfAbsent(id, route)
      byId = reordered
      rerank = true
    }

    return RouteDelta(removed, geometry, restyled, if (rerank) routesInOrder(byId.values) else null)
  }

  /** Every route as new, for a freshly created map. */
  fun full(): RouteDelta {
    val routes = byId.values.toList()
    return RouteDelta(geometry = routes.map { null to it }, ranked = routesInOrder(routes))
  }

  fun clear() {
    byId = LinkedHashMap()
  }
}

/** Routes by `zIndex`; input order breaks ties. */
internal fun routesInOrder(items: Collection<MapRoute>): List<MapRoute> {
  var sorted = true
  var prev = Double.NEGATIVE_INFINITY
  for (item in items) {
    val z = item.zIndex ?: 0.0
    if (z < prev) {
      sorted = false
      break
    }
    prev = z
  }
  return if (sorted) items.toList() else items.sortedBy { it.zIndex ?: 0.0 }
}
