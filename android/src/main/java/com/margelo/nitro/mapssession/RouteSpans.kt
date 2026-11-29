package com.margelo.nitro.mapssession

/** One colored stretch of a route over coordinate-index positions. `color` is -1 for the base `strokeColor`, otherwise the span's index. */
internal data class ColorRun(val start: Double, val end: Double, val color: Int)

/**
 * Runs covering `0..pointCount - 1`, with the rules of the iOS `RouteSpans.runs`. Starts are clamped to the
 * route; a start not above the previous kept start is dropped. Zero-length runs are omitted, and no starts
 * give one base run.
 */
internal fun colorRuns(starts: DoubleArray, pointCount: Int): List<ColorRun> {
  if (pointCount < 2) return emptyList()
  val end = (pointCount - 1).toDouble()
  val keptStarts = ArrayList<Double>(starts.size)
  val keptColors = ArrayList<Int>(starts.size)
  for (index in starts.indices) {
    val raw = starts[index]
    if (raw.isNaN()) continue
    val start = raw.coerceIn(0.0, end)
    if (keptStarts.isNotEmpty() && start <= keptStarts.last()) continue
    keptStarts.add(start)
    keptColors.add(index)
  }
  val runs = ArrayList<ColorRun>(keptStarts.size + 1)
  val firstStart = keptStarts.firstOrNull() ?: end
  if (firstStart > 0.0) runs.add(ColorRun(0.0, firstStart, -1))
  for (position in keptStarts.indices) {
    val start = keptStarts[position]
    val stop = if (position + 1 < keptStarts.size) keptStarts[position + 1] else end
    if (stop > start) runs.add(ColorRun(start, stop, keptColors[position]))
  }
  return runs
}
