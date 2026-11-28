package com.margelo.nitro.mapssession

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Compact 3-row native screen-space grid layout for overlapping markers.
 *
 * Growth sequence per overlapping group (priority order: highest `zIndex`, then input `index`):
 * - 1: single item at its true coordinate
 * - 2: 2 in middle row
 * - 3–4: +2 in bottom row
 * - 5–6: +2 in top row
 * - 7+: +1 middle, +1 bottom, +1 top, repeating
 *
 * Uses a 2D spatial hash grid to find overlapping pairs without quadratic scans on sparse
 * layouts (including vertically or horizontally aligned columns/rows), and iteratively merges
 * and repacks any group whose packed bounds collide with a neighbor.
 *
 * All coordinates, dimensions, and offsets are in display points.
 */
internal object MarkerLayout {
  const val DEFAULT_MARGIN = 4.0
  private const val MIN_CELL_WIDTH = 28.0
  private const val MIN_CELL_HEIGHT = 40.0
  private const val MAX_CELL_SIZE = 128.0
  private const val MAX_CELL_SPAN = 4L

  class Item(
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
    val safeWidth: Double
    val safeHeight: Double
    val left: Double
    val top: Double
    val right: Double
    val bottom: Double

    init {
      safeWidth = if (width.isFinite() && width > 0.0) width else 0.0
      safeHeight = if (height.isFinite() && height > 0.0) height else 0.0
      left = x - anchorX * safeWidth
      top = y - anchorY * safeHeight
      right = left + safeWidth
      bottom = top + safeHeight
    }
  }

  data class Offset(val dx: Double, val dy: Double)

  val ZERO = Offset(0.0, 0.0)

  private val PRIORITY_COMPARATOR = Comparator<Item> { a, b ->
    val zCmp = b.zIndex.compareTo(a.zIndex)
    if (zCmp != 0) zCmp else a.index.compareTo(b.index)
  }

  /**
   * Computes screen-point offsets `(dx, dy)` for every item so overlapping markers spread into
   * a compact 3-row grid separated by `margin` display points between icon boxes.
   */
  fun layout(items: List<Item>, margin: Double = DEFAULT_MARGIN): Map<String, Offset> {
    if (items.isEmpty()) return emptyMap()
    if (items.size == 1) return mapOf(items[0].id to ZERO)

    val gap = if (margin.isFinite() && margin > 0.0) margin else 0.0
    val result = HashMap<String, Offset>(items.size)

    val finite = ArrayList<Item>(items.size)
    var maxW = 0.0
    var maxH = 0.0
    for (i in items.indices) {
      val item = items[i]
      if (item.x.isFinite() && item.y.isFinite()) {
        finite.add(item)
        if (item.safeWidth > maxW) maxW = item.safeWidth
        if (item.safeHeight > maxH) maxH = item.safeHeight
      } else {
        result[item.id] = ZERO
      }
    }

    val n = finite.size
    if (n <= 1) {
      if (n == 1) result[finite[0].id] = ZERO
      return result
    }

    // Priority order once up front: members collected in ascending index order are already sorted.
    finite.sortWith(PRIORITY_COMPARATOR)

    val cellW = max(min(maxW, MAX_CELL_SIZE), MIN_CELL_WIDTH)
    val cellH = max(min(maxH, MAX_CELL_SIZE), MIN_CELL_HEIGHT)

    val curLeft = DoubleArray(n) { finite[it].left }
    val curTop = DoubleArray(n) { finite[it].top }
    val curRight = DoubleArray(n) { finite[it].right }
    val curBottom = DoubleArray(n) { finite[it].bottom }
    val dx = DoubleArray(n)
    val dy = DoubleArray(n)

    val parent = IntArray(n) { it }
    val rank = IntArray(n)

    fun find(x: Int): Int {
      var r = x
      while (parent[r] != r) r = parent[r]
      var c = x
      while (parent[c] != r) {
        val next = parent[c]
        parent[c] = r
        c = next
      }
      return r
    }

    fun union(a: Int, b: Int): Boolean {
      val ra = find(a)
      val rb = find(b)
      if (ra == rb) return false
      when {
        rank[ra] < rank[rb] -> parent[ra] = rb
        rank[ra] > rank[rb] -> parent[rb] = ra
        else -> {
          parent[rb] = ra
          rank[ra]++
        }
      }
      return true
    }

    val dirtyRoot = BooleanArray(n)
    val grid = HashMap<Long, ArrayList<Int>>(n * 2)
    val large = ArrayList<Int>()
    val components = HashMap<Int, ArrayList<Int>>()

    // Each pass that merges at least one pair strictly reduces the component count (<= n - 1 passes).
    while (true) {
      var mergedAny = false
      for (i in 0 until n) dirtyRoot[i] = false
      grid.clear()
      large.clear()

      fun checkPair(a: Int, b: Int) {
        if (find(a) == find(b)) return
        if (curLeft[a] < curRight[b] && curRight[a] > curLeft[b] &&
          curTop[a] < curBottom[b] && curBottom[a] > curTop[b]
        ) {
          if (union(a, b)) {
            mergedAny = true
            dirtyRoot[find(a)] = true
          }
        }
      }

      for (i in 0 until n) {
        val x0 = floor(curLeft[i] / cellW).toLong()
        val x1 = floor(curRight[i] / cellW).toLong()
        val y0 = floor(curTop[i] / cellH).toLong()
        val y1 = floor(curBottom[i] / cellH).toLong()
        if (x1 - x0 > MAX_CELL_SPAN || y1 - y0 > MAX_CELL_SPAN) {
          large.add(i)
          continue
        }
        var cx = x0
        while (cx <= x1) {
          var cy = y0
          while (cy <= y1) {
            val key = cellKey(cx, cy)
            val bucket = grid.getOrPut(key) { ArrayList(4) }
            for (k in bucket.indices) {
              checkPair(i, bucket[k])
            }
            bucket.add(i)
            cy++
          }
          cx++
        }
      }

      for (li in large.indices) {
        val a = large[li]
        for (b in 0 until n) {
          if (a != b) checkPair(a, b)
        }
      }

      if (!mergedAny) break

      // Propagate dirty marks to final roots after chained unions in this pass.
      for (i in 0 until n) {
        if (dirtyRoot[i]) dirtyRoot[find(i)] = true
      }

      components.clear()
      for (i in 0 until n) {
        val root = find(i)
        if (dirtyRoot[root]) {
          components.getOrPut(root) { ArrayList() }.add(i)
        }
      }

      for (memberIndices in components.values) {
        if (memberIndices.size <= 1) continue
        placeGroup(finite, memberIndices, gap, dx, dy, curLeft, curTop, curRight, curBottom)
      }
    }

    for (i in 0 until n) {
      val ox = dx[i]
      val oy = dy[i]
      result[finite[i].id] = if (ox == 0.0 && oy == 0.0) ZERO else Offset(ox, oy)
    }

    return result
  }

