import Foundation

/// Compact 3-row native screen-space grid layout for overlapping markers.
///
/// Growth sequence per overlapping group (priority order: highest `zIndex`, then input `index`):
/// - 1: single item at its true coordinate
/// - 2: 2 in middle row
/// - 3–4: +2 in bottom row
/// - 5–6: +2 in top row
/// - 7+: +1 middle, +1 bottom, +1 top, repeating
///
/// Uses a 2D spatial hash grid to find overlapping pairs without quadratic scans on sparse
/// layouts (including vertically or horizontally aligned columns/rows), and iteratively merges
/// and repacks any group whose packed bounds collide with a neighbor.
///
/// All coordinates, dimensions, and offsets are in display points.
enum MarkerLayout {
  static let defaultMargin: Double = 4.0
  private static let minCellWidth: Double = 28.0
  private static let minCellHeight: Double = 40.0
  private static let maxCellSize: Double = 128.0
  private static let maxCellSpan: Int64 = 4

  struct Item {
    let id: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let anchorX: Double
    let anchorY: Double
    let zIndex: Double
    let index: Int
    let safeWidth: Double
    let safeHeight: Double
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
      self.safeWidth = w
      self.safeHeight = h
      let l = x - anchorX * w
      let t = y - anchorY * h
      self.left = l
      self.top = t
      self.right = l + w
      self.bottom = t + h
    }
  }

  struct Offset: Equatable {
    let dx: Double
    let dy: Double
  }

  static let zero = Offset(dx: 0, dy: 0)

  /// Computes screen-point offsets `(dx, dy)` for every item so overlapping markers spread into
  /// a compact 3-row grid separated by `margin` display points between icon boxes.
  static func layout(_ items: [Item], margin: Double = defaultMargin) -> [String: Offset] {
    guard !items.isEmpty else { return [:] }
    if items.count == 1 { return [items[0].id: zero] }

    let gap = (margin.isFinite && margin > 0) ? margin : 0
    var result = [String: Offset](minimumCapacity: items.count)

    var finite: [Item] = []
    finite.reserveCapacity(items.count)
    var maxW = 0.0
    var maxH = 0.0
    for item in items {
      if item.x.isFinite && item.y.isFinite {
        finite.append(item)
        if item.safeWidth > maxW { maxW = item.safeWidth }
        if item.safeHeight > maxH { maxH = item.safeHeight }
      } else {
        result[item.id] = zero
      }
    }

    let n = finite.count
    if n <= 1 {
      if n == 1 { result[finite[0].id] = zero }
      return result
    }

    // Priority order once up front: members collected in ascending index order are already sorted.
    finite.sort(by: higherPriority)

    let cellW = max(min(maxW, maxCellSize), minCellWidth)
    let cellH = max(min(maxH, maxCellSize), minCellHeight)

    var curLeft = finite.map(\.left)
    var curTop = finite.map(\.top)
    var curRight = finite.map(\.right)
    var curBottom = finite.map(\.bottom)
    var dx = [Double](repeating: 0, count: n)
    var dy = [Double](repeating: 0, count: n)

    var parent = Array(0..<n)
    var rank = [Int](repeating: 0, count: n)

    func find(_ x: Int) -> Int {
      var r = x
      while parent[r] != r { r = parent[r] }
      var c = x
      while parent[c] != r {
        let next = parent[c]
        parent[c] = r
        c = next
      }
      return r
    }

    func union(_ a: Int, _ b: Int) -> Bool {
      let ra = find(a)
      let rb = find(b)
      if ra == rb { return false }
      if rank[ra] < rank[rb] {
        parent[ra] = rb
      } else if rank[ra] > rank[rb] {
        parent[rb] = ra
      } else {
        parent[rb] = ra
        rank[ra] += 1
      }
      return true
    }

    var dirtyRoot = [Bool](repeating: false, count: n)
    var grid = [Int64: [Int]](minimumCapacity: n * 2)
    var large: [Int] = []
    var components: [Int: [Int]] = [:]

    while true {
      var mergedAny = false
      for i in 0..<n { dirtyRoot[i] = false }
      grid.removeAll(keepingCapacity: true)
      large.removeAll(keepingCapacity: true)

      func checkPair(_ a: Int, _ b: Int) {
        if find(a) == find(b) { return }
        if curLeft[a] < curRight[b] && curRight[a] > curLeft[b] &&
           curTop[a] < curBottom[b] && curBottom[a] > curTop[b] {
          if union(a, b) {
            mergedAny = true
            dirtyRoot[find(a)] = true
          }
        }
      }

      for i in 0..<n {
        let x0 = Int64(floor(curLeft[i] / cellW))
        let x1 = Int64(floor(curRight[i] / cellW))
        let y0 = Int64(floor(curTop[i] / cellH))
        let y1 = Int64(floor(curBottom[i] / cellH))
        if x1 &- x0 > maxCellSpan || y1 &- y0 > maxCellSpan {
          large.append(i)
          continue
        }
        var cx = x0
        while cx <= x1 {
          var cy = y0
          while cy <= y1 {
            let key = cellKey(cx, cy)
            if let bucket = grid[key] {
              for other in bucket { checkPair(i, other) }
            }
            grid[key, default: []].append(i)
            cy &+= 1
          }
          cx &+= 1
        }
      }

      for a in large {
        for b in 0..<n where a != b {
          checkPair(a, b)
        }
      }

      if !mergedAny { break }

      for i in 0..<n where dirtyRoot[i] {
        dirtyRoot[find(i)] = true
      }

      components.removeAll(keepingCapacity: true)
      for i in 0..<n {
        let root = find(i)
        if dirtyRoot[root] {
          components[root, default: []].append(i)
        }
      }

      for memberIndices in components.values where memberIndices.count > 1 {
        placeGroup(
          items: finite,
          memberIndices: memberIndices,
          gap: gap,
          dx: &dx,
          dy: &dy,
          curLeft: &curLeft,
          curTop: &curTop,
          curRight: &curRight,
          curBottom: &curBottom
        )
      }
    }

    for i in 0..<n {
      let ox = dx[i]
      let oy = dy[i]
      result[finite[i].id] = (ox == 0 && oy == 0) ? zero : Offset(dx: ox, dy: oy)
    }

    return result
  }

  private static func cellKey(_ cx: Int64, _ cy: Int64) -> Int64 {
    (cx &* 73_856_093) ^ (cy &* 19_349_663)
  }

  private static func higherPriority(_ a: Item, _ b: Item) -> Bool {
    if a.zIndex != b.zIndex { return a.zIndex > b.zIndex }
    return a.index < b.index
  }

  private static func placeGroup(
    items: [Item],
    memberIndices: [Int],
    gap: Double,
    dx: inout [Double],
    dy: inout [Double],
    curLeft: inout [Double],
    curTop: inout [Double],
    curRight: inout [Double],
    curBottom: inout [Double]
  ) {
    var middle: [Int] = []
    var bottom: [Int] = []
    var top: [Int] = []

    for (k, idx) in memberIndices.enumerated() {
      if k < 2 {
        middle.append(idx)
      } else if k < 4 {
        bottom.append(idx)
      } else if k < 6 {
        top.append(idx)
      } else {
        switch (k - 6) % 3 {
        case 0: middle.append(idx)
        case 1: bottom.append(idx)
        default: top.append(idx)
        }
      }
    }

    var sumCx = 0.0
    var sumCy = 0.0
    for idx in memberIndices {
      let item = items[idx]
      sumCx += (item.left + item.right) * 0.5
      sumCy += (item.top + item.bottom) * 0.5
    }
    let cx = sumCx / Double(memberIndices.count)
    let cy = sumCy / Double(memberIndices.count)

    let midH = maxHeight(items, middle)
    let midTop = cy - midH * 0.5
    let midBottom = cy + midH * 0.5
    placeRow(
      items: items, row: middle, cx: cx, rowTop: midTop, rowH: midH, gap: gap,
      dx: &dx, dy: &dy, curLeft: &curLeft, curTop: &curTop, curRight: &curRight, curBottom: &curBottom
    )

    if !bottom.isEmpty {
      let botH = maxHeight(items, bottom)
      placeRow(
        items: items, row: bottom, cx: cx, rowTop: midBottom + gap, rowH: botH, gap: gap,
        dx: &dx, dy: &dy, curLeft: &curLeft, curTop: &curTop, curRight: &curRight, curBottom: &curBottom
      )
    }
    if !top.isEmpty {
      let topH = maxHeight(items, top)
      placeRow(
        items: items, row: top, cx: cx, rowTop: midTop - gap - topH, rowH: topH, gap: gap,
        dx: &dx, dy: &dy, curLeft: &curLeft, curTop: &curTop, curRight: &curRight, curBottom: &curBottom
      )
    }
  }

  private static func maxHeight(_ items: [Item], _ row: [Int]) -> Double {
    var h = 0.0
    for idx in row where items[idx].safeHeight > h { h = items[idx].safeHeight }
    return h
  }

  private static func placeRow(
    items: [Item],
    row: [Int],
    cx: Double,
    rowTop: Double,
    rowH: Double,
    gap: Double,
    dx: inout [Double],
    dy: inout [Double],
    curLeft: inout [Double],
    curTop: inout [Double],
    curRight: inout [Double],
    curBottom: inout [Double]
  ) {
    var rowW = gap * Double(row.count - 1)
    for idx in row { rowW += items[idx].safeWidth }
    var cursorX = cx - rowW * 0.5
    for idx in row {
      let item = items[idx]
      let boxTop = rowTop + (rowH - item.safeHeight) * 0.5
      let targetX = cursorX + item.anchorX * item.safeWidth
      let targetY = boxTop + item.anchorY * item.safeHeight
      let ox = targetX - item.x
      let oy = targetY - item.y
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
