package com.margelo.nitro.mapssession

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class MarkerStoreTest {
  private fun marker(id: String, zIndex: Double? = null, latitude: Double = 0.0) =
    MapMarker(id, Coordinate(latitude, 0.0), null, null, null, null, null, null, zIndex, null)

  private fun changes(
    set: List<MapMarker> = emptyList(),
    remove: List<String> = emptyList(),
    order: List<String>? = null,
  ) = MarkerChanges(set.toTypedArray(), remove.toTypedArray(), order?.toTypedArray())

  @Test
  fun removeThenSetAppends() {
    val store = MarkerStore()
    store.apply(changes(set = listOf(marker("a"), marker("b")), order = listOf("a", "b")))
    val delta = store.apply(changes(set = listOf(marker("a")), remove = listOf("a")))
    assertEquals(listOf("a"), delta.removed)
    assertNull(delta.set.single().first)
    assertEquals(listOf("b", "a"), store.ids.toList())
    assertEquals(listOf("b", "a"), delta.ranked?.map { it.id })
  }

  @Test
  fun orderAppendsOmittedIds() {
    val store = MarkerStore()
    store.apply(changes(set = listOf(marker("a"), marker("b"), marker("c"))))
    val delta = store.apply(changes(order = listOf("c", "missing", "a")))
    assertEquals(listOf("c", "a", "b"), store.ids.toList())
    assertEquals(listOf("c", "a", "b"), delta.ranked?.map { it.id })
  }

  @Test
  fun ranksOnlyWhenNeeded() {
    val store = MarkerStore()
    assertNotNull(store.apply(changes(set = listOf(marker("a"), marker("b")))).ranked)
    val moved = store.apply(changes(set = listOf(marker("a", latitude = 1.0))))
    assertNull(moved.ranked)
    assertNotNull(moved.set.single().first)
    val raised = store.apply(changes(set = listOf(marker("a", zIndex = 2.0, latitude = 1.0))))
    assertEquals(listOf("b", "a"), raised.ranked?.map { it.id })
    assertNotNull(store.apply(changes(order = listOf("b", "a"))).ranked)
    assertNotNull(store.apply(changes(remove = listOf("b"))).ranked)
    assertNull(store.apply(changes(remove = listOf("unknown"))).ranked)
  }

  @Test
  fun fullListsEveryMarker() {
    val store = MarkerStore()
    store.apply(changes(set = listOf(marker("a", zIndex = 1.0), marker("b"))))
    val full = store.full()
    assertEquals(listOf("a", "b"), full.set.map { it.second.id })
    assertEquals(listOf("b", "a"), full.ranked?.map { it.id })
    assertEquals(emptyList<String>(), full.removed)
    store.clear()
    assertEquals(emptyList<String>(), store.ids.toList())
  }
}
