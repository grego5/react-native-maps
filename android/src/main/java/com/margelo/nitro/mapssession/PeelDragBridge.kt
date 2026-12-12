package com.margelo.nitro.mapssession

import androidx.annotation.Keep
import java.nio.ByteBuffer

@Keep
internal object PeelDragBridge {
  external fun releaseOutputBytes(pointCount: Int): Int

  external fun startRelease(
    route: FloatArray, stops: FloatArray?, reattach: Boolean,
    pressX: Float, pressY: Float,
    targetX: Float, targetY: Float, output: ByteBuffer,
  ): Long

  external fun step(session: Long, targetX: Float, targetY: Float): Boolean

  external fun destroy(session: Long)
}
