package com.margelo.nitro.mapssession

/** One colored stretch of a route over coordinate-index positions. `color` is -1 for the base `strokeColor`, otherwise the span's index. */
internal data class ColorRun(val start: Double, val end: Double, val color: Int)

internal fun colorRuns(starts: DoubleArray, pointCount: Int): List<ColorRun> = colorRuns(starts.size, pointCount) { starts[it] }

/**
 * Runs covering `0..pointCount - 1` for `count` starts read by `startAt`, with the rules of the iOS
 * `RouteSpans.runs`. Starts are clamped to the route; a start not above the previous kept start is dropped.
 * Zero-length runs are omitted, and no starts give one base run.
 */
internal inline fun colorRuns(count: Int, pointCount: Int, startAt: (Int) -> Double): List<ColorRun> {
  if (pointCount < 2) return emptyList()
  val end = (pointCount - 1).toDouble()
  val runs = ArrayList<ColorRun>(count + 1)
  // The open run; `kept` is the last kept start, below every clamped start until one is kept.
  var openStart = 0.0
  var openColor = -1
  var kept = -1.0
  for (index in 0 until count) {
    val raw = startAt(index)
    if (raw.isNaN()) continue
    val start = raw.coerceIn(0.0, end)
    if (start <= kept) continue
    if (start > openStart) runs.add(ColorRun(openStart, start, openColor))
    openStart = start
    openColor = index
    kept = start
  }
  if (end > openStart) runs.add(ColorRun(openStart, end, openColor))
  return runs
}
