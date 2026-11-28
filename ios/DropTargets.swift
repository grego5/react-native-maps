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
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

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
      let w = (width.isFinite && width > 0) ? width : 0
      let h = (height.isFinite && height > 0) ? height : 0
      let l = x - anchorX * w
      let t = y - anchorY * h
      self.left = l
      self.top = t
      self.right = l + w
      self.bottom = t + h
    }
  }

  struct Match {
    let target: Candidate?
    let markerIds: [String]
  }

  static let emptyMatch = Match(target: nil, markerIds: [])

  /// Finds every candidate whose icon bounds, grown by `max(0, radius)` in all directions,
  /// contains `(px, py)`.
  ///
  /// Ordering: highest `zIndex` first, then nearest to `(px, py)` by coordinate distance,
  /// then input `index`.
  static func find(
    candidates: [Candidate],
    px: Double,
    py: Double,
    radius: Double
  ) -> Match {
    guard !candidates.isEmpty, px.isFinite, py.isFinite else { return emptyMatch }
    let pad = (radius.isFinite && radius > 0) ? radius : 0
    let padSq = pad * pad

    var first: (candidate: Candidate, distanceSq: Double)?
    var hits: [(candidate: Candidate, distanceSq: Double)]?

    for candidate in candidates {
      let dx = max(candidate.left - px, max(0, px - candidate.right))
      guard dx <= pad else { continue }
      let dy = max(candidate.top - py, max(0, py - candidate.bottom))
      guard dy <= pad else { continue }
      if dx * dx + dy * dy <= padSq {
        let cx = candidate.x - px
        let cy = candidate.y - py
        let distanceSq = cx * cx + cy * cy
        if let existing = first {
          if hits == nil { hits = [existing] }
          hits?.append((candidate, distanceSq))
        } else {
          first = (candidate, distanceSq)
        }
      }
    }

    guard let single = first else { return emptyMatch }
    guard var multi = hits else {
      return Match(target: single.candidate, markerIds: [single.candidate.id])
    }
    multi.sort { lhs, rhs in
      isBetter(lhs.candidate, lhs.distanceSq, than: rhs.candidate, rhs.distanceSq)
    }
    return Match(target: multi[0].candidate, markerIds: multi.map(\.candidate.id))
  }

  private static func isBetter(
    _ a: Candidate, _ aDistSq: Double,
    than b: Candidate, _ bDistSq: Double
  ) -> Bool {
    if a.zIndex != b.zIndex { return a.zIndex > b.zIndex }
    if aDistSq != bDistSq { return aDistSq < bDistSq }
    return a.index < b.index
  }
}
