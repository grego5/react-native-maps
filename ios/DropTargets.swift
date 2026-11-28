import Foundation

/// Hit-testing and priority ordering for eligible drop-target markers during a drag.
///
/// All coordinates and dimensions are in display points.
enum DropTargets {
  /// Placeholder default pin size in display points when no custom image is loaded (to be measured on device).
  static let defaultPinWidth: Double = 28
  static let defaultPinHeight: Double = 40

  struct Candidate {
    let id: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let anchorX: Double
    let anchorY: Double
    let zIndex: Double
    let index: Int

    init(
      id: String,
      x: Double,
      y: Double,
      width: Double,
      height: Double,
      anchorX: Double = 0.5,
      anchorY: Double = 1.0,
      zIndex: Double = 0.0,
      index: Int = 0
    ) {
      self.id = id
      self.x = x
      self.y = y
      self.width = width
      self.height = height
      self.anchorX = anchorX
      self.anchorY = anchorY
      self.zIndex = zIndex
      self.index = index
    }
  }

  struct Match {
    let target: Candidate?
    let markerIds: [String]
  }

  /// Finds every candidate whose icon bounds, grown by `max(0, radius)` in all directions,
  /// contains `(px, py)`.
  ///
  /// Ordering: highest `zIndex` first, then nearest to `(px, py)` by coordinate distance,
  /// then input `index`.
  static func find(candidates: [Candidate], px: Double, py: Double, radius: Double) -> Match {
    guard !candidates.isEmpty else { return Match(target: nil, markerIds: []) }
    let pad = (radius.isFinite && radius > 0) ? radius : 0
    var hits: [(candidate: Candidate, distance: Double)] = []
    hits.reserveCapacity(candidates.count)
    for candidate in candidates {
      let width = (candidate.width.isFinite && candidate.width > 0) ? candidate.width : 0
      let height = (candidate.height.isFinite && candidate.height > 0) ? candidate.height : 0
      let left = candidate.x - candidate.anchorX * width
      let top = candidate.y - candidate.anchorY * height
      let right = left + width
      let bottom = top + height

      let dx = max(left - px, max(0, px - right))
      let dy = max(top - py, max(0, py - bottom))
      if hypot(dx, dy) <= pad {
        let distance = hypot(candidate.x - px, candidate.y - py)
        hits.append((candidate, distance))
      }
    }
    guard !hits.isEmpty else { return Match(target: nil, markerIds: []) }
    hits.sort { lhs, rhs in
      if lhs.candidate.zIndex != rhs.candidate.zIndex {
        return lhs.candidate.zIndex > rhs.candidate.zIndex
      }
      if lhs.distance != rhs.distance {
        return lhs.distance < rhs.distance
      }
      return lhs.candidate.index < rhs.candidate.index
    }
    return Match(target: hits[0].candidate, markerIds: hits.map { $0.candidate.id })
  }
}
