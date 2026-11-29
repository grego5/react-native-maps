package com.margelo.nitro.mapssession

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RouteSpansTest {
  private fun runs(starts: DoubleArray, count: Int) = colorRuns(starts, count)

  @Test
  fun noSpansIsOneBaseRun() {
    assertEquals(listOf(ColorRun(0.0, 4.0, -1)), runs(doubleArrayOf(), 5))
  }

  @Test
  fun spanInsideRoute() {
    assertEquals(listOf(ColorRun(0.0, 2.0, -1), ColorRun(2.0, 4.0, 0)), runs(doubleArrayOf(2.0), 5))
  }

  @Test
  fun spanAtZeroAndFractionalStart() {
    assertEquals(listOf(ColorRun(0.0, 1.5, 0), ColorRun(1.5, 3.0, 1)), runs(doubleArrayOf(0.0, 1.5), 4))
  }

  @Test
  fun outOfOrderAndOutOfRangeStarts() {
    assertEquals(
      listOf(ColorRun(0.0, 1.0, -1), ColorRun(1.0, 2.0, 0), ColorRun(2.0, 3.0, 2)),
      runs(doubleArrayOf(1.0, 0.5, 2.0), 4),
    )
    assertEquals(listOf(ColorRun(0.0, 2.0, 0)), runs(doubleArrayOf(-3.0), 3))
    assertEquals(listOf(ColorRun(0.0, 1.0, -1), ColorRun(1.0, 2.0, 0)), runs(doubleArrayOf(1.0, 9.0), 3))
    assertEquals(listOf(ColorRun(0.0, 1.0, -1), ColorRun(1.0, 2.0, 0)), runs(doubleArrayOf(1.0, 1.0), 3))
    assertEquals(listOf(ColorRun(0.0, 1.0, -1), ColorRun(1.0, 2.0, 1)), runs(doubleArrayOf(Double.NaN, 1.0), 3))
  }

  @Test
  fun runsCoverTheRouteWithPositiveLengths() {
    val cases = listOf(
      doubleArrayOf() to 2,
      doubleArrayOf(2.0) to 5,
      doubleArrayOf(0.0, 1.5) to 4,
      doubleArrayOf(1.0, 0.5, 2.0) to 4,
      doubleArrayOf(-1.0, 0.0, 7.0, 3.25, 3.5) to 6,
      doubleArrayOf(4.0) to 5,
    )
    for ((starts, count) in cases) {
      val result = runs(starts, count)
      assertEquals((count - 1).toDouble(), result.sumOf { it.end - it.start }, 1e-9)
      assertTrue(result.all { it.end > it.start })
    }
  }

  @Test
  fun tooFewPoints() {
    assertEquals(emptyList<ColorRun>(), runs(doubleArrayOf(1.0), 1))
    assertEquals(emptyList<ColorRun>(), runs(doubleArrayOf(), 0))
  }
}
