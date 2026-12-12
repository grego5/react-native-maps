package com.margelo.nitro.mapssession

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Point
import android.graphics.PointF
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.SizeF
import android.view.Choreographer
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import com.google.android.gms.maps.Projection
import com.google.android.gms.maps.model.LatLng
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

internal class SurfaceDrag(
  private val host: View,
  private val projection: () -> Projection?,
  private val dispatchToMap: (MotionEvent) -> Boolean,
  private val flatNorthUp: () -> Boolean,
  private val hideRoute: (String) -> Unit,
  private val restoreRoute: (String) -> Unit,
  /** The base icon's size in display points, or null while the marker is hidden. */
  private val markerIconSize: (String) -> SizeF?,
  private val setHoverTargets: (Set<String>, MarkerIcon?, MapPoint?) -> Unit,
  private val emitTap: (MapTap) -> Unit,
) {
  var onDrag: ((MapDragEvent) -> Unit)? = null
  var dragRestMs: Long = 0L
    set(value) {
      field = value
      if (value <= 0L) cancelRest()
    }
  var pinEnabled = false
    set(value) {
      field = value
      if (!value && active?.let { it.route == null } == true) cancel()
    }
  var cameraMoving = false
    set(value) {
      field = value
      if (value) {
        clearRestingCover()
        cancel()
      }
    }

  /** Styles a standalone pin drag; route drags use their route's `drag.preview`. */
  var pinPreview: DragPreview? = null
    set(value) {
      val prevImage = field?.image
      val prevHover = field?.hoverImage
      field = value
      val nextImage = value?.image
      val nextHover = value?.hoverImage
      if (nextImage == prevImage && nextHover == prevHover) return
      var changed = false
      if (prevImage != null && prevImage != nextImage && prevImage != nextHover) {
        if (releaseUnusedPreviewImage(prevImage)) changed = true
      }
      if (prevHover != null && prevHover != nextImage && prevHover != nextHover && prevHover != prevImage) {
        if (releaseUnusedPreviewImage(prevHover)) changed = true
      }
      val addedImage = nextImage?.takeUnless(previewImages::containsKey)
      val addedHover = nextHover?.takeUnless { it == nextImage || previewImages.containsKey(it) }
      if (changed || addedImage != null || addedHover != null) retryFailedPreviewImages()
      addedImage?.let(::preparePreviewImage)
      addedHover?.let(::preparePreviewImage)
    }

  private class PreviewImage(val source: MarkerImage) {
    var icon: MarkerIcon? = null
    var loading = false
  }

  /** The preview chosen at drag start, with paints built once per drag. */
  private class Drag(
    val route: MapRoute?,
    val anchors: List<Coordinate>,
    var projectedAnchors: List<PointF>,
    /** Every draggable route under the press, nearest first, fixed for the whole drag. */
    val routeIds: Array<String>,
    var point: PointF,
    startCoordinate: Coordinate,
    val preview: DragPreview?,
    val image: PreviewImage?,
    val hoverImage: PreviewImage?,
    var projection: Projection,
    density: Float,
  ) {
    val lastValidPoint = PointF(point.x, point.y)
    var lastCoordinate: Coordinate = startCoordinate
    var currentCoordinate: Coordinate? = startCoordinate
    var coordinateValidForPoint = true
    val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
      style = Paint.Style.STROKE
      color = parseHexColor(preview?.strokeColor) ?: DEFAULT_COLOR
      strokeWidth = density * (preview?.strokeWidth ?: 3.0).toFloat()
      strokeCap = Paint.Cap.ROUND
      preview?.dashPattern?.let { lengths ->
        pathEffect = DashPathEffect(FloatArray(lengths.size) { (lengths[it] * density).toFloat() }, 0f)
      }
    }
    val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = stroke.color }
    val path = Path()
    var cord: Cord? = null
    var dropCandidates: List<DropTargets.Candidate>? = null
    var publishedHoverMarkerIds: List<String> = emptyList()
    var hoveredMarkerIds: Set<String> = emptySet()
  }

  private class Cord(
    val session: Long,
    val output: ByteBuffer,
    val routePx: FloatArray,
    val stroke: Paint,
  ) {
    var hidden = false
  }

  private class RestingCover(val route: MapRoute, val path: Path, val stroke: Paint)

  private class ScoredHit(val id: String, val distanceSq: Double, val index: Int)

  private val main = Handler(Looper.getMainLooper())
  private val density = host.resources.displayMetrics.density
  private val slopSq = ViewConfiguration.get(host.context).scaledTouchSlop.let { (it * it).toFloat() }
  /** Configured previews own these entries. An active drag retains its entry separately. */
  private val previewImages = mutableMapOf<MarkerImage, PreviewImage>()
  private val failedPreviewImages = mutableSetOf<PreviewImage>()
  private var routePreviewImages: Set<MarkerImage> = emptySet()
  private var routes: Map<String, MapRoute> = emptyMap()
  /** Markers by ID in input order, for drop and query hits. */
  private var markers: Map<String, MapMarker> = emptyMap()
  /** Display points added around each eligible drop-target marker's icon bounds for hover and end hit testing. */
  var dropRadius = 0.0
  private var active: Drag? = null
  private val restTask = Runnable { emitRest() }
  private var restingCover: RestingCover? = null
  private var coverStartNanos = 0L
  private var coverFrames = 0
  private val coverTick = object : Choreographer.FrameCallback {
    override fun doFrame(frameTimeNanos: Long) {
      if (restingCover == null) return
      coverFrames++
      if (coverFrames >= 3 && frameTimeNanos - coverStartNanos >= COVER_MIN_NANOS) {
        restingCover = null
        host.invalidate()
      } else {
        Choreographer.getInstance().postFrameCallback(this)
      }
    }
  }
  private var peelSettleFrames = 0
  private var peelMovedSinceFrame = false
  private var peelTickScheduled = false
  private val peelTick = object : Choreographer.FrameCallback {
    override fun doFrame(frameTimeNanos: Long) {
      peelTickScheduled = false
      val drag = active ?: return
      val cord = drag.cord ?: return
      if (peelMovedSinceFrame) {
        peelMovedSinceFrame = false
      } else if (peelSettleFrames > 0) {
        peelSettleFrames--
        if (!PeelDragBridge.step(cord.session, drag.point.x / density, drag.point.y / density)) {
          cancel()
          return
        }
        host.invalidate()
      }
      if (peelSettleFrames > 0) {
        peelTickScheduled = true
        Choreographer.getInstance().postFrameCallback(this)
      }
    }
  }
  private var captured = false
  /** True while a drag owns the current touch. */
  val isCapturing: Boolean get() = captured
  /** True while the overlay has either an active drag or a release handoff cover to draw. */
  val hasOverlay: Boolean get() = active != null || restingCover != null
  private var downTime = 0L
  private var origin = PointF()
  private val start = Runnable { begin() }

  fun dispatchTouch(event: MotionEvent): Boolean {
    if (event.actionMasked == MotionEvent.ACTION_DOWN) {
      cancel()
      captured = false
      val handled = dispatchToMap(event)
      if (handled && !cameraMoving) {
        origin = PointF(event.x, event.y)
        downTime = event.downTime
        main.postDelayed(start, 400)
      }
      return handled
    }

    when (event.actionMasked) {
      MotionEvent.ACTION_MOVE -> {
        val drag = active
        if (drag != null) {
          val offset = drag.preview?.offset
          val tx = (event.x + density * (offset?.x ?: 0.0)).toFloat()
          val ty = (event.y + density * (offset?.y ?: -32.0)).toFloat()
          if (tx != drag.point.x || ty != drag.point.y) {
            drag.point.set(tx, ty)
            drag.coordinateValidForPoint = false
            drag.cord?.let {
              if (!PeelDragBridge.step(it.session, tx / density, ty / density)) {
                cancel()
                return true
              }
              if (drag.preview?.style == DragPreviewStyle.PEEL) {
                peelSettleFrames = 24
                peelMovedSinceFrame = true
                if (!peelTickScheduled) {
                  peelTickScheduled = true
                  Choreographer.getInstance().postFrameCallback(peelTick)
                }
              }
            }
            updateHover(drag)
            scheduleRest(drag)
            host.postInvalidateOnAnimation()
          }
        } else {
          val dx = event.x - origin.x
          val dy = event.y - origin.y
          if (dx * dx + dy * dy > slopSq) {
            main.removeCallbacks(start)
          }
        }
      }
      MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> cancel()
      MotionEvent.ACTION_UP -> {
        main.removeCallbacks(start)
        active?.let { drag ->
          val offset = drag.preview?.offset
          val tx = (event.x + density * (offset?.x ?: 0.0)).toFloat()
          val ty = (event.y + density * (offset?.y ?: -32.0)).toFloat()
          if (tx != drag.point.x || ty != drag.point.y) {
            drag.point.set(tx, ty)
            drag.coordinateValidForPoint = false
          }
          val coordinate = if (drag.coordinateValidForPoint) drag.currentCoordinate else resolvePointCoordinate(drag)
          if (coordinate == null) {
            finish(MapDragPhase.CANCEL, DropTargets.EMPTY_MATCH, drag.lastCoordinate, drag.lastValidPoint)
          } else {
            drag.dropCandidates = null
            val finalMatch = matchHover(drag)
            finish(MapDragPhase.END, finalMatch, coordinate, drag.point)
          }
        }
      }
    }
    val consume = captured
    if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
      captured = false
    }
    return consume || dispatchToMap(event)
  }

  private fun begin() {
    if (cameraMoving) return
    val proj = projection() ?: return
    val routeIds = routeIdsAt(origin.x, origin.y, forDrag = true, proj = proj)
    val route = routeIds.firstOrNull()?.let(routes::get)
    if (route == null && !pinEnabled) return
    val preview = if (route != null) route.drag?.preview else pinPreview
    val anchors = if (route != null) resolveAnchors(route) ?: return else emptyList()
    val point = origin.offsetFor(preview)
    val startCoordinate = proj.unproject(point.x, point.y) ?: return
    val image = preview?.image?.let(previewImages::get)
    val hoverImage = preview?.hoverImage?.let(previewImages::get)
    val event = MotionEvent.obtain(
      downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_CANCEL, origin.x, origin.y, 0,
    )
    captured = true
    try {
      dispatchToMap(event)
    } finally {
      event.recycle()
    }
    if (cameraMoving) return
    clearRestingCover()
    val drag = Drag(
      route,
      anchors,
      anchors.map { proj.projectPoint(it) },
      routeIds,
      point,
      startCoordinate,
      preview,
      image,
      hoverImage,
      proj,
      density,
    )
    drag.cord = route?.let { startCord(it, drag.projectedAnchors, origin, point, proj) }
    active = drag
    host.parent?.requestDisallowInterceptTouchEvent(true)
    host.invalidate()
    dispatch(drag, MapDragPhase.START, coordinate = startCoordinate, point = drag.point)
    if (active === drag) {
      updateHover(drag, startCoordinate)
      if (active === drag) scheduleRest(drag)
    }
  }

  private fun scheduleRest(drag: Drag) {
    cancelRest()
    if (dragRestMs > 0L && onDrag != null && active === drag) {
      main.postDelayed(restTask, dragRestMs)
    }
  }

  private fun cancelRest() {
    main.removeCallbacks(restTask)
  }

  private fun emitRest() {
    val drag = active ?: return
    if (onDrag == null) return
    val coordinate = if (drag.coordinateValidForPoint) drag.currentCoordinate else resolvePointCoordinate(drag)
    if (coordinate != null) {
      dispatch(drag, MapDragPhase.REST, coordinate = coordinate, point = drag.point)
    }
  }

  /**
   * [markers] is every marker by ID in input order after [delta], read like `commitRoutes` reads routes.
   * A marker-anchored drag cancels when an anchor marker is removed or moved; other marker changes
   * refresh drop candidates and hover.
   */
  fun commitMarkers(delta: MarkerDelta, markers: Map<String, MapMarker>) {
    this.markers = markers
    val drag = active ?: return
    if (delta.isEmpty) return
    val config = drag.route?.drag
    val anchorIds = config?.anchorMarkerIds
    if (anchorIds != null) {
      val anchorsChanged = anchorIds.any { id ->
        id in delta.removed || delta.set.any { (old, new) -> new.id == id && old?.coordinate != new.coordinate }
      }
      if (anchorsChanged) {
        cancel()
        return
      }
    }
    drag.dropCandidates = null
    updateHover(drag)
  }

  /**
   * [routes] is every route by ID in input order after [delta]. It may be the route store's live map, so it is
   * read, never copied; the surface commits again after each store change.
   */
  fun commitRoutes(delta: RouteDelta, routes: Map<String, MapRoute>) {
    this.routes = routes
    if (delta.changesPreviewImages) {
      val previousImages = routePreviewImages
      val nextImages = HashSet<MarkerImage>()
      for (route in routes.values) {
        route.drag?.preview?.image?.let(nextImages::add)
        route.drag?.preview?.hoverImage?.let(nextImages::add)
      }
      routePreviewImages = nextImages
      var removed = false
      for (image in previousImages) {
        if (releaseUnusedPreviewImage(image)) removed = true
      }
      val added = routePreviewImages.filterNot(previewImages::containsKey)
      if (removed || added.isNotEmpty()) retryFailedPreviewImages()
      added.forEach(::preparePreviewImage)
    }
    restingCover?.let { if (delta.touches(it.route.id)) clearRestingCover() }
    active?.route?.let { if (delta.touches(it.id)) cancel() }
  }

  /**
   * Drops the surface's markers and routes when its map is released, and releases route-owned preview
   * images; images the pin preview also uses stay. The next full commit restores both.
   */
  fun releaseFeatures() {
    cancel()
    markers = emptyMap()
    routes = emptyMap()
    val previousImages = routePreviewImages
    routePreviewImages = emptySet()
    for (image in previousImages) releaseUnusedPreviewImage(image)
  }

  fun geometryChanged(viewportChanged: Boolean = false, projection: Projection? = null) {
    if (viewportChanged) {
      clearRestingCover()
    }
    val drag = active ?: return
    if (viewportChanged) {
      if (drag.cord != null || host.width <= 0 || host.height <= 0 || projection == null) {
        cancel()
        return
      }
      drag.projection = projection
      drag.coordinateValidForPoint = false
      drag.currentCoordinate = null
      drag.projectedAnchors = drag.anchors.map { projection.projectPoint(it) }
    }
    drag.dropCandidates = null
    updateHover(drag)
    if (viewportChanged) host.invalidate()
  }

  fun dropRadiusChanged() {
    val drag = active ?: return
    updateHover(drag)
  }

  private fun isPeelStyle(style: DragPreviewStyle?): Boolean =
    style == DragPreviewStyle.PEEL || style == DragPreviewStyle.MAGNETIC

  /** A route with marker anchors can drag once every connected marker is present. */
  private fun resolveAnchors(route: MapRoute): List<Coordinate>? {
    val config = route.drag ?: return null
    val ids = config.anchorMarkerIds
    if (ids != null) return ids.map { id -> markers[id]?.coordinate ?: return null }
    config.anchors?.let { return it.asList() }
    if (isPeelStyle(config.preview?.style)) {
      return listOf(route.coordinates.first(), route.coordinates.last())
    }
    return null
  }

  /** Markers and routes near `point` in display points, nearest first. */
  fun queryFeatures(point: MapPoint, radius: Double): MapFeatureHits {
    require(radius.isFinite() && radius >= 0) { "Radius must be finite and nonnegative" }
    val proj = projection() ?: return MapFeatureHits(EMPTY_IDS, EMPTY_IDS)
    val px = (point.x * density).toFloat()
    val py = (point.y * density).toFloat()
    return MapFeatureHits(markersNear(px, py, radius, proj), routeIdsAt(px, py, minRadius = radius, proj = proj))
  }

  /** Markers whose coordinate projects within `radius` points of `(px, py)`, nearest first, then input order. */
  private fun markersNear(px: Float, py: Float, radius: Double, proj: Projection): Array<String> {
    if (radius <= 0 || markers.isEmpty()) return EMPTY_IDS
    val limit = radius * density
    val limitSq = limit * limit
    var first: ScoredHit? = null
    var hits: ArrayList<ScoredHit>? = null
    for ((index, marker) in markers.values.withIndex()) {
      val screen = proj.toScreenLocation(LatLng(marker.coordinate.latitude, marker.coordinate.longitude))
      val dx = screen.x.toDouble() - px
      val dy = screen.y.toDouble() - py
      val distSq = dx * dx + dy * dy
      if (distSq <= limitSq) {
        if (first == null) {
          first = ScoredHit(marker.id, distSq, index)
        } else {
          val list = hits ?: ArrayList<ScoredHit>(4).also {
            it.add(first!!)
            hits = it
          }
          list.add(ScoredHit(marker.id, distSq, index))
        }
      }
    }
    val single = first ?: return EMPTY_IDS
    val multi = hits ?: return arrayOf(single.id)
    multi.sortWith(SCORED_HIT_COMPARATOR)
    return Array(multi.size) { multi[it].id }
  }

  fun mapTapped(coordinate: Coordinate, markerId: String?, pointPosition: LatLng? = null) {
    if (captured) return
    val proj = projection() ?: return
    val screen = proj.toScreenLocation(pointPosition ?: LatLng(coordinate.latitude, coordinate.longitude))
    val ids = if (markerId == null) routeIdsAt(screen.x.toFloat(), screen.y.toFloat(), proj = proj) else EMPTY_IDS
    emitTap(
      MapTap(
        coordinate,
        MapPoint(screen.x.toDouble() / density, screen.y.toDouble() / density),
        markerId,
        ids,
      ),
    )
  }

  /** Routes within the larger of `minRadius` and their slop: `hitSlop`, or 20 points for drags. */
  private fun routeIdsAt(
    px: Float,
    py: Float,
    forDrag: Boolean = false,
    minRadius: Double = 0.0,
    proj: Projection,
  ): Array<String> {
    if (routes.isEmpty()) return EMPTY_IDS
    var first: ScoredHit? = null
    var hits: ArrayList<ScoredHit>? = null
    var order = 0
    for (route in routes.values) {
      val index = order++
      val radius = maxOf(route.hitSlop ?: if (forDrag) 20.0 else 0.0, minRadius)
      if (radius <= 0.0) continue
      if (forDrag) {
        val config = route.drag ?: continue
        val available = config.anchorMarkerIds?.all { it in markers }
          ?: (config.anchors != null || isPeelStyle(config.preview?.style))
        if (!available) continue
      }
      val coords = route.coordinates
      if (coords.isEmpty()) continue
      val slop = radius * density
      val slopSq = slop * slop
      val firstScreen = proj.toScreenLocation(LatLng(coords[0].latitude, coords[0].longitude))
      var prevX = firstScreen.x.toDouble()
      var prevY = firstScreen.y.toDouble()
      val nearestSq = if (coords.size < 2) {
        val dx = px - prevX
        val dy = py - prevY
        dx * dx + dy * dy
      } else {
        var best = Double.POSITIVE_INFINITY
        for (i in 1 until coords.size) {
          val screen = proj.toScreenLocation(LatLng(coords[i].latitude, coords[i].longitude))
          val curX = screen.x.toDouble()
          val curY = screen.y.toDouble()
          val d = PolylineHits.segmentDistanceSquared(prevX, prevY, curX, curY, px.toDouble(), py.toDouble())
          if (d < best) best = d
          prevX = curX
          prevY = curY
        }
        best
      }
      if (nearestSq <= slopSq) {
        if (first == null) {
          first = ScoredHit(route.id, nearestSq, index)
        } else {
          val list = hits ?: ArrayList<ScoredHit>(4).also {
            it.add(first!!)
            hits = it
          }
          list.add(ScoredHit(route.id, nearestSq, index))
        }
      }
    }
    val single = first ?: return EMPTY_IDS
    val multi = hits ?: return arrayOf(single.id)
    multi.sortWith(SCORED_HIT_COMPARATOR)
    return Array(multi.size) { multi[it].id }
  }

  fun cancel() {
    main.removeCallbacks(start)
    cancelRest()
    clearRestingCover()
    finish(MapDragPhase.CANCEL, DropTargets.EMPTY_MATCH)
  }

  private fun clearRestingCover() {
    if (restingCover == null) return
    Choreographer.getInstance().removeFrameCallback(coverTick)
    coverFrames = 0
    restingCover = null
    host.invalidate()
  }

  private fun finish(
    phase: MapDragPhase,
    match: DropTargets.Match,
    coordinate: Coordinate? = null,
    point: PointF? = null,
  ) {
    cancelRest()
    peelSettleFrames = 0
    peelMovedSinceFrame = false
    if (peelTickScheduled) {
      peelTickScheduled = false
      Choreographer.getInstance().removeFrameCallback(peelTick)
    }
    val drag = active ?: return
    active = null
    if (drag.hoveredMarkerIds.isNotEmpty()) {
      drag.hoveredMarkerIds = emptySet()
      setHoverTargets(emptySet(), null, null)
    }
    drag.cord?.let { cord ->
      PeelDragBridge.destroy(cord.session)
      drag.route?.let { route ->
        restoreRoute(route.id)
        if (phase == MapDragPhase.END && cord.hidden && !cameraMoving && routes[route.id] != null) {
          val routePx = cord.routePx
          if (routePx.size >= 4) {
            val resting = Path().apply {
              moveTo(routePx[0], routePx[1])
              var i = 2
              while (i < routePx.size) {
                lineTo(routePx[i], routePx[i + 1])
                i += 2
              }
            }
            Choreographer.getInstance().removeFrameCallback(coverTick)
            restingCover = RestingCover(route, resting, cord.stroke)
            coverStartNanos = System.nanoTime()
            coverFrames = 0
            Choreographer.getInstance().postFrameCallback(coverTick)
          }
        }
      }
    }
    host.parent?.requestDisallowInterceptTouchEvent(false)
    host.invalidate()
    dispatch(drag, phase, match, coordinate, point)
  }

  private fun releaseUnusedPreviewImage(source: MarkerImage): Boolean {
    if (source in routePreviewImages || source == pinPreview?.image || source == pinPreview?.hoverImage) return false
    val entry = previewImages.remove(source) ?: return false
    failedPreviewImages.remove(entry)
    return true
  }

  private fun preparePreviewImage(source: MarkerImage) {
    val retained = active?.let { drag ->
      when {
        drag.image?.source == source -> drag.image
        drag.hoverImage?.source == source -> drag.hoverImage
        else -> null
      }
    }
    val entry = retained ?: PreviewImage(source)
    previewImages[source] = entry
    loadPreviewImage(entry)
  }

  private fun retryFailedPreviewImages() {
    // Loading can complete synchronously and mutate the set.
    failedPreviewImages.toList().forEach(::loadPreviewImage)
  }

  private fun loadPreviewImage(entry: PreviewImage) {
    if (entry.icon != null || entry.loading) return
    failedPreviewImages.remove(entry)
    entry.loading = true
    MarkerImages.load(host.context, entry.source) { result ->
      entry.loading = false
      val configured = previewImages[entry.source] === entry
      val drag = active
      val isActivePin = drag?.image === entry
      val isActiveHover = drag?.hoverImage === entry
      if (!configured && !isActivePin && !isActiveHover) return@load
      val icon = result.getOrNull()
      if (icon == null) {
        if (configured) failedPreviewImages.add(entry)
      } else {
        entry.icon = icon
        if (isActivePin) host.invalidate()
        if (isActiveHover) {
          drag?.hoveredMarkerIds?.takeIf { it.isNotEmpty() }?.let { setHoverTargets(it, icon, drag.preview?.hoverAnchor) }
        }
      }
    }
  }

  fun draw(canvas: Canvas) {
    val drag = active
    if (drag == null) {
      restingCover?.let { canvas.drawPath(it.path, it.stroke) }
      return
    }
    val point = drag.point
    if (drag.cord != null) {
      drawCord(canvas, drag, drag.cord!!)
    } else if (drag.projectedAnchors.isNotEmpty()) {
      drag.path.rewind()
      for (anchor in drag.projectedAnchors) {
        drag.path.moveTo(anchor.x, anchor.y)
        drag.path.lineTo(point.x, point.y)
      }
      canvas.drawPath(drag.path, drag.stroke)
    }
    val bitmap = drag.image?.icon?.bitmap
    if (bitmap == null) {
      canvas.drawCircle(point.x, point.y, density * 6, drag.fill)
    } else {
      val anchor = drag.preview?.anchor
      val left = point.x - (anchor?.x ?: 0.5).toFloat() * bitmap.width
      val top = point.y - (anchor?.y ?: 1.0).toFloat() * bitmap.height
      canvas.drawBitmap(bitmap, left, top, null)
    }
  }

  private fun buildDropCandidates(proj: Projection): List<DropTargets.Candidate> {
    val candidates = mutableListOf<DropTargets.Candidate>()
    for ((index, marker) in markers.values.withIndex()) {
      if (marker.dropTarget != true) continue
      val size = markerIconSize(marker.id) ?: continue
      val projected = proj.toScreenLocation(LatLng(marker.coordinate.latitude, marker.coordinate.longitude))
      val anchor = marker.anchor
      candidates.add(
        DropTargets.Candidate(
          id = marker.id,
          x = projected.x / density.toDouble(),
          y = projected.y / density.toDouble(),
          width = size.width.toDouble(),
          height = size.height.toDouble(),
          anchorX = anchor?.x ?: 0.5,
          anchorY = anchor?.y ?: 1.0,
          zIndex = marker.zIndex ?: 0.0,
          index = index,
        ),
      )
    }
    return candidates
  }

  private fun matchHover(drag: Drag): DropTargets.Match {
    val candidates = drag.dropCandidates ?: buildDropCandidates(drag.projection).also { drag.dropCandidates = it }
    return DropTargets.find(
      candidates,
      drag.point.x / density.toDouble(),
      drag.point.y / density.toDouble(),
      dropRadius,
    )
  }

  private fun updateHover(drag: Drag, coordinate: Coordinate? = null) {
    val match = matchHover(drag)
    val sameHoverSet = drag.hoveredMarkerIds.size == match.markerIds.size &&
      match.markerIds.all(drag.hoveredMarkerIds::contains)
    if (!sameHoverSet) {
      val nextIds = if (match.markerIds.isEmpty()) emptySet() else HashSet(match.markerIds)
      drag.hoveredMarkerIds = nextIds
      setHoverTargets(nextIds, drag.hoverImage?.icon, drag.preview?.hoverAnchor)
    }
    if (match.markerIds != drag.publishedHoverMarkerIds) {
      if (dispatch(drag, MapDragPhase.HOVER, match, coordinate)) {
        drag.publishedHoverMarkerIds = match.markerIds
      }
    }
  }

  private fun startCord(
    route: MapRoute,
    projectedAnchors: List<PointF>,
    press: PointF,
    target: PointF,
    proj: Projection,
  ): Cord? {
    val config = route.drag ?: return null
    val preview = config.preview ?: return null
    val color = parseHexColor(route.strokeColor) ?: DEFAULT_COLOR
    if (!isPeelStyle(preview.style) || !flatNorthUp() ||
      route.dashPattern != null || !route.spans.isNullOrEmpty() || Color.alpha(color) != 255
    ) return null
    val xy = FloatArray(route.coordinates.size * 2)
    for (index in route.coordinates.indices) {
      val coordinate = route.coordinates[index]
      val projected = proj.toScreenLocation(LatLng(coordinate.latitude, coordinate.longitude))
      xy[index * 2] = projected.x / density
      xy[index * 2 + 1] = projected.y / density
    }
    val hasExplicitAnchors = config.anchorMarkerIds != null || config.anchors != null
    val stops = if (hasExplicitAnchors && projectedAnchors.isNotEmpty()) {
      FloatArray(projectedAnchors.size * 2).also { out ->
        for (index in projectedAnchors.indices) {
          out[index * 2] = projectedAnchors[index].x / density
          out[index * 2 + 1] = projectedAnchors[index].y / density
        }
      }
    } else {
      null
    }
    val bytes = PeelDragBridge.releaseOutputBytes(route.coordinates.size)
    if (bytes <= 0) return null
    val output = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
    val session = PeelDragBridge.startRelease(
      xy, stops, preview.style == DragPreviewStyle.MAGNETIC,
      press.x / density, press.y / density, target.x / density, target.y / density, output,
    )
    if (session == 0L) return null
    for (index in xy.indices) xy[index] *= density
    val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
      style = Paint.Style.STROKE
      this.color = color
      // Google Maps Android renders GL polylines slightly wider than Skia Canvas; +1.0 px biases slightly wider rather than thinner.
      strokeWidth = (((route.strokeWidth ?: 4.0) * density) + 1.25).toFloat()
      strokeCap = Paint.Cap.ROUND
      strokeJoin = Paint.Join.ROUND
    }
    return Cord(session, output, xy, stroke)
  }

  private fun scaledFloat(output: ByteBuffer, index: Int): Float = output.getFloat(index * 4) * density

  private fun drawCord(canvas: Canvas, drag: Drag, cord: Cord) {
    val output = cord.output
    val count = output.getInt(0)
    val route = drag.route ?: return
    val routePx = cord.routePx
    drag.path.rewind()
    val pointCount = routePx.size / 2
    val left = output.getInt(4).coerceIn(0, pointCount)
    val right = output.getInt(8).coerceIn(0, pointCount)
    val startX = scaledFloat(output, 5)
    val startY = scaledFloat(output, 6)
    if (left > 0) {
      drag.path.moveTo(routePx[0], routePx[1])
      for (i in 1 until left) {
        drag.path.lineTo(routePx[i * 2], routePx[i * 2 + 1])
      }
      drag.path.lineTo(startX, startY)
    } else {
      drag.path.moveTo(startX, startY)
    }
    for (curve in 0 until count) {
      val i = 7 + curve * 6
      drag.path.cubicTo(
        scaledFloat(output, i),
        scaledFloat(output, i + 1),
        scaledFloat(output, i + 2),
        scaledFloat(output, i + 3),
        scaledFloat(output, i + 4),
        scaledFloat(output, i + 5),
      )
    }
    for (i in right until pointCount) {
      drag.path.lineTo(routePx[i * 2], routePx[i * 2 + 1])
    }
    canvas.drawPath(drag.path, cord.stroke)
    if (!cord.hidden) {
      cord.hidden = true
      host.post {
        if (active === drag && routes[route.id] != null) hideRoute(route.id)
      }
    }
  }

  private fun resolvePointCoordinate(drag: Drag): Coordinate? {
    val coordinate = drag.projection.unproject(drag.point.x, drag.point.y)
    drag.currentCoordinate = coordinate
    drag.coordinateValidForPoint = true
    if (coordinate != null) {
      drag.lastValidPoint.set(drag.point.x, drag.point.y)
      drag.lastCoordinate = coordinate
    }
    return coordinate
  }

  private fun dispatch(
    drag: Drag,
    phase: MapDragPhase,
    match: DropTargets.Match = DropTargets.EMPTY_MATCH,
    coordinate: Coordinate? = null,
    point: PointF? = null,
  ): Boolean {
    val listener = onDrag ?: return false
    val resolvedCoordinate: Coordinate
    val resolvedPoint: PointF
    if (coordinate != null) {
      resolvedCoordinate = coordinate
      resolvedPoint = point ?: drag.point
    } else {
      val current = if (drag.coordinateValidForPoint) drag.currentCoordinate else resolvePointCoordinate(drag)
      if (current != null) {
        resolvedCoordinate = current
        resolvedPoint = drag.point
      } else if (phase == MapDragPhase.CANCEL) {
        resolvedCoordinate = drag.lastCoordinate
        resolvedPoint = drag.lastValidPoint
      } else {
        return false
      }
    }
    val includeTarget = phase == MapDragPhase.HOVER || phase == MapDragPhase.END
    val target = if (includeTarget) match.target else null
    val targetId = target?.id
    val targetPoint = target?.let { MapPoint(it.x, it.y) }
    val markerIds = if (includeTarget && match.markerIds.isNotEmpty()) match.markerIds.toTypedArray() else EMPTY_IDS
    listener(
      MapDragEvent(
        phase,
        resolvedCoordinate,
        resolvedPoint.toMapPoint(),
        drag.route?.id,
        drag.routeIds,
        targetId,
        targetPoint,
        markerIds,
      ),
    )
    return true
  }

  private fun Projection.projectPoint(coordinate: Coordinate): PointF {
    val p = toScreenLocation(LatLng(coordinate.latitude, coordinate.longitude))
    return PointF(p.x.toFloat(), p.y.toFloat())
  }

  private fun Projection.unproject(x: Float, y: Float): Coordinate? =
    fromScreenLocation(Point(x.roundToInt(), y.roundToInt()))?.let { Coordinate(it.latitude, it.longitude) }

  private fun PointF.toMapPoint() = MapPoint(x.toDouble() / density, y.toDouble() / density)

  private fun PointF.offsetFor(preview: DragPreview?): PointF {
    val offset = preview?.offset
    return PointF(
      (x + density * (offset?.x ?: 0.0)).toFloat(),
      (y + density * (offset?.y ?: -32.0)).toFloat(),
    )
  }

  private companion object {
    const val DEFAULT_COLOR = 0xFF007AFF.toInt()
    const val COVER_MIN_NANOS = 50_000_000L
    val EMPTY_IDS = emptyArray<String>()
    val SCORED_HIT_COMPARATOR = Comparator<ScoredHit> { a, b ->
      val dCmp = a.distanceSq.compareTo(b.distanceSq)
      if (dCmp != 0) dCmp else a.index.compareTo(b.index)
    }
  }
}

/** `#RRGGBB` or `#RRGGBBAA` to an Android color, or null when absent. */
internal fun parseHexColor(hex: String?): Int? {
  if (hex == null) return null
  val rgb = if (hex.length == 9) hex.substring(1, 7) else hex.substring(1)
  val alpha = if (hex.length == 9) hex.substring(7) else "FF"
  return Color.parseColor("#$alpha$rgb")
}
