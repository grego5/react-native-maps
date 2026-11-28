package com.margelo.nitro.mapssession

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Canvas
import android.graphics.Point
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Choreographer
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
import com.google.android.gms.maps.Projection
import com.google.android.gms.maps.model.BitmapDescriptorFactory
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.Dash
import com.google.android.gms.maps.model.Gap
import com.google.android.gms.maps.model.PatternItem
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.MapStyleOptions
import com.google.android.gms.maps.model.Marker
import com.google.android.gms.maps.model.MarkerOptions
import com.google.android.gms.maps.model.PointOfInterest
import com.google.android.gms.maps.model.Polyline
import com.google.android.gms.maps.model.PolylineOptions
import com.margelo.nitro.core.Promise
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.Executors
import kotlin.math.abs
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
  private var markersDirty = true
  private var routesDirty = true
  private var hasFeatures = false
  private var cameraMoving = false
  /** The `initialFit` read at map creation, until the first nonempty layout applies it. */
  private var pendingFit: InitialFit? = null
  private class IconRequest(val source: MarkerImage)

  private class MarkerRecord(
    val handle: Marker,
    var baseCoordinate: Coordinate,
    var basePosition: LatLng,
    var displayedPosition: LatLng,
    var anchor: MapPoint,
    var dropTarget: Boolean = false,
    var zIndex: Double = 0.0,
    var inputIndex: Int = 0,
    var iconRequest: IconRequest? = null,
    var bitmap: Bitmap? = null,
    var hoverIconRequest: IconRequest? = null,
    var hoverBitmap: Bitmap? = null,
    var currentDx: Double = 0.0,
    var currentDy: Double = 0.0,
    var startDx: Double = 0.0,
    var startDy: Double = 0.0,
    var targetDx: Double = 0.0,
    var targetDy: Double = 0.0,
    var animStartNanos: Long = 0L,
    var animating: Boolean = false,
  )
  private val markerRecords = mutableMapOf<String, MarkerRecord>()
  private var hoveredMarkerId: String? = null
  private var hoverFallbackBitmap: Bitmap? = null
  private var openCalloutMarkerId: String? = null
  private var applyingMarkers = false
  private var layoutDirty = false
  private var lastLayoutZoom = Double.NaN
  private var layoutAnimating = false
  private val layoutTick = Choreographer.FrameCallback { frameTimeNanos ->
    stepMarkerLayoutAnimation(frameTimeNanos)
  }
  private var iconRefreshScheduled = false
  private val iconRefreshTask = Runnable {
    iconRefreshScheduled = false
    if (!attached || dropped || map == null) return@Runnable
    refreshLayoutGeometry(animate = true)
  }
  private val routeHandles = mutableMapOf<String, Polyline>()
  private var appliedRoutes: Map<String, MapRoute> = emptyMap()
  private val snapshots = mutableSetOf<Promise<String>>()

  override var markers: Array<MapMarker> = emptyArray()
    set(value) {
      field = value
      markersDirty = true
    }
  override var routes: Array<MapRoute> = emptyArray()
    set(value) {
      field = value
      routesDirty = true
    }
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
  override var clusterMarkers: Boolean? = null
    set(value) {
      if (field != value) {
        field = value
        layoutDirty = true
      }
    }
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
    val view = initialCamera?.takeIf { pendingFit == null }?.let {
      val target = try {
        CameraMath.paddedCenter(it.center, it.zoom, it.padding)
      } catch (error: IllegalArgumentException) {
        Log.w("MapSurface", "initialCamera padding ignored: ${error.message}")
        it.center
      }
      MapView(context, GoogleMapOptions().camera(CameraPosition.fromLatLngZoom(target.toLatLng(), it.zoom.toFloat())))
    } ?: MapView(context)
    nativeMapView = view
    checkNotNull(host).addView(
      view,
      FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
    )
    view.onCreate(null)
    view.onStart()
    if (context.lifecycleState == LifecycleState.RESUMED) resumeMap()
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
      liveMap.setOnCameraMoveListener {
        if (map === liveMap) onCameraFrame(liveMap)
      }
      liveMap.setOnCameraIdleListener {
        if (map === liveMap) cameraPhase(liveMap, MapCameraPhase.IDLE)
      }
      liveMap.uiSettings.isMapToolbarEnabled = false
      applyInitialFit()
      liveMap.setOnMapClickListener { coordinate -> reportTap(liveMap, coordinate, null) }
      liveMap.setOnPoiClickListener { poi -> reportPoi(liveMap, poi) }
      liveMap.setOnInfoWindowCloseListener { marker ->
        (marker.tag as? String)?.let(::notifyCalloutClosed)
      }
      liveMap.setOnMarkerClickListener { marker ->
        val id = marker.tag as? String
        val record = id?.let(markerRecords::get)
        reportTap(
          liveMap,
          record?.basePosition ?: marker.position,
          id,
          pointPosition = record?.displayedPosition ?: marker.position,
        )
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
    if (!moving) refreshLayoutGeometry(animate = true)
    if (cameraMoving == moving) return
    cameraMoving = moving
    if (attached && !dropped) onCameraMove?.invoke(MapCameraEvent(phase, liveMap.camera()))
  }

  private fun onCameraFrame(liveMap: GoogleMap) {
    if (clusterMarkers == false || markers.size <= 1) return
    val camera = liveMap.cameraPosition
    if (camera.tilt != 0f || camera.bearing != 0f) return
    val zoom = camera.zoom.toDouble()
    if (lastLayoutZoom.isFinite() && abs(zoom - lastLayoutZoom) <= 0.005) return
    updateMarkerLayout(liveMap, animate = true, notifyDrag = false)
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
    refreshLayoutGeometry(animate = false, viewportChanged = viewportChanged)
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
    stopLayoutAnimation()
    host?.drag?.cancel()
    markerRecords.values.forEach { it.handle.remove() }
    routeHandles.values.forEach(Polyline::remove)
    markerRecords.clear()
    hoveredMarkerId = null
    hoverFallbackBitmap = null
    openCalloutMarkerId = null
    lastLayoutZoom = Double.NaN
    routeHandles.clear()
    appliedRoutes = emptyMap()
    host?.drag?.commitFeatures(markers = emptyList(), routes = appliedRoutes)
  }

  private fun applyFeatures(radiusChanged: Boolean = false) {
    val liveMap = map ?: return
    val context = checkNotNull(reactContext)
    applyOptions(liveMap)
    val hadMarkersChange = markersDirty
    val hadRoutesChange = routesDirty
    val hadLayoutChange = layoutDirty
    val initialMount = markerRecords.isEmpty()
    val markersLayoutChanged = applyMarkers(liveMap, context)
    applyRoutes(liveMap, context)
    val needsLayout = markersLayoutChanged || hadLayoutChange
    if (needsLayout) {
      cancelScheduledIconRefresh()
      updateMarkerLayout(liveMap, animate = !initialMount, notifyDrag = false)
    }
    if (hadMarkersChange || hadRoutesChange) {
      host?.drag?.commitFeatures(
        markers = if (hadMarkersChange) markers.asList() else null,
        routes = if (hadRoutesChange) appliedRoutes else null,
        geometryChanged = needsLayout,
        radiusChanged = radiusChanged,
      )
    } else if (hadLayoutChange) {
      host?.drag?.geometryChanged(viewportChanged = false)
    } else if (radiusChanged) {
      host?.drag?.dropRadiusChanged()
    }
    hasFeatures = true
    signalReady()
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

  private fun applyMarkers(liveMap: GoogleMap, context: Context): Boolean {
    if (!markersDirty) return false
    markersDirty = false
    var layoutAffected = false
    val inputIndices = HashMap<String, Int>(markers.size)
    for (i in markers.indices) inputIndices[markers[i].id] = i
    if (markerRecords.isNotEmpty()) {
      val removed = markerRecords.entries.removeAll { (id, record) ->
        if (id in inputIndices) false else {
          if (hoveredMarkerId == id) {
            hoveredMarkerId = null
            hoverFallbackBitmap = null
          }
          if (openCalloutMarkerId == id) notifyCalloutClosed(id)
          record.handle.remove()
          true
        }
      }
      if (removed) layoutAffected = true
    }
    // Ranks keep equal zIndex values in input order, which the SDK does not guarantee for equal floats.
    val ordered = markersInOrder(markers)
    applyingMarkers = true
    try {
      for (rank in ordered.indices) {
        val marker = ordered[rank]
        val position = marker.coordinate.toLatLng()
        val anchor = marker.anchor ?: DEFAULT_ANCHOR
        val zIndex = marker.zIndex ?: 0.0
        val inputIndex = inputIndices[marker.id] ?: rank
        val existing = markerRecords[marker.id]
        val record = existing ?: liveMap.addMarker(
          MarkerOptions().position(position).title(marker.title).snippet(marker.description),
        )?.let { handle ->
          handle.tag = marker.id
          handle.setAnchor(anchor.x.toFloat(), anchor.y.toFloat())
          layoutAffected = true
          MarkerRecord(handle, marker.coordinate, position, position, anchor, marker.dropTarget == true, zIndex, inputIndex)
            .also { markerRecords[marker.id] = it }
        } ?: continue
        record.dropTarget = marker.dropTarget == true
        val native = record.handle
        if (record.basePosition != position) {
          record.baseCoordinate = marker.coordinate
          record.basePosition = position
          layoutAffected = true
          if (record.currentDx == 0.0 && record.currentDy == 0.0 && !record.animating) {
            record.displayedPosition = position
            native.position = position
          }
        }
        if (native.title != marker.title) native.title = marker.title
        if (native.snippet != marker.description) native.snippet = marker.description
        if (record.anchor != anchor) {
          record.anchor = anchor
          native.setAnchor(anchor.x.toFloat(), anchor.y.toFloat())
          layoutAffected = true
        }
        if (record.zIndex != zIndex) {
          record.zIndex = zIndex
          layoutAffected = true
        }
        if (record.inputIndex != inputIndex) {
          record.inputIndex = inputIndex
          layoutAffected = true
        }
        if (native.zIndex != rank.toFloat()) native.zIndex = rank.toFloat()
        if (updateMarkerIcon(context, marker.id, record, marker.image)) layoutAffected = true
        updateMarkerHoverIcon(context, marker.id, record, marker.hoverImage)
      }
    } finally {
      applyingMarkers = false
    }
    return layoutAffected
  }

  private fun applyRoutes(liveMap: GoogleMap, context: Context) {
    if (!routesDirty) return
    routesDirty = false
    val nextApplied = LinkedHashMap<String, MapRoute>(routes.size)
    for (route in routes) nextApplied[route.id] = route
    if (routeHandles.isNotEmpty()) {
      routeHandles.entries.removeAll { (id, line) ->
        if (id in nextApplied) false else {
          line.remove()
          true
        }
      }
    }
    val density = context.resources.displayMetrics.density
    val orderedRoutes = routesInOrder(routes)
    for (index in orderedRoutes.indices) {
      val route = orderedRoutes[index]
      val existing = routeHandles[route.id]
      val order = index.toFloat()
      val width = ((route.strokeWidth ?: 4.0) * density)
        .coerceAtMost(Float.MAX_VALUE.toDouble()).toFloat()
      val color = parseHexColor(route.strokeColor) ?: Color.rgb(0, 122, 255)
      if (existing == null) {
        routeHandles[route.id] = liveMap.addPolyline(
          PolylineOptions()
            .addAll(route.coordinates.map { it.toLatLng() })
            .width(width)
            .color(color)
            .pattern(route.dashPattern?.let { dashPattern(it, density) })
            .zIndex(order),
        )
      } else {
        val previous = appliedRoutes[route.id]
        if (!route.coordinates.contentEquals(previous?.coordinates)) {
          existing.points = route.coordinates.map { it.toLatLng() }
        }
        if (existing.zIndex != order) existing.zIndex = order
        if (existing.width != width) existing.width = width
        if (existing.color != color) existing.color = color
        if (!route.dashPattern.contentEquals(previous?.dashPattern)) {
          existing.pattern = route.dashPattern?.let { dashPattern(it, density) }
        }
      }
    }
    appliedRoutes = nextApplied
  }

  private fun markersInOrder(items: Array<MapMarker>): List<MapMarker> {
    var sorted = true
    var prev = Double.NEGATIVE_INFINITY
    for (item in items) {
      val z = item.zIndex ?: 0.0
      if (z < prev) {
        sorted = false
        break
      }
      prev = z
    }
    return if (sorted) items.asList() else items.sortedBy { it.zIndex ?: 0.0 }
  }

  private fun routesInOrder(items: Array<MapRoute>): List<MapRoute> {
    var sorted = true
    var prev = Double.NEGATIVE_INFINITY
    for (item in items) {
      val z = item.zIndex ?: 0.0
      if (z < prev) {
        sorted = false
        break
      }
      prev = z
    }
    return if (sorted) items.asList() else items.sortedBy { it.zIndex ?: 0.0 }
  }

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

  private fun startLayoutAnimation() {
    if (layoutAnimating) return
    layoutAnimating = true
    Choreographer.getInstance().postFrameCallback(layoutTick)
  }

  private fun stopLayoutAnimation() {
    if (!layoutAnimating) return
    layoutAnimating = false
    Choreographer.getInstance().removeFrameCallback(layoutTick)
  }

  private fun stepMarkerLayoutAnimation(frameTimeNanos: Long) {
    layoutAnimating = false
    val liveMap = map ?: return
    val view = host ?: return
    if (dropped || !attached || view.width == 0 || view.height == 0) return
    val camera = liveMap.cameraPosition
    val flatNorthUp = camera.tilt == 0f && camera.bearing == 0f
    val zoom = camera.zoom.toDouble()
    val proj = if (flatNorthUp) null else liveMap.projection
    val density = view.resources.displayMetrics.density
    var anyAnimating = false
    var dropTargetMoved = false

    for (record in markerRecords.values) {
      if (!record.animating) continue
      if (record.dropTarget) dropTargetMoved = true
      val elapsed = (frameTimeNanos - record.animStartNanos).coerceAtLeast(0L)
      val t = (elapsed.toDouble() / LAYOUT_ANIM_NANOS.toDouble()).coerceIn(0.0, 1.0)
      val inv = 1.0 - t
      val eased = 1.0 - inv * inv * inv
      if (t >= 1.0) {
        record.animating = false
        record.currentDx = record.targetDx
        record.currentDy = record.targetDy
      } else {
        record.currentDx = record.startDx + (record.targetDx - record.startDx) * eased
        record.currentDy = record.startDy + (record.targetDy - record.startDy) * eased
        anyAnimating = true
      }
      applyDisplayedPosition(record, flatNorthUp, zoom, proj, density)
    }

    if (anyAnimating) startLayoutAnimation()
    if (dropTargetMoved && !cameraMoving && host?.drag?.isCapturing == true) {
      host?.drag?.geometryChanged(viewportChanged = false)
    }
  }

  private fun refreshLayoutGeometry(animate: Boolean = false, viewportChanged: Boolean = false) {
    cancelScheduledIconRefresh()
    val liveMap = map ?: return
    val view = host ?: return
    if (view.width == 0 || view.height == 0) {
      view.drag.geometryChanged(viewportChanged = viewportChanged, projection = null)
      return
    }
    updateMarkerLayout(liveMap, animate = animate, notifyDrag = true, viewportChanged = viewportChanged)
  }

  private fun updateMarkerLayout(
    liveMap: GoogleMap,
    animate: Boolean,
    notifyDrag: Boolean,
    viewportChanged: Boolean = false,
  ) {
    val view = host ?: return
    if (view.width == 0 || view.height == 0) return
    layoutDirty = false
    val density = view.resources.displayMetrics.density
    val camera = liveMap.cameraPosition
    val flatNorthUp = camera.tilt == 0f && camera.bearing == 0f
    val zoom = camera.zoom.toDouble()
    val center = camera.target.toCoordinate()
    lastLayoutZoom = zoom
    val enabled = clusterMarkers != false

    var proj: Projection? = null
    fun requireProj(): Projection = proj ?: liveMap.projection.also { proj = it }

    val offsets: Map<String, MarkerLayout.Offset> = if (!enabled || markers.size <= 1) {
      emptyMap()
    } else {
      val items = ArrayList<MarkerLayout.Item>(markers.size)
      for (index in markers.indices) {
        val marker = markers[index]
        val record = markerRecords[marker.id] ?: continue
        val px: Double
        val py: Double
        if (flatNorthUp) {
          val offset = CameraMath.pointOffset(center, record.baseCoordinate, zoom)
          px = offset.x
          py = offset.y
        } else {
          val screen = requireProj().toScreenLocation(record.basePosition)
          px = screen.x / density.toDouble()
          py = screen.y / density.toDouble()
        }
        val bitmap = record.bitmap
        val widthDp = bitmap?.let { it.width / density.toDouble() } ?: DropTargets.DEFAULT_PIN_WIDTH
        val heightDp = bitmap?.let { it.height / density.toDouble() } ?: DropTargets.DEFAULT_PIN_HEIGHT
        items.add(
          MarkerLayout.Item(
            id = marker.id,
            x = px,
            y = py,
            width = widthDp,
            height = heightDp,
            anchorX = record.anchor.x,
            anchorY = record.anchor.y,
            zIndex = marker.zIndex ?: 0.0,
            index = index,
          ),
        )
      }
      MarkerLayout.layout(items, MarkerLayout.DEFAULT_MARGIN)
    }

    val now = System.nanoTime()
    var anyAnimating = false
    for ((id, record) in markerRecords) {
      val next = offsets[id] ?: MarkerLayout.ZERO
      val snappingZero = next == MarkerLayout.ZERO && (record.targetDx != 0.0 || record.targetDy != 0.0)
      val targetChanged = snappingZero || abs(next.dx - record.targetDx) > 0.25 || abs(next.dy - record.targetDy) > 0.25
      if (targetChanged) {
        if (animate) {
          record.startDx = record.currentDx
          record.startDy = record.currentDy
          record.targetDx = next.dx
          record.targetDy = next.dy
          record.animStartNanos = now
          record.animating = true
        } else {
          record.currentDx = next.dx
          record.currentDy = next.dy
          record.targetDx = next.dx
          record.targetDy = next.dy
          record.animating = false
        }
      } else if (!animate && record.animating) {
        record.currentDx = next.dx
        record.currentDy = next.dy
        record.targetDx = next.dx
        record.targetDy = next.dy
        record.animating = false
      }
      if (record.animating) anyAnimating = true
      applyDisplayedPosition(record, flatNorthUp, zoom, if (flatNorthUp) null else requireProj(), density)
    }

    if (anyAnimating) startLayoutAnimation() else stopLayoutAnimation()

    if (notifyDrag) {
      val dragProj = if (viewportChanged) requireProj() else null
      view.drag.geometryChanged(viewportChanged = viewportChanged, projection = dragProj)
    }
  }

  private fun applyDisplayedPosition(
    record: MarkerRecord,
    flatNorthUp: Boolean,
    zoom: Double,
    proj: Projection?,
    density: Float,
  ) {
    val nextPosition = if (record.currentDx == 0.0 && record.currentDy == 0.0) {
      record.basePosition
    } else if (flatNorthUp) {
      CameraMath.offset(record.baseCoordinate, zoom, record.currentDx, record.currentDy).toLatLng()
    } else if (proj != null) {
      val baseScreen = proj.toScreenLocation(record.basePosition)
      proj.fromScreenLocation(
        Point(
          (baseScreen.x + record.currentDx * density).roundToInt(),
          (baseScreen.y + record.currentDy * density).roundToInt(),
        ),
      ) ?: record.basePosition
    } else {
      record.basePosition
    }
    if (record.displayedPosition != nextPosition) {
      record.displayedPosition = nextPosition
      record.handle.position = nextPosition
    }
  }

  private fun setHoverTarget(id: String?, fallbackBitmap: Bitmap?) {
    val previousId = hoveredMarkerId
    val nextFallback = if (id != null) fallbackBitmap else null
    if (previousId == id && hoverFallbackBitmap === nextFallback) return
    hoveredMarkerId = id
    hoverFallbackBitmap = nextFallback
    if (previousId != null && previousId != id) {
      markerRecords[previousId]?.let { applyMarkerIcon(previousId, it) }
    }
    if (id != null) {
      markerRecords[id]?.let { applyMarkerIcon(id, it) }
    }
  }

  private fun applyMarkerIcon(id: String, record: MarkerRecord) {
    val hoverBitmap = if (hoveredMarkerId == id) record.hoverBitmap ?: hoverFallbackBitmap else null
    val iconBitmap = hoverBitmap ?: record.bitmap
    record.handle.setIcon(iconBitmap?.let(BitmapDescriptorFactory::fromBitmap))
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

  private fun updateMarkerIcon(context: Context, id: String, record: MarkerRecord, source: MarkerImage?): Boolean {
    if (record.iconRequest?.source == source) return false
    record.bitmap = null
    applyMarkerIcon(id, record)
    if (source == null) {
      record.iconRequest = null
      return true
    }
    val request = IconRequest(source)
    record.iconRequest = request
    val owner = WeakReference(this)
    MarkerImages.load(context, source) { result ->
      val current = owner.get() ?: return@load
      val live = current.markerRecords[id] ?: return@load
      if (live.iconRequest !== request) return@load
      val bitmap = result.getOrNull() ?: return@load
      live.bitmap = bitmap
      current.applyMarkerIcon(id, live)
      if (!current.applyingMarkers) current.scheduleIconRefresh()
    }
    return true
  }

  private fun updateMarkerHoverIcon(context: Context, id: String, record: MarkerRecord, source: MarkerImage?) {
    if (record.hoverIconRequest?.source == source) return
    record.hoverBitmap = null
    if (hoveredMarkerId == id) applyMarkerIcon(id, record)
    if (source == null) {
      record.hoverIconRequest = null
      return
    }
    val request = IconRequest(source)
    record.hoverIconRequest = request
    val owner = WeakReference(this)
    MarkerImages.load(context, source) { result ->
      val current = owner.get() ?: return@load
      val live = current.markerRecords[id] ?: return@load
      if (live.hoverIconRequest !== request) return@load
      val bitmap = result.getOrNull() ?: return@load
      live.hoverBitmap = bitmap
      if (current.hoveredMarkerId == id) current.applyMarkerIcon(id, live)
    }
  }

  private fun reportTap(
    liveMap: GoogleMap,
    coordinate: LatLng,
    markerId: String?,
    pointPosition: LatLng = coordinate,
  ) {
    if (!attached || map !== liveMap || dropped || onTap == null) return
    host?.drag?.mapTapped(coordinate.toCoordinate(), markerId, pointPosition)
  }

  private fun reportPoi(liveMap: GoogleMap, poi: PointOfInterest) {
    val emit = onPoiTap ?: return
    if (!attached || map !== liveMap || dropped || host?.drag?.isCapturing == true) return
    emit(MapPoiTap(poi.placeId, poi.name, poi.latLng.toCoordinate()))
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

  override fun showCallout(markerId: String) = withMap {
    val record = requireNotNull(markerRecords[markerId]) { "Unknown marker" }
    val previous = openCalloutMarkerId
    if (previous != null && previous != markerId) notifyCalloutClosed(previous)
    openCalloutMarkerId = markerId
    record.handle.showInfoWindow()
  }

  override fun hideCallout() = withMap {
    val openId = openCalloutMarkerId
    markerRecords.values.firstOrNull { it.handle.isInfoWindowShown }?.handle?.hideInfoWindow()
    if (openId != null) notifyCalloutClosed(openId)
    Unit
  }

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
    stopLayoutAnimation()
    optionsDirty = true
    markersDirty = true
    routesDirty = true
    hasFeatures = false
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
    markers = emptyArray()
    routes = emptyArray()
  }

  private inner class SurfaceHost(context: Context) : FrameLayout(context) {
    val drag = SurfaceDrag(
      this,
      projection = { map?.projection },
      flatNorthUp = { map?.cameraPosition?.let { it.tilt == 0f && it.bearing == 0f } == true },
      hideRoute = this@HybridMapSurface::hideRoute,
      restoreRoute = this@HybridMapSurface::restoreRoute,
      baseMarkerBitmap = { id -> markerRecords[id]?.bitmap },
      displayedPosition = { id -> markerRecords[id]?.displayedPosition },
      setHoverTarget = this@HybridMapSurface::setHoverTarget,
      dispatchToMap = { event -> super.dispatchTouchEvent(event) },
      emitTap = { event -> onTap?.invoke(event) },
    ).apply { onDrag = this@HybridMapSurface.onDrag }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean =
      drag.dispatchTouch(event)

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
      super.onLayout(changed, left, top, right, bottom)
      val didInitialFit = applyInitialFit(viewportChanged = changed)
      if (changed && !didInitialFit) {
        refreshLayoutGeometry(animate = false, viewportChanged = true)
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
      super.onDetachedFromWindow()
    }
  }

  private fun Coordinate.toLatLng() = LatLng(latitude, longitude)
  private fun LatLng.toCoordinate() = Coordinate(latitude, longitude)
  private fun GoogleMap.camera() = cameraPosition.let { MapCamera(it.target.toCoordinate(), it.zoom.toDouble()) }

  private companion object {
    const val LAYOUT_ANIM_NANOS = 180_000_000L
    val snapshotWriter = Executors.newSingleThreadExecutor()
    val DEFAULT_ANCHOR = MapPoint(0.5, 1.0)
  }
}
