package com.margelo.nitro.mapssession

/** What one `MarkerChanges` value changed, for the map and the drag coordinator. */
internal class MarkerDelta(
  val removed: List<String> = emptyList(),
  /** New and changed markers. `first` is the stored marker an existing ID replaces. */
  val set: List<Pair<MapMarker?, MapMarker>> = emptyList(),
  /** Every marker in draw order, present only when ranks changed. */
  val ranked: List<MapMarker>? = null,
) {
  val isEmpty: Boolean get() = removed.isEmpty() && set.isEmpty() && ranked == null
}

/** The surface's current markers; iteration order is input order. UI thread only. */
internal class MarkerStore {
  private var byId = LinkedHashMap<String, MapMarker>()

  /** A live view in input order; read it again after [apply] or [clear], which may replace it. */
  val markersById: Map<String, MapMarker> get() = byId
  val ids: Collection<String> get() = byId.keys

  fun apply(changes: MarkerChanges): MarkerDelta {
    var rerank = false

    val removed = ArrayList<String>()
    for (id in changes.remove) {
      if (byId.remove(id) != null) removed.add(id)
    }
    if (removed.isNotEmpty()) rerank = true

    val set = ArrayList<Pair<MapMarker?, MapMarker>>(changes.set.size)
    for (marker in changes.set) {
      val old = byId.put(marker.id, marker)
      if (old == null || old.zIndex != marker.zIndex) rerank = true
      set.add(old to marker)
    }

    changes.order?.let { order ->
      val reordered = LinkedHashMap<String, MapMarker>(byId.size)
      for (id in order) byId[id]?.let { reordered.putIfAbsent(id, it) }
      for ((id, marker) in byId) reordered.putIfAbsent(id, marker)
      byId = reordered
      rerank = true
    }

    return MarkerDelta(removed, set, if (rerank) markersInOrder(byId.values) else null)
  }

  /** Every marker as new, for a freshly created map. */
  fun full(): MarkerDelta {
    val markers = byId.values.toList()
    return MarkerDelta(set = markers.map { null to it }, ranked = markersInOrder(markers))
  }

  fun clear() {
    byId = LinkedHashMap()
  }
}

/** Markers by `zIndex`; input order breaks ties, which the SDK does not guarantee for equal floats. */
internal fun markersInOrder(items: Collection<MapMarker>): List<MapMarker> {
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
