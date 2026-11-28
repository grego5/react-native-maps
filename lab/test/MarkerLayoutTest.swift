import Foundation

private func expect(_ condition: Bool, _ message: String) {
  if !condition {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
  }
}

private func pin(_ id: String, x: Double = 100, y: Double = 100, zIndex: Double = 0, index: Int = 0) -> MarkerLayout.Item {
  MarkerLayout.Item(id: id, x: x, y: y, width: 28, height: 40, anchorX: 0.5, anchorY: 1.0, zIndex: zIndex, index: index)
}

// 1. Non-overlapping stay at zero
do {
  let offsets = MarkerLayout.layout([pin("a", x: 100, index: 0), pin("b", x: 128, index: 1)], margin: 4)
  expect(offsets["a"] == MarkerLayout.zero && offsets["b"] == MarkerLayout.zero, "non-overlapping")
}

// 2. Two overlapping form centered row with 4pt margin
do {
  let a = pin("a", zIndex: 2, index: 0)
  let b = pin("b", zIndex: 1, index: 1)
  let offsets = MarkerLayout.layout([b, a], margin: 4)
  expect(abs(offsets["a"]!.dx - (-16)) < 1e-6 && abs(offsets["a"]!.dy) < 1e-6, "pin a slot")
  expect(abs(offsets["b"]!.dx - 16) < 1e-6 && abs(offsets["b"]!.dy) < 1e-6, "pin b slot")
}

// 3. Growth sequence: 2 mid, +2 bot, +2 top, (+1 mid, +1 bot, +1 top) repeat
do {
  let items = (0..<10).map { pin("m\($0)", index: $0) }
  let offsets = MarkerLayout.layout(items, margin: 4)
  for id in ["m0", "m1", "m6", "m9"] {
    expect(abs(offsets[id]!.dy) < 1e-6, "middle \(id)")
  }
  for id in ["m2", "m3", "m7"] {
    expect(abs(offsets[id]!.dy - 44) < 1e-6, "bottom \(id)")
  }
  for id in ["m4", "m5", "m8"] {
    expect(abs(offsets[id]!.dy - (-44)) < 1e-6, "top \(id)")
  }
  let boxes = items.map { item -> (Double, Double, Double, Double) in
    let o = offsets[item.id]!
    let x = item.x + o.dx
    let y = item.y + o.dy
    return (x - 14, y - 40, x + 14, y)
  }
  for i in 0..<boxes.count {
    for j in (i + 1)..<boxes.count {
      let a = boxes[i], b = boxes[j]
      let gapX = max(a.0 - b.2, b.0 - a.2)
      let gapY = max(a.1 - b.3, b.1 - a.3)
      expect(max(gapX, gapY) >= 4 - 1e-6, "pair \(i),\(j) gap")
    }
  }
}

// 4. Spreading a group merges with a nearby pin instead of covering it
do {
  let items = [
    pin("a", x: 100, y: 100, zIndex: 2, index: 0),
    pin("b", x: 100, y: 100, zIndex: 1, index: 1),
    pin("c", x: 129, y: 100, zIndex: 0, index: 2),
  ]
  let offsets = MarkerLayout.layout(items, margin: 4)
  let boxes = items.map { item -> (Double, Double, Double, Double) in
    let o = offsets[item.id]!
    let x = item.x + o.dx
    let y = item.y + o.dy
    return (x - 14, y - 40, x + 14, y)
  }
  for i in 0..<boxes.count {
    for j in (i + 1)..<boxes.count {
      let a = boxes[i], b = boxes[j]
      let gapX = max(a.0 - b.2, b.0 - a.2)
      let gapY = max(a.1 - b.3, b.1 - a.3)
      expect(max(gapX, gapY) >= 4 - 1e-6, "neighbor pair \(i),\(j) gap")
    }
  }
}

// 5. Vertically aligned sparse column stays at zero offset (2D grid avoids X-sweep blowup)
do {
  let items = (0..<1000).map { pin("v\($0)", x: 100, y: Double($0) * 50, index: $0) }
  let offsets = MarkerLayout.layout(items, margin: 4)
  expect(offsets.count == 1000, "vertical column count")
  for item in items {
    expect(offsets[item.id] == MarkerLayout.zero, "vertical pin \(item.id)")
  }
}

print("MarkerLayout Swift tests passed")
