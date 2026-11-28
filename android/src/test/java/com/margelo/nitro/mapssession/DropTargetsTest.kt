package com.margelo.nitro.mapssession

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DropTargetsTest {
  @Test
  fun emptyCandidatesReturnsNoMatch() {
    val result = DropTargets.find(emptyList(), 100.0, 100.0, 20.0)
    assertNull(result.target)
    assertEquals(emptyList<String>(), result.markerIds)
  }

  @Test
  fun hitsIconBoundsWithDefaultBottomCenterAnchor() {
    // Bottom-center anchor at (100, 100), 28x40 => x in [86, 114], y in [60, 100].
    val pin = DropTargets.Candidate(
      id = "a",
      x = 100.0,
      y = 100.0,
      width = DropTargets.DEFAULT_PIN_WIDTH,
      height = DropTargets.DEFAULT_PIN_HEIGHT,
    )
    assertEquals("a", DropTargets.find(listOf(pin), 100.0, 80.0, 0.0).target?.id)
    assertEquals("a", DropTargets.find(listOf(pin), 86.0, 60.0, 0.0).target?.id)
    assertNull(DropTargets.find(listOf(pin), 100.0, 59.0, 0.0).target)
    assertNull(DropTargets.find(listOf(pin), 100.0, 101.0, 0.0).target)
  }

  @Test
  fun hitsIconBoundsWithCenteredAnchor() {
    // Centered anchor at (100, 100), 20x20 => x in [90, 110], y in [90, 110].
    val dot = DropTargets.Candidate(
      id = "dot",
      x = 100.0,
      y = 100.0,
      width = 20.0,
      height = 20.0,
      anchorX = 0.5,
      anchorY = 0.5,
    )
    assertEquals("dot", DropTargets.find(listOf(dot), 90.0, 110.0, 0.0).target?.id)
    assertNull(DropTargets.find(listOf(dot), 100.0, 89.0, 0.0).target)
  }

  @Test
  fun dropRadiusExpandsIconBoundsUniformly() {
    // Centered 20x20 => [90, 110] x [90, 110]; radius 10 reaches (120, 100) but not diagonal corner (118, 118).
    val dot = DropTargets.Candidate(
      id = "dot",
      x = 100.0,
      y = 100.0,
      width = 20.0,
      height = 20.0,
      anchorX = 0.5,
      anchorY = 0.5,
    )
    assertEquals("dot", DropTargets.find(listOf(dot), 120.0, 100.0, 10.0).target?.id)
    assertNull(DropTargets.find(listOf(dot), 121.0, 100.0, 10.0).target)
    // Corner (110, 110) to (118, 118) is hypot(8, 8) ≈ 11.31 > 10.
    assertNull(DropTargets.find(listOf(dot), 118.0, 118.0, 10.0).target)
    // Corner (110, 110) to (117, 117) is hypot(7, 7) ≈ 9.90 <= 10.
    assertEquals("dot", DropTargets.find(listOf(dot), 117.0, 117.0, 10.0).target?.id)
  }

  @Test
  fun highestZIndexWinsOverCloserMarker() {
    val closeLow = DropTargets.Candidate("close", 100.0, 100.0, 20.0, 20.0, 0.5, 0.5, zIndex = 1.0, index = 0)
    val farHigh = DropTargets.Candidate("high", 112.0, 100.0, 20.0, 20.0, 0.5, 0.5, zIndex = 5.0, index = 1)
    val result = DropTargets.find(listOf(closeLow, farHigh), 100.0, 100.0, 10.0)
    assertEquals("high", result.target?.id)
    assertEquals(listOf("high", "close"), result.markerIds)
  }

  @Test
  fun equalZIndexBreaksTiesByNearestThenInputOrder() {
    val first = DropTargets.Candidate("first", 100.0, 100.0, 20.0, 20.0, 0.5, 0.5, zIndex = 2.0, index = 0)
    val second = DropTargets.Candidate("second", 100.0, 100.0, 20.0, 20.0, 0.5, 0.5, zIndex = 2.0, index = 1)
    val farther = DropTargets.Candidate("farther", 106.0, 100.0, 20.0, 20.0, 0.5, 0.5, zIndex = 2.0, index = 2)
    val result = DropTargets.find(listOf(farther, second, first), 100.0, 100.0, 10.0)
    assertEquals("first", result.target?.id)
    assertEquals(listOf("first", "second", "farther"), result.markerIds)
  }

  @Test
  fun negativeOrNonFiniteRadiusTreatedAsZero() {
    val dot = DropTargets.Candidate("dot", 100.0, 100.0, 20.0, 20.0, 0.5, 0.5)
    assertEquals("dot", DropTargets.find(listOf(dot), 100.0, 100.0, -5.0).target?.id)
    assertNull(DropTargets.find(listOf(dot), 111.0, 100.0, -5.0).target)
    assertNull(DropTargets.find(listOf(dot), 111.0, 100.0, Double.NaN).target)
  }
}
