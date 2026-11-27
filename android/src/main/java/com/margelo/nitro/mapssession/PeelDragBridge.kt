package com.margelo.nitro.mapssession

import androidx.annotation.Keep
import java.nio.ByteBuffer
import java.nio.ByteOrder

@Keep
internal object PeelDragBridge {
  private const val outputBytes = 596

  fun allocateOutput(): ByteBuffer =
    ByteBuffer.allocateDirect(outputBytes).order(ByteOrder.nativeOrder())

  external fun start(
    route: FloatArray, pressX: Float, pressY: Float, targetX: Float, targetY: Float,
    output: ByteBuffer
  ): Long

  external fun step(session: Long, targetX: Float, targetY: Float): Boolean

  external fun destroy(session: Long)
}
