import Foundation

@main
struct PeelDragSmoke {
  static func main() throws {
    let arguments = CommandLine.arguments
    precondition(arguments.count == 3)
    let fixture = try String(contentsOfFile: arguments[1], encoding: .utf8)
      .split(whereSeparator: \.isWhitespace)
    let expected = try String(contentsOfFile: arguments[2], encoding: .utf8)
      .split(whereSeparator: \.isNewline)
    let header = fixture[2] == "mode" ? 8 : 6
    let pointCount = Int(fixture[header])!
    let press = header + 2 + pointCount * 2
    let route = fixture[(header + 1)..<(press - 1)].map { Float($0)! }
    let targets = press + 4
    let targetCount = Int(fixture[targets - 1])!
    precondition(targetCount == expected.count)
    let bridge = PeelDragBridge(route: route, pressX: Float(fixture[press])!,
                                pressY: Float(fixture[press + 1])!,
                                targetX: Float(fixture[targets + 1])!,
                                targetY: Float(fixture[targets + 2])!)!
    for index in 0..<targetCount {
      let target = targets + index * 3
      precondition(bridge.step(targetX: Float(fixture[target + 1])!,
                               targetY: Float(fixture[target + 2])!))
      let frame = expected[index].split(whereSeparator: \.isWhitespace)
      let count = bridge.output.load(as: UInt32.self)
      precondition(UInt32(frame[0]) == count)
      precondition(frame.count == 7 + Int(count) * 6)
      for word in 1...2 {
        precondition(bridge.output.load(fromByteOffset: word * 4, as: UInt32.self) == UInt32(frame[word]))
      }
      for coordinate in 3..<frame.count {
        let actual = bridge.output.load(fromByteOffset: coordinate * 4, as: Float.self)
        precondition(abs(actual - Float(frame[coordinate])!) < 0.001)
      }
    }
    print("Swift peel fixture passed")
  }
}
