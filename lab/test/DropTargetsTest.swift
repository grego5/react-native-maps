import Foundation

private func expect(_ condition: Bool, _ message: String) {
  if !condition {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
  }
}

// 1. Empty candidates
do {
  let result = DropTargets.find(candidates: [], px: 100, py: 100, radius: 20)
  expect(result.target == nil && result.markerIds.isEmpty, "empty candidates")
}

// 2. Default bottom-center anchor
do {
  let pin = DropTargets.Candidate(
    id: "a", x: 100, y: 100,
    width: DropTargets.defaultPinWidth, height: DropTargets.defaultPinHeight
  )
  expect(DropTargets.find(candidates: [pin], px: 100, py: 80, radius: 0).target?.id == "a", "inside pin")
  expect(DropTargets.find(candidates: [pin], px: 86, py: 60, radius: 0).target?.id == "a", "pin top-left edge")
  expect(DropTargets.find(candidates: [pin], px: 100, py: 59, radius: 0).target == nil, "above pin")
  expect(DropTargets.find(candidates: [pin], px: 100, py: 101, radius: 0).target == nil, "below pin")
}

// 3. Centered anchor
do {
  let dot = DropTargets.Candidate(id: "dot", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5)
  expect(DropTargets.find(candidates: [dot], px: 90, py: 110, radius: 0).target?.id == "dot", "centered edge")
  expect(DropTargets.find(candidates: [dot], px: 100, py: 89, radius: 0).target == nil, "above centered")
}

// 4. dropRadius uniform expansion
do {
  let dot = DropTargets.Candidate(id: "dot", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5)
  expect(DropTargets.find(candidates: [dot], px: 120, py: 100, radius: 10).target?.id == "dot", "right edge + radius")
  expect(DropTargets.find(candidates: [dot], px: 121, py: 100, radius: 10).target == nil, "outside right + radius")
  expect(DropTargets.find(candidates: [dot], px: 118, py: 118, radius: 10).target == nil, "outside rounded corner")
  expect(DropTargets.find(candidates: [dot], px: 117, py: 117, radius: 10).target?.id == "dot", "inside rounded corner")
}

// 5. Highest zIndex wins over closer marker
do {
  let closeLow = DropTargets.Candidate(id: "close", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5, zIndex: 1, index: 0)
  let farHigh = DropTargets.Candidate(id: "high", x: 112, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5, zIndex: 5, index: 1)
  let result = DropTargets.find(candidates: [closeLow, farHigh], px: 100, py: 100, radius: 10)
  expect(result.target?.id == "high", "zIndex wins")
  expect(result.markerIds == ["high", "close"], "zIndex order")
}

// 6. Equal zIndex breaks ties by nearest, then input order
do {
  let first = DropTargets.Candidate(id: "first", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5, zIndex: 2, index: 0)
  let second = DropTargets.Candidate(id: "second", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5, zIndex: 2, index: 1)
  let farther = DropTargets.Candidate(id: "farther", x: 106, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5, zIndex: 2, index: 2)
  let result = DropTargets.find(candidates: [farther, second, first], px: 100, py: 100, radius: 10)
  expect(result.target?.id == "first", "input order tie-break")
  expect(result.markerIds == ["first", "second", "farther"], "tie-break order")
}

// 7. Negative or non-finite radius treated as 0
do {
  let dot = DropTargets.Candidate(id: "dot", x: 100, y: 100, width: 20, height: 20, anchorX: 0.5, anchorY: 0.5)
  expect(DropTargets.find(candidates: [dot], px: 100, py: 100, radius: -5).target?.id == "dot", "negative radius inside")
  expect(DropTargets.find(candidates: [dot], px: 111, py: 100, radius: -5).target == nil, "negative radius outside")
  expect(DropTargets.find(candidates: [dot], px: 111, py: 100, radius: .nan).target == nil, "NaN radius outside")
}

print("DropTargets Swift tests passed")
