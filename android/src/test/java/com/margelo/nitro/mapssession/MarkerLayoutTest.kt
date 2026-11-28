package com.margelo.nitro.mapssession

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkerLayoutTest {
  private fun pin(id: String, x: Double = 100.0, y: Double = 100.0, zIndex: Double = 0.0, index: Int = 0) =
    MarkerLayout.Item(id, x, y, 28.0, 40.0, 0.5, 1.0, zIndex, index)

  @Test
  fun singleAndNonOverlappingMarkersStayAtZeroOffset() {
    val a = pin("a", 100.0, 100.0, index = 0)
    val b = pin("b", 128.0, 100.0, index = 1)
    val offsets = MarkerLayout.layout(listOf(a, b), margin = 4.0)
    assertEquals(MarkerLayout.ZERO, offsets["a"])
    assertEquals(MarkerLayout.ZERO, offsets["b"])
  }

  @Test
  fun twoOverlappingMarkersFormOneCenteredRowWithExactMargin() {
    val a = pin("a", 100.0, 100.0, zIndex = 2.0, index = 0)
    val b = pin("b", 100.0, 100.0, zIndex = 1.0, index = 1)
    val offsets = MarkerLayout.layout(listOf(b, a), margin = 4.0)
    // Width 28 + 4 + 28 = 60 => centers at 84 and 116 => dx = -16, +16; dy = 0.
    assertEquals(-16.0, offsets["a"]!!.dx, 1e-6)
    assertEquals(0.0, offsets["a"]!!.dy, 1e-6)
    assertEquals(16.0, offsets["b"]!!.dx, 1e-6)
    assertEquals(0.0, offsets["b"]!!.dy, 1e-6)
  }

  @Test
  fun growthSequenceFollowsMiddleBottomTopRepeat() {
    val items = (0 until 10).map { i -> pin("m$i", 100.0, 100.0, index = i) }
    val offsets = MarkerLayout.layout(items, margin = 4.0)

    // Middle row: m0, m1, m6, m9 (4 items) -> dy = 0
    for (id in listOf("m0", "m1", "m6", "m9")) {
      assertEquals("middle row $id", 0.0, offsets[id]!!.dy, 1e-6)
    }
    // Bottom row: m2, m3, m7 (3 items) -> dy = +44 (40 height + 4 margin)
    for (id in listOf("m2", "m3", "m7")) {
      assertEquals("bottom row $id", 44.0, offsets[id]!!.dy, 1e-6)
    }
    // Top row: m4, m5, m8 (3 items) -> dy = -44
    for (id in listOf("m4", "m5", "m8")) {
      assertEquals("top row $id", -44.0, offsets[id]!!.dy, 1e-6)
    }

    // Verify zero pairwise overlap and at least 4 pt separation between every pair of placed boxes.
    val placed = items.map { item ->
      val o = offsets[item.id]!!
      val x = item.x + o.dx
      val y = item.y + o.dy
      doubleArrayOf(x - 14.0, y - 40.0, x + 14.0, y)
    }
    for (i in placed.indices) {
      for (j in i + 1 until placed.size) {
        val a = placed[i]
        val b = placed[j]
        val gapX = maxOf(a[0] - b[2], b[0] - a[2])
        val gapY = maxOf(a[1] - b[3], b[1] - a[3])
        assertTrue("items $i and $j must be separated by >= 4pt", maxOf(gapX, gapY) >= 4.0 - 1e-6)
      }
    }
  }

  @Test
  fun spreadGroupMergesWithNearbyNeighborToPreventOverlap() {
    // Two 28pt pins at x=100 spread to [70..98] and [102..130].
    // A third pin at x=129 has original box [115..143], which does not overlap [86..114]
    // initially, but collides with the packed [102..130] box and must be merged and repacked.
    val items = listOf(
      pin("a", 100.0, 100.0, zIndex = 2.0, index = 0),
      pin("b", 100.0, 100.0, zIndex = 1.0, index = 1),
      pin("c", 129.0, 100.0, zIndex = 0.0, index = 2),
    )
    val offsets = MarkerLayout.layout(items, margin = 4.0)
    val placed = items.map { item ->
      val o = offsets[item.id]!!
      val x = item.x + o.dx
      val y = item.y + o.dy
      doubleArrayOf(x - 14.0, y - 40.0, x + 14.0, y)
    }
    for (i in placed.indices) {
      for (j in i + 1 until placed.size) {
        val a = placed[i]
        val b = placed[j]
        val gapX = maxOf(a[0] - b[2], b[0] - a[2])
        val gapY = maxOf(a[1] - b[3], b[1] - a[3])
        assertTrue("neighbor pair $i,$j must be separated by >= 4pt", maxOf(gapX, gapY) >= 4.0 - 1e-6)
      }
    }
  }

  @Test
  fun verticallyAlignedSparsePinsStayAtZeroOffset() {
    val items = (0 until 1000).map { i -> pin("v$i", x = 100.0, y = i * 50.0, index = i) }
    val offsets = MarkerLayout.layout(items, margin = 4.0)
    assertEquals(1000, offsets.size)
    for (i in items.indices) {
      assertEquals(MarkerLayout.ZERO, offsets[items[i].id])
    }
  }
}
