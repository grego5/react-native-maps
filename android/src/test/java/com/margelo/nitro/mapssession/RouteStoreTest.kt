package com.margelo.nitro.mapssession

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class RouteStoreTest {
  private val line = arrayOf(Coordinate(0.0, 0.0), Coordinate(1.0, 1.0))

  private fun route(id: String, zIndex: Double? = null, color: String? = "#FF0000") =
    MapRoute(id, line, null, color, null, zIndex, null, null, null)

  private fun changes(
    set: List<MapRoute> = emptyList(),
    restyle: List<RouteRestyle> = emptyList(),
    remove: List<String> = emptyList(),
    order: List<String>? = null,
  ) = RouteChanges(set.toTypedArray(), restyle.toTypedArray(), remove.toTypedArray(), order?.toTypedArray())

  private fun style(zIndex: Double? = null, color: String? = "#FF0000") =
    RouteStyle(null, color, null, zIndex, null, null, null)

  private fun RouteStore.ids() = routes.map { it.id }

  @Test
  fun removeThenSetAppends() {
    val store = RouteStore()
    store.apply(changes(set = listOf(route("a"), route("b")), order = listOf("a", "b")))
    val delta = store.apply(changes(set = listOf(route("a")), remove = listOf("a")))
    assertEquals(listOf("a"), delta.removed)
    assertNull(delta.geometry.single().first)
    assertEquals(listOf("b", "a"), store.ids())
    assertEquals(listOf("b", "a"), delta.ranked?.map { it.id })
  }

  @Test
  fun setChangingZIndexRanks() {
    val store = RouteStore()
    store.apply(changes(set = listOf(route("a"), route("b"))))
    val same = store.apply(changes(set = listOf(route("a"))))
    assertNull(same.ranked)
    assertNotNull(same.geometry.single().first)
    val raised = store.apply(changes(set = listOf(route("a", zIndex = 2.0))))
    assertEquals(listOf("b", "a"), raised.ranked?.map { it.id })
  }

  @Test
  fun restyleKeepsCoordinates() {
    val store = RouteStore()
    store.apply(changes(set = listOf(route("a"))))
    val delta = store.apply(changes(restyle = listOf(RouteRestyle("a", style(color = "#00FF00")), RouteRestyle("x", style()))))
    val (old, new) = delta.restyled.single()
    assertEquals("#FF0000", old.strokeColor)
    assertEquals("#00FF00", new.strokeColor)
    assertSame(line, new.coordinates)
    assertNull(delta.ranked)
  }

  @Test
  fun orderAppendsOmittedIds() {
    val store = RouteStore()
    store.apply(changes(set = listOf(route("a"), route("b"), route("c"))))
    val delta = store.apply(changes(order = listOf("c", "missing", "a")))
    assertEquals(listOf("c", "a", "b"), store.ids())
    assertEquals(listOf("c", "a", "b"), delta.ranked?.map { it.id })
  }

  @Test
  fun ranksOnlyWhenNeeded() {
    val store = RouteStore()
    assertNotNull(store.apply(changes(set = listOf(route("a"), route("b")))).ranked)
    assertNull(store.apply(changes(restyle = listOf(RouteRestyle("a", style(color = "#0000FF"))))).ranked)
    assertNotNull(store.apply(changes(restyle = listOf(RouteRestyle("a", style(zIndex = 1.0))))).ranked)
    assertNotNull(store.apply(changes(order = listOf("b", "a"))).ranked)
    assertNotNull(store.apply(changes(remove = listOf("b"))).ranked)
    assertNull(store.apply(changes(remove = listOf("unknown"))).ranked)
  }

  @Test
  fun fullListsEveryRoute() {
    val store = RouteStore()
    store.apply(changes(set = listOf(route("a", zIndex = 1.0), route("b"))))
    val full = store.full()
    assertEquals(listOf("a", "b"), full.geometry.map { it.second.id })
    assertEquals(listOf("b", "a"), full.ranked?.map { it.id })
    assertEquals(emptyList<String>(), full.removed)
    store.clear()
    assertEquals(emptyList<String>(), store.ids())
  }
}
