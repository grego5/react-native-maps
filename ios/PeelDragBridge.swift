import PeelDragNative

/// A single-threaded model and its reusable, caller-owned output frame.
final class PeelDragBridge {
  let output: UnsafeMutableRawBufferPointer
  private let session: OpaquePointer

  init?(route: [Float], pressX: Float, pressY: Float, targetX: Float, targetY: Float) {
    guard route.count.isMultiple(of: 2) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(peelDragOutputBytes), alignment: MemoryLayout<UInt32>.alignment
    )
    guard let session = route.withUnsafeBufferPointer({
      peelDragStart($0.baseAddress, $0.count / 2, pressX, pressY, targetX, targetY,
                    storage.baseAddress, storage.count)
    }) else {
      storage.deallocate()
      return nil
    }
    self.session = session
    output = storage
  }

  func step(targetX: Float, targetY: Float) -> Bool {
    peelDragStep(session, targetX, targetY, output.baseAddress, output.count)
  }

  deinit {
    peelDragDestroy(session)
    output.deallocate()
  }
}
