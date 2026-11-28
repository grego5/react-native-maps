package com.margelo.nitro.mapssession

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
  ) {
    val left: Double
    val top: Double
    val right: Double
    val bottom: Double

    init {
      val w = if (width.isFinite() && width > 0.0) width else 0.0
      val h = if (height.isFinite() && height > 0.0) height else 0.0
      left = x - anchorX * w
      top = y - anchorY * h
      right = left + w
      bottom = top + h
    }
  }

  data class Match(
    val target: Candidate?,
    val markerIds: List<String>,
  )

  val EMPTY_MATCH = Match(null, emptyList())

  private class Hit(
    val candidate: Candidate,
    val distanceSq: Double,
  )

  private val HIT_COMPARATOR = Comparator<Hit> { a, b ->
    val zCmp = b.candidate.zIndex.compareTo(a.candidate.zIndex)
    if (zCmp != 0) return@Comparator zCmp
    val dCmp = a.distanceSq.compareTo(b.distanceSq)
    if (dCmp != 0) return@Comparator dCmp
    a.candidate.index.compareTo(b.candidate.index)
  }

  /**
   * Finds every candidate whose icon bounds, grown by `max(0, radius)` in all directions,
   * contains `(px, py)`.
   *
   * Ordering: highest `zIndex` first, then nearest to `(px, py)` by coordinate distance,
   * then input `index`.
   */
  fun find(
    candidates: List<Candidate>,
    px: Double,
    py: Double,
    radius: Double,
  ): Match {
    if (candidates.isEmpty() || !px.isFinite() || !py.isFinite()) return EMPTY_MATCH
    val pad = if (radius.isFinite() && radius > 0.0) radius else 0.0
    val padSq = pad * pad

    var firstCandidate: Candidate? = null
    var firstDistSq = 0.0
    var hits: ArrayList<Hit>? = null

    for (i in candidates.indices) {
      val candidate = candidates[i]
      val dx = max(candidate.left - px, max(0.0, px - candidate.right))
      if (!(dx <= pad)) continue
      val dy = max(candidate.top - py, max(0.0, py - candidate.bottom))
      if (!(dy <= pad)) continue
      if (dx * dx + dy * dy <= padSq) {
        val cx = candidate.x - px
        val cy = candidate.y - py
        val distSq = cx * cx + cy * cy
        if (firstCandidate == null) {
          firstCandidate = candidate
          firstDistSq = distSq
        } else {
          val list = hits ?: ArrayList<Hit>(4).also {
            it.add(Hit(firstCandidate!!, firstDistSq))
            hits = it
          }
          list.add(Hit(candidate, distSq))
        }
      }
    }

    val single = firstCandidate ?: return EMPTY_MATCH
    val multi = hits ?: return Match(single, listOf(single.id))
    multi.sortWith(HIT_COMPARATOR)
    return Match(multi[0].candidate, List(multi.size) { multi[it].candidate.id })
  }
}
