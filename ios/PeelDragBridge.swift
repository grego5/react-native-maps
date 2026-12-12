import PeelDragNative

/// A single-threaded model and its reusable, caller-owned output frame.
final class PeelDragBridge {
  let output: UnsafeMutableRawBufferPointer
  private let session: OpaquePointer

  init?(
    route: [Float], stops: [Float] = [], reattach: Bool = true,
    pressX: Float, pressY: Float, targetX: Float, targetY: Float
  ) {
    guard route.count >= 4, route.count.isMultiple(of: 2), stops.count.isMultiple(of: 2) else { return nil }
    let bytes = peelReleaseOutputBytes(route.count / 2)
    guard bytes > 0 else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(bytes), alignment: MemoryLayout<UInt32>.alignment
    )
    guard let session = route.withUnsafeBufferPointer({ points -> OpaquePointer? in
      stops.withUnsafeBufferPointer { stopPoints -> OpaquePointer? in
        guard let session = peelReleaseStart(
          points.baseAddress, points.count / 2,
          stopPoints.isEmpty ? nil : stopPoints.baseAddress, stopPoints.count / 2,
          reattach,
          pressX, pressY, targetX, targetY
        ) else { return nil }
        guard peelReleaseStep(session, targetX, targetY, storage.baseAddress, storage.count) else {
          peelReleaseDestroy(session)
          return nil
        }
        return session
      }
    }) else {
      storage.deallocate()
      return nil
    }
    self.session = session
    output = storage
  }

  func step(targetX: Float, targetY: Float) -> Bool {
    peelReleaseStep(session, targetX, targetY, output.baseAddress, output.count)
  }

  deinit {
    peelReleaseDestroy(session)
    output.deallocate()
  }
}
