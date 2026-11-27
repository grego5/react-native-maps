package com.margelo.nitro.mapssession

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import android.util.Base64
import java.nio.ByteBuffer
import kotlin.math.abs

class PeelDragSmoke : Instrumentation() {
  private lateinit var arguments: Bundle

  override fun onCreate(arguments: Bundle) {
    super.onCreate(arguments)
    this.arguments = arguments
    start()
  }

  override fun onStart() {
    val result = Bundle()
    try {
      verify()
      result.putString("peel", "passed")
      finish(Activity.RESULT_OK, result)
    } catch (error: Throwable) {
      result.putString("peel", error.stackTraceToString())
      finish(Activity.RESULT_CANCELED, result)
    }
  }

  private fun decode(key: String): String =
    String(Base64.decode(checkNotNull(arguments.getString(key)), Base64.DEFAULT), Charsets.UTF_8)

  private fun verify() {
    ReactNativeMapsOnLoad.initializeNative()
    val fixture = decode("fixture").trim().split(Regex("\\s+"))
    val expected = decode("frames").trim().lines()
    val pointCount = fixture[6].toInt()
    val route = FloatArray(pointCount * 2) { fixture[7 + it].toFloat() }
    val press = 8 + route.size
    val targets = press + 4
    check(expected.size == fixture[targets - 1].toInt())
    fun start(buffer: ByteBuffer): Long = PeelDragBridge.start(
      route, fixture[press].toFloat(), fixture[press + 1].toFloat(),
      fixture[targets + 1].toFloat(), fixture[targets + 2].toFloat(), buffer
    )

    check(start(ByteBuffer.allocateDirect(8)) == 0L)
    check(start(ByteBuffer.allocate(596)) == 0L)
    repeat(50) {
      val buffer = PeelDragBridge.allocateOutput()
      val session = start(buffer)
      check(session != 0L)
      try {
        for ((index, line) in expected.withIndex()) {
          val target = targets + index * 3
          check(PeelDragBridge.step(session, fixture[target + 1].toFloat(), fixture[target + 2].toFloat()))
          val frame = line.trim().split(Regex("\\s+"))
          val count = buffer.getInt(0)
          check(count == frame[0].toInt() && frame.size == 5 + count * 6)
          for (coordinate in 1 until frame.size) {
            check(abs(buffer.getFloat(coordinate * 4) - frame[coordinate].toFloat()) < 0.001f)
          }
        }
      } finally {
        PeelDragBridge.destroy(session)
      }
    }
  }
}
