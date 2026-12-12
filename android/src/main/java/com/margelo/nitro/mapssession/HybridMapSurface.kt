package com.margelo.nitro.mapssession

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Canvas
import android.graphics.Point
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.SizeF
import android.view.MotionEvent
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.Keep
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.common.LifecycleState
import com.facebook.react.uimanager.ThemedReactContext
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.GoogleMapOptions
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.Dash
import com.google.android.gms.maps.model.Gap
import com.google.android.gms.maps.model.PatternItem
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.MapColorScheme
import com.google.android.gms.maps.model.MapStyleOptions
import com.google.android.gms.maps.model.Marker
import com.google.android.gms.maps.model.MarkerOptions
import com.google.android.gms.maps.model.PointOfInterest
import com.google.android.gms.maps.model.Polyline
import com.google.android.gms.maps.model.PolylineOptions
import com.google.android.gms.maps.model.StyleSpan
import com.margelo.nitro.core.Promise
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.Executors
import kotlin.math.roundToInt

@Keep
class HybridMapSurface @JvmOverloads constructor(
  private val reactContext: ThemedReactContext? = null,
) : HybridMapSurfaceSpec(), LifecycleEventListener {
  private val main = Handler(Looper.getMainLooper())
  private var host: SurfaceHost? = null
  private var nativeMapView: MapView? = null
  private var map: GoogleMap? = null
  private var attached = false
  private var resumed = false
  private var dropped = false
  private var signalledReady = false
  private var rendered = false
  private var signalledRendered = false
  private var optionsDirty = true
  private val markerStore = MarkerStore()
  private val routeStore = RouteStore()
  /** Set when the live map needs every stored marker and route, after it is created. */
  private var featuresNeedFull = true
  /** The wrapper sends a full feature change on each new ref; readiness waits for it. */
  private var featuresReceived = false
  /** The wrapper's first change has arrived and the live map has every stored feature. */
  private val hasFeatures: Boolean get() = featuresReceived && !featuresNeedFull
  private var cameraMoving = false
  /** The `initialFit` read at map creation, until the first nonempty layout applies it. */
  private var pendingFit: InitialFit? = null
  private class IconRequest(val source: MarkerImage)

  private class MarkerRecord(
    val handle: Marker,
    var position: LatLng,
    var anchor: MapPoint,
    var hoverAnchor: MapPoint? = null,
    var appliedAnchor: MapPoint = anchor,
    var appliedIcon: MarkerIcon? = null,
    var rank: Int = 0,
    var iconRequest: IconRequest? = null,
    var icon: MarkerIcon? = null,
    var hoverIconRequest: IconRequest? = null,
    var hoverIcon: MarkerIcon? = null,
    /** False until the first image result for a marker created with an image, so it never shows the default pin first. */
    var shown: Boolean = false,
  )
  private val markerRecords = mutableMapOf<String, MarkerRecord>()
  private var hoveredMarkerIds = HashSet<String>()
  private var hoverFallbackIcon: MarkerIcon? = null
  private var hoverFallbackAnchor: MapPoint? = null
  private var openCalloutMarkerId: String? = null
  private var applyingMarkers = false
  private var iconRefreshScheduled = false
  private val iconRefreshTask = Runnable {
    iconRefreshScheduled = false
    if (!attached || dropped || map == null) return@Runnable
    host?.drag?.geometryChanged(viewportChanged = false)
  }
  private val routeHandles = mutableMapOf<String, Polyline>()
  private val snapshots = mutableSetOf<Promise<String>>()

  override var provider: MapProvider = MapProvider.GOOGLE
  override var options: MapOptions? = null
    set(value) {
      field = value
      optionsDirty = true
    }
  override var initialCamera: InitialCamera? = null
  override var initialFit: InitialFit? = null
  override var onCameraMove: ((event: MapCameraEvent) -> Unit)? = null
  override var onReady: (() -> Unit)? = null
  override var onRendered: (() -> Unit)? = null
  override var onTap: ((event: MapTap) -> Unit)? = null
  override var onPoiTap: ((event: MapPoiTap) -> Unit)? = null
  override var onCalloutClose: ((markerId: String) -> Unit)? = null
  override var pinDragEnabled: Boolean? = null
  override var pinDragPreview: DragPreview? = null
  override var dropRadius: Double? = null
  override var dragRestMs: Double? = null
  override var onDrag: ((event: MapDragEvent) -> Unit)? = null
    set(value) {
      field = value
      host?.drag?.onDrag = value
    }

  override val view: View
    get() {
      host?.let { return it }
      val context = checkNotNull(reactContext) { "MapSurface must be mounted by React Native" }
      return SurfaceHost(context).also { host = it }
    }

  override fun afterUpdate() {
    if (!attached || dropped) return
    if (provider != MapProvider.GOOGLE) {
      releaseMap()
      return
    }
    val nextDropRadius = dropRadius ?: 0.0
    val radiusChanged = host?.drag?.dropRadius != nextDropRadius
    host?.drag?.pinEnabled = pinDragEnabled == true
    host?.drag?.pinPreview = pinDragPreview
    host?.drag?.dropRadius = nextDropRadius
    host?.drag?.dragRestMs = (dragRestMs ?: 0.0).coerceAtLeast(0.0).toLong()
    ensureMap()
    applyFeatures(radiusChanged = radiusChanged)
  }

  private fun ensureMap() {
    if (nativeMapView != null || provider != MapProvider.GOOGLE) return
    val context = checkNotNull(reactContext)
    pendingFit = initialFit
    val mapOptions = GoogleMapOptions().mapColorScheme(MapColorScheme.FOLLOW_SYSTEM)
    initialCamera?.takeIf { pendingFit == null }?.let {
      val target = try {
        CameraMath.paddedCenter(it.center, it.zoom, it.padding)
      } catch (error: IllegalArgumentException) {
        Log.w("MapSurface", "initialCamera padding ignored: ${error.message}")
        it.center
      }
      mapOptions.camera(CameraPosition.fromLatLngZoom(target.toLatLng(), it.zoom.toFloat()))
    }
    val view = MapView(context, mapOptions)
    nativeMapView = view
    val container = checkNotNull(host)
    container.addView(
      view,
      FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
    )
    view.onCreate(null)
    view.onStart()
    if (context.lifecycleState == LifecycleState.RESUMED) resumeMap()
    // React Native may keep the host's bounds on reattach without laying out the new child.
    container.layoutInPlace()
    view.getMapAsync { liveMap ->
      if (nativeMapView !== view || dropped) return@getMapAsync
      map = liveMap
      liveMap.setOnMapLoadedCallback {
        if (map === liveMap && attached && !dropped) {
          rendered = true
          signalReady()
        }
      }
      liveMap.setOnCameraMoveStartedListener {
        if (map === liveMap) cameraPhase(liveMap, MapCameraPhase.START)
      }
      liveMap.setOnCameraIdleListener {
        if (map === liveMap) cameraPhase(liveMap, MapCameraPhase.IDLE)
      }
      liveMap.uiSettings.isMapToolbarEnabled = false
      applyInitialFit()
      liveMap.setOnMapClickListener { coordinate ->
        if (!isCurrent(liveMap)) return@setOnMapClickListener
        cancelWaitingCallout()
        reportTap(liveMap, coordinate, null)
      }
      liveMap.setOnPoiClickListener { poi ->
        if (!isCurrent(liveMap)) return@setOnPoiClickListener
        // Closed here rather than relying on the SDK to close an info window on a POI tap.
        closeCallout()
        reportPoi(poi)
      }
      liveMap.setOnInfoWindowCloseListener { marker ->
        (marker.tag as? String)?.let(::notifyCalloutClosed)
      }
      liveMap.setOnMarkerClickListener { marker ->
        val id = marker.tag as? String
        reportTap(liveMap, marker.position, id)
        if (marker.title != null) {
          if (marker.isInfoWindowShown) {
            marker.hideInfoWindow()
            id?.let(::notifyCalloutClosed)
          } else {
            val previous = openCalloutMarkerId
            if (previous != null && previous != id) notifyCalloutClosed(previous)
            openCalloutMarkerId = id
            marker.showInfoWindow()
          }
        } else {
          // Consuming the click also skips the SDK closing another marker's window.
          closeCallout()
        }
        // Consumed so the SDK does not move the camera; the info window is toggled above instead.
        true
      }
      applyFeatures()
    }
  }

  /** The SDK can report several move starts during one animation; emit one START per IDLE. */
  private fun cameraPhase(liveMap: GoogleMap, phase: MapCameraPhase) {
    val moving = phase == MapCameraPhase.START
    host?.drag?.cameraMoving = moving
    if (cameraMoving == moving) return
    cameraMoving = moving
    if (attached && !dropped) onCameraMove?.invoke(MapCameraEvent(phase, liveMap.camera()))
  }

  /** Fits once the map exists and the host has a size; `signalReady` waits for it. */
  private fun applyInitialFit(viewportChanged: Boolean = false): Boolean {
    val fit = pendingFit ?: return false
    val liveMap = map ?: return false
    val (width, height) = viewSize() ?: return false
    pendingFit = null
    try {
      val camera = CameraMath.fit(CameraMath.bounds(fit.coordinates), width, height, fit.padding, fit.maxZoom, liveMap.cameraPosition.zoom.toDouble())
      moveCamera(liveMap, camera, 0.0)
    } catch (error: IllegalArgumentException) {
      Log.w("MapSurface", "initialFit ignored: ${error.message}")
    }
    if (viewportChanged) {
      host?.drag?.geometryChanged(viewportChanged = true, projection = liveMap.projection)
    }
    signalReady()
    return true
  }

  /** The host size in display points, or null before layout. */
  private fun viewSize(): Pair<Double, Double>? {
    val view = host ?: return null
    if (view.width == 0 || view.height == 0) return null
    val density = view.resources.displayMetrics.density.toDouble()
    return view.width / density to view.height / density
  }

  private fun moveCamera(liveMap: GoogleMap, camera: MapCamera, duration: Double) {
    val update = CameraUpdateFactory.newCameraPosition(CameraPosition(camera.center.toLatLng(), camera.zoom.toFloat(), 0f, 0f))
    if (duration > 0) liveMap.animateCamera(update, duration.roundToInt().coerceAtLeast(1), null) else liveMap.moveCamera(update)
  }

  private fun fitCamera(liveMap: GoogleMap, coordinates: Array<Coordinate>, fit: CameraFit?): MapCamera {
    val (width, height) = checkNotNull(viewSize()) { "MapSurface is not ready" }
    return CameraMath.fit(CameraMath.bounds(coordinates), width, height, fit?.padding, fit?.maxZoom, liveMap.cameraPosition.zoom.toDouble())
  }

  private fun signalReady() {
    if (!attached || map == null || !hasFeatures || pendingFit != null) return
    if (!signalledReady) onReady?.let {
      signalledReady = true
      it()
    }
    if (rendered && !signalledRendered) onRendered?.let {
      signalledRendered = true
      it()
    }
  }

  private fun clearFeatures() {
    host?.drag?.releaseFeatures()
    markerRecords.values.forEach { it.handle.remove() }
    routeHandles.values.forEach(Polyline::remove)
    markerRecords.clear()
    hoveredMarkerIds.clear()
    hoverFallbackIcon = null
    hoverFallbackAnchor = null
    openCalloutMarkerId = null
    routeHandles.clear()
    featuresNeedFull = true
  }

  private fun applyFeatures(radiusChanged: Boolean = false) {
    val liveMap = map ?: return
    val context = checkNotNull(reactContext)
    applyOptions(liveMap)
    if (featuresNeedFull) {
      featuresNeedFull = false
      applyDeltas(liveMap, context, markerStore.full(), routeStore.full())
    } else if (radiusChanged) {
      host?.drag?.dropRadiusChanged()
    }
    signalReady()
  }

  override fun applyFeatureChanges(changes: FeatureChanges) {
    main.post { receiveFeatureChanges(changes) }
  }

  private fun receiveFeatureChanges(changes: FeatureChanges) {
    if (dropped) return
    val markerDelta = changes.markers?.let(markerStore::apply)
    val routeDelta = changes.routes?.let(routeStore::apply)
    val liveMap = map
    if (attached && liveMap != null && !featuresNeedFull) {
      applyDeltas(liveMap, checkNotNull(reactContext), markerDelta, routeDelta)
    }
    if (!featuresReceived) {
      featuresReceived = true
      if (attached) applyFeatures()
    }
  }

  /**
   * The map gets markers before routes, so a route's anchor markers exist when its delta arrives.
   * The drag gets routes first, so a cancel lands before marker changes can publish hover for that route.
   */
  private fun applyDeltas(liveMap: GoogleMap, context: Context, markers: MarkerDelta?, routes: RouteDelta?) {
    if (markers != null) {
      applyMarkerDelta(liveMap, context, markers)
      cancelScheduledIconRefresh()
    }
    if (routes != null) applyRouteDelta(liveMap, context, routes)
    val drag = host?.drag ?: return
    if (routes != null) drag.commitRoutes(routes, routeStore.routesById)
    if (markers != null) drag.commitMarkers(markers, markerStore.markersById)
  }

  private fun applyOptions(liveMap: GoogleMap) {
    if (!optionsDirty) return
    optionsDirty = false
    val options = options
    val style = options?.mapStyle?.let(::MapStyleOptions)
    if (!liveMap.setMapStyle(style)) android.util.Log.w("MapSurface", "Google Maps rejected mapStyle")
    liveMap.mapType = if (options?.mapType == MapType.NONE) GoogleMap.MAP_TYPE_NONE else GoogleMap.MAP_TYPE_NORMAL
    liveMap.isBuildingsEnabled = options?.showsBuildings ?: true
    liveMap.isIndoorEnabled = options?.showsIndoors ?: true
    with(liveMap.uiSettings) {
      isScrollGesturesEnabled = options?.scrollEnabled ?: true
      isZoomGesturesEnabled = options?.zoomEnabled ?: true
      isRotateGesturesEnabled = options?.rotateEnabled ?: true
      isTiltGesturesEnabled = options?.pitchEnabled ?: true
    }
  }

  private fun applyMarkerDelta(liveMap: GoogleMap, context: Context, delta: MarkerDelta) {
    applyingMarkers = true
    try {
      for (id in delta.removed) {
        val record = markerRecords.remove(id) ?: continue
        if (hoveredMarkerIds.remove(id) && hoveredMarkerIds.isEmpty()) {
          hoverFallbackIcon = null
          hoverFallbackAnchor = null
        }
        if (openCalloutMarkerId == id) notifyCalloutClosed(id)
        record.handle.remove()
      }
      for ((_, marker) in delta.set) updateMarker(liveMap, context, marker)
      delta.ranked?.forEachIndexed { rank, marker ->
        val record = markerRecords[marker.id] ?: return@forEachIndexed
        if (record.rank == rank) return@forEachIndexed
        record.rank = rank
        val targetZ = if (marker.id in hoveredMarkerIds) HOVER_Z_OFFSET + rank else rank.toFloat()
        if (record.handle.zIndex != targetZ) record.handle.zIndex = targetZ
      }
    } finally {
      applyingMarkers = false
    }
  }

  /** Creates the marker handle, or updates its fields and icons. A new marker gets its rank from `ranked`. */
  private fun updateMarker(liveMap: GoogleMap, context: Context, marker: MapMarker) {
    val position = marker.coordinate.toLatLng()
    val anchor = marker.anchor ?: DEFAULT_ANCHOR
    val existing = markerRecords[marker.id]
    val record = existing ?: run {
      val image = marker.image
      val cachedIcon = image?.let { MarkerImages.cached(context, it) }
      val initialIcon = cachedIcon ?: if (image != null) BLANK_ICON else null
      val initiallyShown = image == null || cachedIcon != null
      liveMap.addMarker(
        MarkerOptions().position(position).title(marker.title).snippet(marker.description)
          .visible(initiallyShown)
          // The SDK uploads a new icon after it applies visibility, so a marker without one can draw the
          // default pin for a frame when its image arrives.
          .apply { if (initialIcon != null) icon(initialIcon.descriptor) },
      )?.let { handle ->
        handle.tag = marker.id
        handle.setAnchor(anchor.x.toFloat(), anchor.y.toFloat())
        MarkerRecord(
          handle, position, anchor, marker.hoverAnchor,
          appliedIcon = initialIcon,
          iconRequest = if (cachedIcon != null) IconRequest(image) else null,
          icon = cachedIcon,
          shown = initiallyShown,
        ).also { markerRecords[marker.id] = it }
      }
    } ?: return
    if (existing != null) {
      val native = record.handle
      if (record.position != position) {
        record.position = position
        native.position = position
      }
      val titleChanged = native.title != marker.title
      val snippetChanged = native.snippet != marker.description
      if (titleChanged) native.title = marker.title
      if (snippetChanged) native.snippet = marker.description
      // The SDK draws an open info window once, so a changed one is redrawn, or closed with its title.
      if ((titleChanged || snippetChanged) && openCalloutMarkerId == marker.id) {
        if (marker.title == null) closeCallout() else if (record.shown) native.showInfoWindow()
      }
      val anchorChanged = record.anchor != anchor
      val hoverAnchorChanged = record.hoverAnchor != marker.hoverAnchor
      if (anchorChanged) record.anchor = anchor
      if (hoverAnchorChanged) record.hoverAnchor = marker.hoverAnchor
      if (anchorChanged || (hoverAnchorChanged && marker.id in hoveredMarkerIds)) {
        applyMarkerIcon(marker.id, record)
      }
    }
    updateMarkerIcon(context, marker.id, record, marker.image)
    updateMarkerHoverIcon(context, marker.id, record, marker.hoverImage)
  }

  private fun applyRouteDelta(liveMap: GoogleMap, context: Context, delta: RouteDelta) {
    for (id in delta.removed) routeHandles.remove(id)?.remove()
    val density = context.resources.displayMetrics.density
    for ((old, route) in delta.geometry) {
      val points = route.coordinates.map { it.toLatLng() }
      val paint = linePaint(route, density)
      val existing = routeHandles[route.id]
      if (existing == null) {
        // Placed by the `ranked` step, which every added ID produces.
        val options = PolylineOptions().addAll(points).width(routeWidth(route, density)).zIndex(0f)
        if (paint.spans.isEmpty()) options.color(paint.color).pattern(paint.pattern) else options.addAllSpans(paint.spans)
        routeHandles[route.id] = liveMap.addPolyline(options)
      } else {
        // Spans are tied to the point list, so they are set again on the new points.
        existing.points = points
        if (old?.strokeWidth != route.strokeWidth) existing.width = routeWidth(route, density)
        applyLinePaint(existing, old, paint)
      }
    }
    for ((old, route) in delta.restyled) {
      val line = routeHandles[route.id] ?: continue
      if (old.strokeWidth != route.strokeWidth) line.width = routeWidth(route, density)
      if (old.strokeColor != route.strokeColor || !old.dashPattern.contentEquals(route.dashPattern) ||
        !old.spans.contentEquals(route.spans)
      ) {
        applyLinePaint(line, old, linePaint(route, density))
      }
    }
    delta.ranked?.forEachIndexed { index, route ->
      val order = index.toFloat()
      routeHandles[route.id]?.let { if (it.zIndex != order) it.zIndex = order }
    }
  }

  /** Either color spans, or the route color with optional dashes. */
  private class LinePaint(val color: Int, val spans: List<StyleSpan>, val pattern: List<PatternItem>?)

  /**
   * A route with spans ignores `dashPattern`, which only a caller bypassing the wrapper can set together
   * with spans.
   */
  private fun linePaint(route: MapRoute, density: Float): LinePaint {
    val color = routeColor(route)
    val spans = route.spans
    if (spans.isNullOrEmpty()) return LinePaint(color, emptyList(), route.dashPattern?.let { dashPattern(it, density) })
    val runs = colorRuns(spans.size, route.coordinates.size) { spans[it].from }
    val styleSpans = runs.map { run ->
      val runColor = if (run.color < 0) color else parseHexColor(spans[run.color].strokeColor) ?: color
      StyleSpan(runColor, run.end - run.start)
    }
    return LinePaint(color, styleSpans, null)
  }

  /** `old` is the route the line was last painted for; it says which of spans and pattern to clear. */
  private fun applyLinePaint(line: Polyline, old: MapRoute?, paint: LinePaint) {
    if (paint.spans.isEmpty()) {
      if (old?.hasSpans == true) line.spans = emptyList()
      line.pattern = paint.pattern
      line.color = paint.color
    } else {
      if (old?.dashPattern != null) line.pattern = null
      line.spans = paint.spans
    }
  }

  private val MapRoute.hasSpans: Boolean get() = !spans.isNullOrEmpty()

  private fun routeWidth(route: MapRoute, density: Float): Float =
    ((route.strokeWidth ?: 4.0) * density).coerceAtMost(Float.MAX_VALUE.toDouble()).toFloat()

  private fun routeColor(route: MapRoute): Int = parseHexColor(route.strokeColor) ?: Color.rgb(0, 122, 255)

  private fun scheduleIconRefresh() {
    if (iconRefreshScheduled) return
    val view = host ?: return
    iconRefreshScheduled = true
    view.postOnAnimation(iconRefreshTask)
  }

  private fun cancelScheduledIconRefresh() {
    if (!iconRefreshScheduled) return
    iconRefreshScheduled = false
    host?.removeCallbacks(iconRefreshTask)
  }

  private fun setHoverTargets(ids: Set<String>, fallbackIcon: MarkerIcon?, fallbackAnchor: MapPoint?) {
    val nextFallback = if (ids.isNotEmpty()) fallbackIcon else null
    val nextFallbackAnchor = if (ids.isNotEmpty()) fallbackAnchor else null
    val fallbackChanged = hoverFallbackIcon !== nextFallback || hoverFallbackAnchor != nextFallbackAnchor
    if (hoveredMarkerIds == ids && !fallbackChanged) return
    val previousIds = hoveredMarkerIds
    val nextIds = if (ids.isEmpty()) HashSet() else HashSet(ids)
    hoveredMarkerIds = nextIds
    hoverFallbackIcon = nextFallback
    hoverFallbackAnchor = nextFallbackAnchor
    for (id in previousIds) {
      if (id !in nextIds) {
        markerRecords[id]?.let { applyMarkerIcon(id, it) }
      }
    }
    for (id in nextIds) {
      if (fallbackChanged || id !in previousIds) {
        markerRecords[id]?.let { applyMarkerIcon(id, it) }
      }
    }
  }

  private fun applyMarkerIcon(id: String, record: MarkerRecord) {
    val hovered = id in hoveredMarkerIds
    val ownHover = if (hovered) record.hoverIcon else null
    val fallbackHover = if (hovered && ownHover == null) hoverFallbackIcon else null
    val icon = ownHover ?: fallbackHover ?: record.icon ?: BLANK_ICON.takeUnless { record.shown }
    val nextAnchor = when {
      ownHover != null -> record.hoverAnchor ?: record.anchor
      fallbackHover != null -> record.hoverAnchor ?: hoverFallbackAnchor ?: record.anchor
      else -> record.anchor
    }
    if (record.appliedIcon !== icon) {
      record.appliedIcon = icon
      record.handle.setIcon(icon?.descriptor)
    }
    if (record.appliedAnchor != nextAnchor) {
      record.appliedAnchor = nextAnchor
      record.handle.setAnchor(nextAnchor.x.toFloat(), nextAnchor.y.toFloat())
    }
    val targetZ = if (hovered) HOVER_Z_OFFSET + record.rank else record.rank.toFloat()
    if (record.handle.zIndex != targetZ) record.handle.zIndex = targetZ
  }

  private fun hideRoute(id: String) {
    routeHandles[id]?.isVisible = false
  }

  private fun restoreRoute(id: String) {
    routeHandles[id]?.isVisible = true
  }

  /** Alternating dash and gap lengths, from display points to pixels. */
  private fun dashPattern(lengths: DoubleArray, density: Float): List<PatternItem> =
    lengths.mapIndexed { index, points ->
      val pixels = (points * density).toFloat()
      if (index % 2 == 0) Dash(pixels) else Gap(pixels)
    }

  /**
   * Keeps the current icon until the new image loads, so a swap never shows the SDK's default pin in between.
   * A new marker stays hidden until its first result; a failed load shows the default pin.
   */
  private fun updateMarkerIcon(context: Context, id: String, record: MarkerRecord, source: MarkerImage?) {
    if (record.iconRequest?.source == source) return
    if (source == null) {
      record.iconRequest = null
      record.icon = null
      showMarker(id, record)
      return
    }
    val request = IconRequest(source)
    record.iconRequest = request
    val owner = WeakReference(this)
    MarkerImages.load(context, source) { result ->
      val current = owner.get() ?: return@load
      val live = current.markerRecords[id] ?: return@load
      if (live.iconRequest !== request) return@load
      live.icon = result.getOrNull()
      current.showMarker(id, live)
      if (!current.applyingMarkers) current.scheduleIconRefresh()
    }
  }

  /** Applies the loaded icon, then reveals a marker waiting for its first image result. */
  private fun showMarker(id: String, record: MarkerRecord) {
    val wasShown = record.shown
    record.shown = true
    applyMarkerIcon(id, record)
    if (wasShown) return
    record.handle.isVisible = true
    if (openCalloutMarkerId == id) record.handle.showInfoWindow()
  }

  /** The base icon's size in display points, or null while the marker is hidden. */
  private fun markerIconSize(id: String): SizeF? {
    val record = markerRecords[id]?.takeIf { it.shown } ?: return null
    val bitmap = record.icon?.bitmap
      ?: return SizeF(DropTargets.DEFAULT_PIN_WIDTH.toFloat(), DropTargets.DEFAULT_PIN_HEIGHT.toFloat())
    val density = host?.resources?.displayMetrics?.density ?: return null
    return SizeF(bitmap.width / density, bitmap.height / density)
  }

  private fun updateMarkerHoverIcon(context: Context, id: String, record: MarkerRecord, source: MarkerImage?) {
    if (record.hoverIconRequest?.source == source) return
    if (source == null) {
      record.hoverIconRequest = null
      record.hoverIcon = null
      if (id in hoveredMarkerIds) applyMarkerIcon(id, record)
      return
    }
    val request = IconRequest(source)
    record.hoverIconRequest = request
    val owner = WeakReference(this)
    MarkerImages.load(context, source) { result ->
      val current = owner.get() ?: return@load
      val live = current.markerRecords[id] ?: return@load
      if (live.hoverIconRequest !== request) return@load
      live.hoverIcon = result.getOrNull()
      if (id in current.hoveredMarkerIds) current.applyMarkerIcon(id, live)
    }
  }

  /** True while `liveMap` is this attached surface's map, so its SDK callbacks still apply. */
  private fun isCurrent(liveMap: GoogleMap): Boolean = attached && map === liveMap && !dropped

  private fun reportTap(liveMap: GoogleMap, coordinate: LatLng, markerId: String?) {
    if (!isCurrent(liveMap) || onTap == null) return
    host?.drag?.mapTapped(coordinate.toCoordinate(), markerId)
  }

  /** Called only for the current map. */
  private fun reportPoi(poi: PointOfInterest) {
    val emit = onPoiTap ?: return
    if (host?.drag?.isCapturing == true) return
    emit(MapPoiTap(poi.placeId, poi.name, poi.latLng.toCoordinate()))
  }

  /** Ends a callout still waiting for its marker; the SDK closes a shown info window itself. */
  private fun cancelWaitingCallout() {
    val id = openCalloutMarkerId ?: return
    if (markerRecords[id]?.shown == false) notifyCalloutClosed(id)
  }

  /** Closes the open or waiting callout. Every open path records its marker. */
  private fun closeCallout() {
    val id = openCalloutMarkerId ?: return
    markerRecords[id]?.handle?.hideInfoWindow()
    notifyCalloutClosed(id)
  }

  private fun <T> withMap(action: (GoogleMap) -> T): Promise<T> {
    val promise = Promise<T>()
    main.post {
      try {
        promise.resolve(action(requireLiveMap()))
      } catch (error: Exception) {
        promise.reject(error)
      }
    }
    return promise
  }

  private fun requireLiveMap(): GoogleMap {
    check(provider == MapProvider.GOOGLE) { "Apple Maps is unavailable on Android" }
    check(attached && !dropped) { "MapSurface is detached" }
    return checkNotNull(map) { "MapSurface is not ready" }
  }

  override fun setCamera(center: Coordinate, zoom: Double, move: CameraMove?) = withMap { liveMap ->
    CameraMath.requireCoordinate(center)
    CameraMath.requireZoom(zoom)
    val duration = CameraMath.duration(move?.duration)
    val target = CameraMath.paddedCenter(center, zoom, move?.padding)
    host?.drag?.cancel()
    moveCamera(liveMap, MapCamera(target, zoom), duration)
  }

  override fun getCamera() = withMap { it.camera() }

  override fun fitCoordinates(coordinates: Array<Coordinate>, fit: CameraFit?) = withMap { liveMap ->
    val duration = CameraMath.duration(fit?.duration)
    val camera = fitCamera(liveMap, coordinates, fit)
    host?.drag?.cancel()
    moveCamera(liveMap, camera, duration)
  }

  override fun cameraFor(coordinates: Array<Coordinate>, fit: CameraFit?) = withMap { fitCamera(it, coordinates, fit) }

  override fun revealCoordinates(coordinates: Array<Coordinate>, fit: CameraFit?) = withMap { liveMap ->
    val duration = CameraMath.duration(fit?.duration)
    // Computed first so invalid input rejects before anything moves.
    val target = fitCamera(liveMap, coordinates, fit)
    val (width, height) = checkNotNull(viewSize())
    val density = checkNotNull(host).resources.displayMetrics.density.toDouble()
    val projection = liveMap.projection
    val points = coordinates.map { coordinate ->
      val point = projection.toScreenLocation(coordinate.toLatLng())
      MapPoint(point.x / density, point.y / density)
    }
    when (val reveal = CameraMath.reveal(points, width, height, fit?.padding)) {
      CameraMath.Reveal.None -> CameraReveal.NONE
      CameraMath.Reveal.Fit -> {
        host?.drag?.cancel()
        moveCamera(liveMap, target, duration)
        CameraReveal.FIT
      }
      is CameraMath.Reveal.Pan -> {
        val current = liveMap.camera()
        host?.drag?.cancel()
        moveCamera(liveMap, MapCamera(CameraMath.offset(current.center, current.zoom, reveal.dx, reveal.dy), current.zoom), duration)
        CameraReveal.PAN
      }
    }
  }

  override fun project(coordinate: Coordinate) = withMap { liveMap ->
    val point = liveMap.projection.toScreenLocation(coordinate.toLatLng())
    val density = checkNotNull(reactContext).resources.displayMetrics.density.toDouble()
    MapPoint(point.x / density, point.y / density)
  }

  override fun unproject(point: MapPoint) = withMap { liveMap ->
    val density = checkNotNull(reactContext).resources.displayMetrics.density
    liveMap.projection.fromScreenLocation(Point((point.x * density).roundToInt(), (point.y * density).roundToInt())).toCoordinate()
  }

  private fun notifyCalloutClosed(id: String) {
    if (openCalloutMarkerId != id) return
    openCalloutMarkerId = null
    if (attached && !dropped) onCalloutClose?.invoke(id)
  }

  /** A hidden marker opens the callout when its first image result shows it. */
  override fun showCallout(markerId: String) = withMap {
    val record = requireNotNull(markerRecords[markerId]) { "Unknown marker" }
    val previous = openCalloutMarkerId
    if (previous != null && previous != markerId) {
      notifyCalloutClosed(previous)
      if (!record.shown) markerRecords[previous]?.handle?.hideInfoWindow()
    }
    openCalloutMarkerId = markerId
    if (record.shown) record.handle.showInfoWindow()
  }

  override fun hideCallout() = withMap { closeCallout() }

  override fun queryFeatures(point: MapPoint, radius: Double) = withMap {
    checkNotNull(host).drag.queryFeatures(point, radius)
  }

  override fun cancelDrag() = withMap { host?.drag?.cancel(); Unit }

  override fun takeSnapshot(): Promise<String> {
    val promise = Promise<String>()
    main.post {
      try {
        val liveMap = requireLiveMap()
        val view = checkNotNull(nativeMapView)
        check(resumed && rendered && view.width > 0 && view.height > 0) {
          "MapSurface must render a frame in the foreground before taking a snapshot"
        }
        val destination = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        snapshots.add(promise)
        liveMap.snapshot({ bitmap ->
          if (!snapshots.contains(promise)) return@snapshot
          if (bitmap == null) {
            snapshots.remove(promise)
            promise.reject(IllegalStateException("The map returned an empty snapshot"))
          } else {
            writeSnapshot(bitmap, promise)
          }
        }, destination)
      } catch (error: Exception) {
        snapshots.remove(promise)
        promise.reject(error)
      }
    }
    return promise
  }

  private fun writeSnapshot(bitmap: Bitmap, promise: Promise<String>) {
    val directory = checkNotNull(reactContext).cacheDir
    snapshotWriter.execute {
      var file: File? = null
      val result = runCatching {
        val destination = File.createTempFile("nitro-map-", ".png", directory)
        file = destination
        destination.outputStream().use {
          check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) { "Map snapshot encoding failed" }
        }
        destination.toURI().toString()
      }
      main.post {
        if (!snapshots.remove(promise)) {
          file?.delete()
          return@post
        }
        result.fold(promise::resolve) {
          file?.delete()
          promise.reject(it)
        }
      }
    }
  }

  private fun rejectSnapshots() {
    val pending = snapshots.toList()
    snapshots.clear()
    pending.forEach { it.reject(IllegalStateException("MapSurface detached during snapshot")) }
  }

  private fun resumeMap() {
    if (resumed) return
    val view = nativeMapView ?: return
    view.onResume()
    resumed = true
  }

  override fun onHostResume() {
    if (attached && !dropped) resumeMap()
  }

  override fun onHostPause() {
    host?.drag?.cancel()
    if (!resumed) return
    nativeMapView?.onPause()
    resumed = false
  }

  override fun onHostDestroy() {
    releaseMap()
  }

  private fun releaseMap() {
    cancelScheduledIconRefresh()
    optionsDirty = true
    rejectSnapshots()
    clearFeatures()
    onHostPause()
    nativeMapView?.let { view ->
      view.onStop()
      view.onDestroy()
      host?.removeView(view)
    }
    nativeMapView = null
    map = null
    host?.drag?.cameraMoving = false
    cameraMoving = false
    pendingFit = null
    signalledReady = false
    rendered = false
    signalledRendered = false
  }

  override fun onDropView() {
    if (dropped) return
    dropped = true
    reactContext?.removeLifecycleEventListener(this)
    releaseMap()
    onReady = null
    onRendered = null
    onTap = null
    onPoiTap = null
    onCalloutClose = null
    onDrag = null
    onCameraMove = null
    markerStore.clear()
    routeStore.clear()
    featuresReceived = false
  }

  private inner class SurfaceHost(context: Context) : FrameLayout(context) {
    val drag = SurfaceDrag(
      this,
      projection = { map?.projection },
      flatNorthUp = { map?.cameraPosition?.let { it.tilt == 0f && it.bearing == 0f } == true },
      hideRoute = this@HybridMapSurface::hideRoute,
      restoreRoute = this@HybridMapSurface::restoreRoute,
      markerIconSize = this@HybridMapSurface::markerIconSize,
      setHoverTargets = this@HybridMapSurface::setHoverTargets,
      dispatchToMap = { event -> super.dispatchTouchEvent(event) },
      emitTap = { event -> onTap?.invoke(event) },
    ).apply { onDrag = this@HybridMapSurface.onDrag }

    private var layoutPending = false
    private val layoutTask = Runnable { layoutInPlace() }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean =
      drag.dispatchTouch(event)

    // React Native's parents ignore requestLayout, so lay out MapView's own changes here.
    // The attachment check also covers calls from FrameLayout's constructor, before layoutTask exists.
    override fun requestLayout() {
      super.requestLayout()
      if (layoutPending || !isAttachedToWindow) return
      layoutPending = true
      post(layoutTask)
    }

    private fun cancelLayout() {
      if (!layoutPending) return
      layoutPending = false
      removeCallbacks(layoutTask)
    }

    /** Measures and lays out the children within the current bounds. */
    fun layoutInPlace() {
      cancelLayout()
      if (width <= 0 || height <= 0) return
      measure(
        MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
        MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY),
      )
      layout(left, top, right, bottom)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
      super.onLayout(changed, left, top, right, bottom)
      val didInitialFit = applyInitialFit(viewportChanged = changed)
      if (changed && !didInitialFit) {
        drag.geometryChanged(viewportChanged = true, projection = map?.projection)
      }
    }

    override fun dispatchDraw(canvas: Canvas) {
      super.dispatchDraw(canvas)
      if (!drag.hasOverlay) return
      val saved = canvas.save()
      canvas.clipRect(0, 0, width, height)
      try {
        drag.draw(canvas)
      } finally {
        canvas.restoreToCount(saved)
      }
    }

    override fun onAttachedToWindow() {
      super.onAttachedToWindow()
      if (dropped) return
      attached = true
      reactContext?.addLifecycleEventListener(this@HybridMapSurface)
      afterUpdate()
    }

    override fun onDetachedFromWindow() {
      attached = false
      reactContext?.removeLifecycleEventListener(this@HybridMapSurface)
      releaseMap()
      cancelLayout()
      super.onDetachedFromWindow()
    }
  }

  private fun Coordinate.toLatLng() = LatLng(latitude, longitude)
  private fun LatLng.toCoordinate() = Coordinate(latitude, longitude)
  private fun GoogleMap.camera() = cameraPosition.let { MapCamera(it.target.toCoordinate(), it.zoom.toDouble()) }

  private companion object {
    const val HOVER_Z_OFFSET = 1_000_000f
    val snapshotWriter = Executors.newSingleThreadExecutor()
    val DEFAULT_ANCHOR = MapPoint(0.5, 1.0)
    val BLANK_ICON = MarkerIcon(Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888))
  }
}
