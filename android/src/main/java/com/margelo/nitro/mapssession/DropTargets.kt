package com.margelo.nitro.mapssession

import kotlin.math.hypot
import kotlin.math.max

/**
 * Hit-testing and priority ordering for eligible drop-target markers during a drag.
 *
 * All coordinates and dimensions are in display points.
 */
internal object DropTargets {
  /** Placeholder default pin size in display points when no custom image is loaded (to be measured on device). */
  const val DEFAULT_PIN_WIDTH = 28.0
  const val DEFAULT_PIN_HEIGHT = 40.0

  data class Candidate(
    val id: String,
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
    val anchorX: Double = 0.5,
    val anchorY: Double = 1.0,
    val zIndex: Double = 0.0,
    val index: Int = 0,
  )

  data class Match(
    val target: Candidate?,
    val markerIds: List<String>,
  )

  private data class Hit(
    val candidate: Candidate,
    val distance: Double,
  )

  /**
   * Finds every candidate whose icon bounds, grown by `max(0, radius)` in all directions,
   * contains `(px, py)`.
   *
   * Ordering: highest `zIndex` first, then nearest to `(px, py)` by coordinate distance,
   * then input `index`.
   */
  fun find(candidates: List<Candidate>, px: Double, py: Double, radius: Double): Match {
    if (candidates.isEmpty()) return Match(null, emptyList())
    val pad = if (radius.isFinite() && radius > 0.0) radius else 0.0
    val hits = mutableListOf<Hit>()
    for (candidate in candidates) {
      val width = if (candidate.width.isFinite() && candidate.width > 0.0) candidate.width else 0.0
      val height = if (candidate.height.isFinite() && candidate.height > 0.0) candidate.height else 0.0
      val left = candidate.x - candidate.anchorX * width
      val top = candidate.y - candidate.anchorY * height
      val right = left + width
      val bottom = top + height

      val dx = max(left - px, max(0.0, px - right))
      val dy = max(top - py, max(0.0, py - bottom))
      if (hypot(dx, dy) <= pad) {
        val distance = hypot(candidate.x - px, candidate.y - py)
        hits.add(Hit(candidate, distance))
      }
    }
    if (hits.isEmpty()) return Match(null, emptyList())
    hits.sortWith(
      compareByDescending<Hit> { it.candidate.zIndex }
        .thenBy { it.distance }
        .thenBy { it.candidate.index },
    )
    return Match(hits[0].candidate, hits.map { it.candidate.id })
  }
}
