package com.margelo.nitro.mapssession

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Choreographer
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

internal class SurfaceDrag(
  private val host: View,
  private val project: (Coordinate) -> PointF?,
  private val unproject: (PointF) -> Coordinate?,
  private val dispatchToMap: (MotionEvent) -> Boolean,
  private val flatNorthUp: () -> Boolean,
  private val hideRoute: (String) -> Unit,
  private val restoreRoute: (String) -> Unit,
  private val overlayMarkerBitmap: (String) -> Bitmap?,
  private val hideMarker: (String) -> Unit,
  private val liftMarker: (String, Float) -> Unit,
  private val restoreMarker: (String) -> Unit,
  private val emitTap: (MapTap) -> Unit,
) {
  var onDrag: ((MapDragEvent) -> Unit)? = null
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
      val previousImage = field?.image
      field = value
      val image = value?.image
      if (image == previousImage) return
      val removed = previousImage?.let(::releaseUnusedPreviewImage) == true
      val added = image?.takeUnless(previewImages::containsKey)
      if (removed || added != null) retryFailedPreviewImages()
      added?.let(::preparePreviewImage)
    }

  private class PreviewImage(val source: MarkerImage) {
    var bitmap: Bitmap? = null
    var loading = false
  }

  private class HoverPresentation(
    val id: String,
    val point: PointF,
    val anchorX: Float,
    val anchorY: Float,
    val widthPx: Float,
    val overlayBitmap: Bitmap?,
    val animStartNanos: Long,
    var animProgress: Float,
    var haloShader: RadialGradient? = null,
    var haloShaderEased: Float = -1f,
  )

  /** The preview chosen at drag start, with paints built once per drag. */
  private class Drag(
    val route: MapRoute?,
    val anchors: List<Coordinate>,
    var projectedAnchors: List<PointF>,
    /** Every draggable route under the press, nearest first, fixed for the whole drag. */
    val routeIds: Array<String>,
    var point: PointF,
    val preview: DragPreview?,
    val image: PreviewImage?,
    density: Float,
  ) {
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
    val highlightColor: Int = parseHexColor(preview?.highlightColor) ?: stroke.color
    val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    val shadowRect = RectF()
    val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    val path = Path()
    var cord: Cord? = null
    var dropCandidates: List<DropTargets.Candidate>? = null
    var hoverMatch: DropTargets.Match = EMPTY_MATCH
    var hoverPresentation: HoverPresentation? = null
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

  private val main = Handler(Looper.getMainLooper())
  private val density = host.resources.displayMetrics.density
  private val slop = ViewConfiguration.get(host.context).scaledTouchSlop
  /** Configured previews own these entries. An active drag retains its entry separately. */
  private val previewImages = mutableMapOf<MarkerImage, PreviewImage>()
  private val failedPreviewImages = mutableSetOf<PreviewImage>()
  private var routePreviewImages: Set<MarkerImage> = emptySet()
  private var routes: Map<String, MapRoute> = emptyMap()
  /** Markers in input order, for drop and query hits. */
  private var markers: List<MapMarker> = emptyList()
  private var markerCoordinates: Map<String, Coordinate> = emptyMap()
  private var dropTargetIds: Set<String> = emptySet()
  /** Display points added around each eligible drop-target marker's icon bounds for hover and end hit testing. */
  var dropRadius = 0.0
  private var active: Drag? = null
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
  private val hoverTick = object : Choreographer.FrameCallback {
    override fun doFrame(frameTimeNanos: Long) {
      val presentation = active?.hoverPresentation ?: return
      val elapsed = (frameTimeNanos - presentation.animStartNanos).coerceAtLeast(0L)
      val progress = (elapsed.toFloat() / HOVER_ANIM_NANOS.toFloat()).coerceIn(0f, 1f)
      presentation.animProgress = progress
      host.invalidate()
      if (progress < 1f) {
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
        val point = PointF(event.x, event.y)
        val drag = active
        if (drag != null) {
          val target = point.offsetFor(drag.preview)
          if (target != drag.point) {
            drag.point = target
            drag.cord?.let {
              if (!PeelDragBridge.step(it.session, target.x / density, target.y / density)) {
                cancel()
                return true
              }
            }
            updateHover(drag)
            host.postInvalidateOnAnimation()
          }
          if (active === drag) dispatch(drag, MapDragPhase.MOVE)
        } else if (hypot(point.x - origin.x, point.y - origin.y) > slop) {
          main.removeCallbacks(start)
        }
      }
      MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> cancel()
      MotionEvent.ACTION_UP -> {
        main.removeCallbacks(start)
        active?.let { drag ->
          drag.point = PointF(event.x, event.y).offsetFor(drag.preview)
          val finalMatch = matchHover(drag)
          finish(MapDragPhase.END, finalMatch)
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
    val routeIds = routeIdsAt(origin, forDrag = true)
    val route = routeIds.firstOrNull()?.let(routes::get)
    if (route == null && !pinEnabled) return
    val preview = if (route != null) route.drag?.preview else pinPreview
    val anchors = if (route != null) resolveAnchors(route) ?: return else emptyList()
    val point = origin.offsetFor(preview)
    if (unproject(point) == null) return
    val image = preview?.image?.let(previewImages::get)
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
    val drag = Drag(route, anchors, anchors.mapNotNull(project), routeIds, point, preview, image, density)
    drag.cord = route?.let { startCord(it, origin, point) }
    active = drag
    host.parent?.requestDisallowInterceptTouchEvent(true)
    host.invalidate()
    dispatch(drag, MapDragPhase.START)
    if (active === drag) updateHover(drag)
  }

  fun viewportChanged() {
    clearRestingCover()
    val drag = active ?: return
    if (drag.cord != null || host.width <= 0 || host.height <= 0) {
      cancel()
      return
    }
    drag.projectedAnchors = drag.anchors.mapNotNull(project)
    drag.dropCandidates = null
    updateHover(drag)
    host.invalidate()
  }

  fun updateRoutes(routes: Map<String, MapRoute>) {
    this.routes = routes
    val previousImages = routePreviewImages
    routePreviewImages = routes.values.mapNotNullTo(HashSet()) { it.drag?.preview?.image }
    var removed = false
    for (image in previousImages) {
      if (releaseUnusedPreviewImage(image)) removed = true
    }
    val added = routePreviewImages.filterNot(previewImages::containsKey)
    if (removed || added.isNotEmpty()) retryFailedPreviewImages()
    added.forEach(::preparePreviewImage)
    restingCover?.let { cover ->
      val updated = routes[cover.route.id]
      if (updated == null || !cover.route.coordinates.contentEquals(updated.coordinates)) clearRestingCover()
    }
    val drag = active ?: return
    val route = drag.route ?: return
    val updated = routes[route.id]
    if (updated == null || !route.coordinates.contentEquals(updated.coordinates) ||
      route.strokeColor != updated.strokeColor || route.strokeWidth != updated.strokeWidth ||
      route.zIndex != updated.zIndex || !route.dashPattern.contentEquals(updated.dashPattern) ||
      route.drag?.preview != updated.drag?.preview ||
      !route.drag?.anchorMarkerIds.contentEquals(updated.drag?.anchorMarkerIds) ||
      resolveAnchors(updated) != drag.anchors
    ) cancel()
  }

  fun updateMarkers(markers: List<MapMarker>) {
    this.markers = markers
    markerCoordinates = buildMap(markers.size) {
      for (marker in markers) putIfAbsent(marker.id, marker.coordinate)
    }
    dropTargetIds = buildSet {
      for (marker in markers) if (marker.dropTarget == true) add(marker.id)
    }
    val drag = active ?: return
    val route = drag.route
    if (route != null && route.drag?.preview?.style != DragPreviewStyle.PEEL &&
      route.drag?.anchorMarkerIds != null && resolveAnchors(route) != drag.anchors
    ) {
      cancel()
      return
    }
    drag.dropCandidates = null
    updateHover(drag)
  }

  fun markerIconLoaded(id: String) {
    val drag = active ?: return
    if (id !in dropTargetIds) return
    drag.dropCandidates = null
    updateHover(drag)
  }

  /** A route with marker anchors can drag once every connected marker is present. */
  private fun resolveAnchors(route: MapRoute): List<Coordinate>? {
    val config = route.drag ?: return null
    if (config.preview?.style == DragPreviewStyle.PEEL) {
      return listOf(route.coordinates.first(), route.coordinates.last())
    }
    val ids = config.anchorMarkerIds ?: return config.anchors?.asList()
    return ids.map { id -> markerCoordinates[id] ?: return null }
  }

  /** Markers and routes near `point` in display points, nearest first. */
  fun queryFeatures(point: MapPoint, radius: Double): MapFeatureHits {
    require(radius.isFinite() && radius >= 0) { "Radius must be finite and nonnegative" }
    val pixel = PointF((point.x * density).toFloat(), (point.y * density).toFloat())
    return MapFeatureHits(markersNear(pixel, radius), routeIdsAt(pixel, minRadius = radius))
  }

  /** Markers whose coordinate projects within `radius` points of `point`, nearest first, then input order. */
  private fun markersNear(point: PointF, radius: Double): Array<String> {
    if (radius <= 0) return emptyArray()
    val limit = radius * density
    return markers.mapIndexedNotNull { index, marker ->
      val projected = project(marker.coordinate) ?: return@mapIndexedNotNull null
      val distance = hypot((projected.x - point.x).toDouble(), (projected.y - point.y).toDouble())
      if (distance <= limit) Triple(marker.id, distance, index) else null
    }.sortedWith(compareBy({ it.second }, { it.third })).map { it.first }.toTypedArray()
  }

  fun mapTapped(coordinate: Coordinate, markerId: String?) {
    if (captured) return
    val point = project(coordinate) ?: return
    val ids = if (markerId == null) routeIdsAt(point) else emptyArray()
    emitTap(MapTap(coordinate, point.toMapPoint(), markerId, ids))
  }

  /** Routes within the larger of `minRadius` and their slop: `hitSlop`, or 20 points for drags. */
  private fun routeIdsAt(point: PointF, forDrag: Boolean = false, minRadius: Double = 0.0): Array<String> {
    val candidates = routes.values.mapNotNull { route ->
      val radius = maxOf(route.hitSlop ?: if (forDrag) 20.0 else 0.0, minRadius)
      if (radius <= 0.0) return@mapNotNull null
      if (forDrag) {
        val config = route.drag ?: return@mapNotNull null
        val available = config.preview?.style == DragPreviewStyle.PEEL ||
          (config.anchorMarkerIds?.all { it in markerCoordinates } ?: (config.anchors != null))
        if (!available) return@mapNotNull null
      }
      val projected = FloatArray(route.coordinates.size * 2)
      for ((index, coordinate) in route.coordinates.withIndex()) {
        val pixel = project(coordinate) ?: return@mapNotNull null
        projected[index * 2] = pixel.x
        projected[index * 2 + 1] = pixel.y
      }
      PolylineHits.Candidate(route.id, projected, (radius * density).toFloat())
    }
    return PolylineHits.find(candidates, point.x, point.y).toTypedArray()
  }

  fun cancel() {
    main.removeCallbacks(start)
    clearRestingCover()
    finish(MapDragPhase.CANCEL, EMPTY_MATCH)
  }

  private fun clearRestingCover() {
    if (restingCover == null) return
    Choreographer.getInstance().removeFrameCallback(coverTick)
    coverFrames = 0
    restingCover = null
    host.invalidate()
  }

  private fun finish(phase: MapDragPhase, match: DropTargets.Match) {
    val drag = active ?: return
    active = null
    clearHoverPresentation(drag)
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
    dispatch(drag, phase, match)
  }

  private fun releaseUnusedPreviewImage(source: MarkerImage): Boolean {
    if (source in routePreviewImages || source == pinPreview?.image) return false
    val entry = previewImages.remove(source) ?: return false
    failedPreviewImages.remove(entry)
    return true
  }

  private fun preparePreviewImage(source: MarkerImage) {
    val entry = active?.image?.takeIf { it.source == source } ?: PreviewImage(source)
    previewImages[source] = entry
    loadPreviewImage(entry)
  }

  private fun retryFailedPreviewImages() {
    // Loading can complete synchronously and mutate the set.
    failedPreviewImages.toList().forEach(::loadPreviewImage)
  }

  private fun loadPreviewImage(entry: PreviewImage) {
    if (entry.bitmap != null || entry.loading) return
    failedPreviewImages.remove(entry)
    entry.loading = true
    MarkerImages.load(host.context, entry.source) { result ->
      entry.loading = false
      val configured = previewImages[entry.source] === entry
      val isActive = active?.image === entry
      if (!configured && !isActive) return@load
      val bitmap = result.getOrNull()
      if (bitmap == null) {
        if (configured) failedPreviewImages.add(entry)
      } else {
        entry.bitmap = bitmap
        if (isActive) host.invalidate()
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
    drawHoverHighlight(canvas, drag)
    val bitmap = drag.image?.bitmap
    if (bitmap == null) {
      canvas.drawCircle(point.x, point.y, density * 6, drag.fill)
    } else {
      val anchor = drag.preview?.anchor
      val left = point.x - (anchor?.x ?: 0.5).toFloat() * bitmap.width
      val top = point.y - (anchor?.y ?: 1.0).toFloat() * bitmap.height
      canvas.drawBitmap(bitmap, left, top, null)
    }
  }

  private fun buildDropCandidates(): List<DropTargets.Candidate> {
    val candidates = mutableListOf<DropTargets.Candidate>()
    for ((index, marker) in markers.withIndex()) {
      if (marker.dropTarget != true) continue
      val projected = project(marker.coordinate) ?: continue
      val bitmap = overlayMarkerBitmap(marker.id)
      val widthDp = bitmap?.let { it.width / density.toDouble() } ?: DropTargets.DEFAULT_PIN_WIDTH
      val heightDp = bitmap?.let { it.height / density.toDouble() } ?: DropTargets.DEFAULT_PIN_HEIGHT
      val anchor = marker.anchor
      candidates.add(
        DropTargets.Candidate(
          id = marker.id,
          x = projected.x / density.toDouble(),
          y = projected.y / density.toDouble(),
          width = widthDp,
          height = heightDp,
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
    val candidates = drag.dropCandidates ?: buildDropCandidates().also { drag.dropCandidates = it }
    return DropTargets.find(
      candidates,
      drag.point.x / density.toDouble(),
      drag.point.y / density.toDouble(),
      dropRadius,
    )
  }

  private fun updateHover(drag: Drag) {
    val match = matchHover(drag)
    val oldMatch = drag.hoverMatch
    val visualChanged = applyHoverPresentation(drag, match.target)
    val selectionChanged = match.markerIds != oldMatch.markerIds
    drag.hoverMatch = match
    if (visualChanged || selectionChanged) {
      host.postInvalidateOnAnimation()
    }
    if (selectionChanged) {
      dispatch(drag, MapDragPhase.HOVER, match)
    }
  }

  private fun applyHoverPresentation(drag: Drag, target: DropTargets.Candidate?): Boolean {
    val previous = drag.hoverPresentation
    if (target == null) {
      if (previous == null) return false
      clearHoverPresentation(drag)
      return true
    }

    val nextPoint = PointF((target.x * density).toFloat(), (target.y * density).toFloat())
    val nextAnchorX = target.anchorX.toFloat()
    val nextAnchorY = target.anchorY.toFloat()
    val nextWidthPx = (target.width * density).toFloat()
    val nextBitmap = overlayMarkerBitmap(target.id)
    val liftPx = HOVER_LIFT_DP * density

    if (previous?.id != target.id) {
      if (previous != null) restoreMarker(previous.id)
      Choreographer.getInstance().removeFrameCallback(hoverTick)
      if (nextBitmap != null) hideMarker(target.id) else liftMarker(target.id, liftPx)
      drag.hoverPresentation = HoverPresentation(
        id = target.id,
        point = nextPoint,
        anchorX = nextAnchorX,
        anchorY = nextAnchorY,
        widthPx = nextWidthPx,
        overlayBitmap = nextBitmap,
        animStartNanos = System.nanoTime(),
        animProgress = 0f,
      )
      Choreographer.getInstance().postFrameCallback(hoverTick)
      return true
    }

    val bitmapChanged = nextBitmap !== previous.overlayBitmap
    val geometryChanged =
      nextPoint != previous.point ||
        nextAnchorX != previous.anchorX ||
        nextAnchorY != previous.anchorY ||
        nextWidthPx != previous.widthPx
    if (!bitmapChanged && !geometryChanged) return false

    if (bitmapChanged) {
      if (nextBitmap != null) hideMarker(target.id) else liftMarker(target.id, liftPx)
    } else if (nextBitmap == null && nextPoint != previous.point) {
      liftMarker(target.id, liftPx)
    }
    drag.hoverPresentation = HoverPresentation(
      id = target.id,
      point = nextPoint,
      anchorX = nextAnchorX,
      anchorY = nextAnchorY,
      widthPx = nextWidthPx,
      overlayBitmap = nextBitmap,
      animStartNanos = previous.animStartNanos,
      animProgress = previous.animProgress,
    )
    return true
  }

  private fun clearHoverPresentation(drag: Drag) {
    Choreographer.getInstance().removeFrameCallback(hoverTick)
    val previous = drag.hoverPresentation ?: return
    drag.hoverPresentation = null
    restoreMarker(previous.id)
  }

  private fun drawHoverHighlight(canvas: Canvas, drag: Drag) {
    val presentation = drag.hoverPresentation ?: return
    val p = presentation.animProgress.coerceIn(0f, 1f)
    val inv = 1f - p
    val eased = 1f - inv * inv * inv

    val hx = presentation.point.x
    val hy = presentation.point.y
    if (eased > 0.001f) {
      val colorAlpha = Color.alpha(drag.highlightColor) / 255f
      if (colorAlpha > 0f) {
        val haloBase = max(presentation.widthPx * 0.55f, 18f * density).coerceAtMost(36f * density)
        val haloRadius = haloBase * (0.75f + 0.25f * eased)
        val shader = presentation.haloShader?.takeIf { presentation.haloShaderEased == eased } ?: run {
          val rgb = drag.highlightColor and 0x00FFFFFF
          val centerAlpha = (0x56 * colorAlpha * eased).toInt().coerceIn(0, 255)
          val midAlpha = (0x24 * colorAlpha * eased).toInt().coerceIn(0, 255)
          RadialGradient(
            hx,
            hy,
            max(haloRadius, 1f),
            intArrayOf((centerAlpha shl 24) or rgb, (midAlpha shl 24) or rgb, rgb),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP,
          ).also {
            presentation.haloShader = it
            presentation.haloShaderEased = eased
          }
        }
        drag.haloPaint.shader = shader
        canvas.drawCircle(hx, hy, haloRadius, drag.haloPaint)
      }

      // Subtle ground shadow ellipse under the lifted pin base.
      val shadowRx = min(max(presentation.widthPx * 0.28f, 7f * density), 14f * density) * (0.85f + 0.15f * eased)
      val shadowRy = shadowRx * 0.42f
      val shadowAlpha = (0x30 * eased).toInt().coerceIn(0, 255)
      drag.shadowPaint.color = shadowAlpha shl 24
      drag.shadowRect.set(hx - shadowRx, hy - shadowRy, hx + shadowRx, hy + shadowRy)
      canvas.drawOval(drag.shadowRect, drag.shadowPaint)
    }

    val bitmap = presentation.overlayBitmap ?: return
    val scale = 1f + HOVER_SCALE_DELTA * eased
    val liftPx = HOVER_LIFT_DP * density * eased
    canvas.save()
    canvas.translate(hx, hy - liftPx)
    canvas.scale(scale, scale)
    canvas.drawBitmap(
      bitmap,
      -presentation.anchorX * bitmap.width,
      -presentation.anchorY * bitmap.height,
      drag.bitmapPaint,
    )
    canvas.restore()
  }

  private fun startCord(route: MapRoute, press: PointF, target: PointF): Cord? {
    val preview = route.drag?.preview ?: return null
    val color = parseHexColor(route.strokeColor) ?: DEFAULT_COLOR
    if (preview.style != DragPreviewStyle.PEEL || !flatNorthUp() ||
      route.dashPattern != null || Color.alpha(color) != 255
    ) return null
    val xy = FloatArray(route.coordinates.size * 2)
    for ((index, coordinate) in route.coordinates.withIndex()) {
      val projected = project(coordinate) ?: return null
      xy[index * 2] = projected.x / density
      xy[index * 2 + 1] = projected.y / density
    }
    val bytes = PeelDragBridge.releaseOutputBytes(route.coordinates.size)
    if (bytes <= 0) return null
    val output = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
    val session = PeelDragBridge.startRelease(
      xy, press.x / density, press.y / density, target.x / density, target.y / density, output,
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

  private fun drawCord(canvas: Canvas, drag: Drag, cord: Cord) {
    val output = cord.output
    val count = output.getInt(0)
    val route = drag.route ?: return
    fun value(index: Int) = output.getFloat(index * 4) * density
    val routePx = cord.routePx
    drag.path.rewind()
    val pointCount = routePx.size / 2
    val left = output.getInt(4).coerceIn(0, pointCount)
    val right = output.getInt(8).coerceIn(0, pointCount)
    val startX = value(5)
    val startY = value(6)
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
      drag.path.cubicTo(value(i), value(i + 1), value(i + 2), value(i + 3), value(i + 4), value(i + 5))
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

  private fun dispatch(drag: Drag, phase: MapDragPhase, match: DropTargets.Match = EMPTY_MATCH) {
    val listener = onDrag ?: return
    val coordinate = unproject(drag.point) ?: return
    val includeTarget = phase == MapDragPhase.HOVER || phase == MapDragPhase.END
    val target = if (includeTarget) match.target else null
    val targetId = target?.id
    val targetPoint = target?.let { MapPoint(it.x, it.y) }
    val markerIds = if (includeTarget) match.markerIds.toTypedArray() else emptyArray()
    listener(
      MapDragEvent(
        phase,
        coordinate,
        drag.point.toMapPoint(),
        drag.route?.id,
        drag.routeIds,
        targetId,
        targetPoint,
        markerIds,
      ),
    )
  }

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
    const val HOVER_ANIM_NANOS = 120_000_000L
    const val HOVER_SCALE_DELTA = 0.18f
    const val HOVER_LIFT_DP = 4.5f
    val EMPTY_MATCH = DropTargets.Match(null, emptyList())
  }
}

/** `#RRGGBB` or `#RRGGBBAA` to an Android color, or null when absent. */
internal fun parseHexColor(hex: String?): Int? {
  if (hex == null) return null
  val rgb = if (hex.length == 9) hex.substring(1, 7) else hex.substring(1)
  val alpha = if (hex.length == 9) hex.substring(7) else "FF"
  return Color.parseColor("#$alpha$rgb")
}
