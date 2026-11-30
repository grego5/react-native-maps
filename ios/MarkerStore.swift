import CoreLocation

/// A marker with Swift-owned fields. Nitro's `MapMarker` is a C++ struct whose getters convert on every read,
/// so the store converts each marker once.
struct StoredMarker {
  let id: String
  let coordinate: CLLocationCoordinate2D
  let title: String?
  /// The callout's second line.
  let description: String?
  let image: MarkerImages.Key?
  let hoverImage: MarkerImages.Key?
  /// The image point placed on the coordinate, as fractions of the image size.
  let anchorPoint: CGPoint
  let hoverAnchorPoint: CGPoint?
  let zIndex: Double?
  let dropTarget: Bool

  init(_ marker: MapMarker) {
    id = marker.id
    coordinate = marker.coordinate.location
    title = marker.title
    description = marker.description
    image = marker.image.map(MarkerImages.Key.init)
    hoverImage = marker.hoverImage.map(MarkerImages.Key.init)
    anchorPoint = marker.anchor.map { CGPoint(x: $0.x, y: $0.y) } ?? CGPoint(x: 0.5, y: 1)
    hoverAnchorPoint = marker.hoverAnchor.map { CGPoint(x: $0.x, y: $0.y) }
    zIndex = marker.zIndex
    dropTarget = marker.dropTarget == true
  }
}

/// What one `MarkerChanges` value changed, for presenters and the drag gesture.
struct MarkerDelta {
  var removed: [String] = []
  /// New and changed markers. `old` is the stored marker an existing ID replaces.
  var set: [(old: StoredMarker?, new: StoredMarker)] = []
  /// Every marker in draw order, present only when ranks changed.
  var ranked: [StoredMarker]?

  var isEmpty: Bool { removed.isEmpty && set.isEmpty && ranked == nil }
}

/// The surface's current markers by ID and their input order. Main thread only.
final class MarkerStore {
  private(set) var byId: [String: StoredMarker] = [:]
  private(set) var order: [String] = []

  /// Markers in input order.
  var markers: [StoredMarker] { order.compactMap { byId[$0] } }

  func apply(_ changes: MarkerChanges) -> MarkerDelta {
    var delta = MarkerDelta()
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
      let marker = StoredMarker(input)
      let old = byId.updateValue(marker, forKey: marker.id)
      if let old {
        if old.zIndex != marker.zIndex { rerank = true }
      } else {
        order.append(marker.id)
        rerank = true
      }
      delta.set.append((old: old, new: marker))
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

    if rerank { delta.ranked = orderedMarkers(markers) }
    return delta
  }

  /// Every marker as new, for a freshly created presenter.
  func full() -> MarkerDelta {
    let markers = markers
    return MarkerDelta(set: markers.map { (old: nil, new: $0) }, ranked: orderedMarkers(markers))
  }

  func removeAll() {
    byId.removeAll()
    order.removeAll()
  }
}