  private fun cellKey(cx: Long, cy: Long): Long = (cx * 73856093L) xor (cy * 19349663L)

  private fun placeGroup(
    items: List<Item>,
    memberIndices: List<Int>,
    gap: Double,
    dx: DoubleArray,
    dy: DoubleArray,
    curLeft: DoubleArray,
    curTop: DoubleArray,
    curRight: DoubleArray,
    curBottom: DoubleArray,
  ) {
    val middle = ArrayList<Int>()
    val bottom = ArrayList<Int>()
    val top = ArrayList<Int>()

    for (k in memberIndices.indices) {
      val idx = memberIndices[k]
      when {
        k < 2 -> middle.add(idx)
        k < 4 -> bottom.add(idx)
        k < 6 -> top.add(idx)
        else -> when ((k - 6) % 3) {
          0 -> middle.add(idx)
          1 -> bottom.add(idx)
          else -> top.add(idx)
        }
      }
    }

    var sumCx = 0.0
    var sumCy = 0.0
    for (i in memberIndices.indices) {
      val item = items[memberIndices[i]]
      sumCx += (item.left + item.right) * 0.5
      sumCy += (item.top + item.bottom) * 0.5
    }
    val cx = sumCx / memberIndices.size
    val cy = sumCy / memberIndices.size

    val midH = maxHeight(items, middle)
    val midTop = cy - midH * 0.5
    val midBottom = cy + midH * 0.5
    placeRow(items, middle, cx, midTop, midH, gap, dx, dy, curLeft, curTop, curRight, curBottom)

    if (bottom.isNotEmpty()) {
      val botH = maxHeight(items, bottom)
      placeRow(items, bottom, cx, midBottom + gap, botH, gap, dx, dy, curLeft, curTop, curRight, curBottom)
    }
    if (top.isNotEmpty()) {
      val topH = maxHeight(items, top)
      placeRow(items, top, cx, midTop - gap - topH, topH, gap, dx, dy, curLeft, curTop, curRight, curBottom)
    }
  }

  private fun maxHeight(items: List<Item>, row: List<Int>): Double {
    var h = 0.0
    for (i in row.indices) h = max(h, items[row[i]].safeHeight)
    return h
  }

  private fun placeRow(
    items: List<Item>,
    row: List<Int>,
    cx: Double,
    rowTop: Double,
    rowH: Double,
    gap: Double,
    dx: DoubleArray,
    dy: DoubleArray,
    curLeft: DoubleArray,
    curTop: DoubleArray,
    curRight: DoubleArray,
    curBottom: DoubleArray,
  ) {
    var rowW = gap * (row.size - 1)
    for (i in row.indices) rowW += items[row[i]].safeWidth
    var cursorX = cx - rowW * 0.5
    for (i in row.indices) {
      val idx = row[i]
      val item = items[idx]
      val boxTop = rowTop + (rowH - item.safeHeight) * 0.5
      val targetX = cursorX + item.anchorX * item.safeWidth
      val targetY = boxTop + item.anchorY * item.safeHeight
      val ox = targetX - item.x
      val oy = targetY - item.y
      dx[idx] = ox
      dy[idx] = oy
      curLeft[idx] = cursorX
      curTop[idx] = boxTop
      curRight[idx] = cursorX + item.safeWidth
      curBottom[idx] = boxTop + item.safeHeight
      cursorX += item.safeWidth + gap
    }
  }
}
