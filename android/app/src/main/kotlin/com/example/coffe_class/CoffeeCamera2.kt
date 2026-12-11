package com.example.coffe_class

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.MeteringRectangle
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/**
 * Android-specific Camera2 preview + JPEG acquisition owned by ONE session.
 * Critical: capture-result AF/AE is observed in the SAME Camera2 session that
 * captures the JPEG. Opening a second camera just to inspect state is invalid.
 * This is research source; requires Android SDK compilation and device tests.
 */
internal class CoffeeCamera2(private val activity: Activity) {
    private val manager = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val main = Handler(activity.mainLooper)
    private val thread = HandlerThread("coffee-camera2").apply { start() }
    private val bg = Handler(thread.looper)

    private var preview: TextureView? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var previewSurface: Surface? = null
    private var previewBuilder: CaptureRequest.Builder? = null
    private var stillSize = Size(0, 0)
    private var previewSize = Size(0, 0)
    private var selectedId: String = ""
    private var cameraCharacteristics: CameraCharacteristics? = null
    private var fixedFocus = false
    private var hasAfRegions = false
    private var hasAeRegions = false
    private var aeLockSupported = false
    private var lastAe: Int? = null
    private var lastAf: Int? = null
    private var latestPreviewTimestamp: Long? = null
    private var initialized = false
    private var opening = false
    // Prevent stale onOpened/onConfigured callbacks from resurrecting a
    // Camera2 session after Flutter has backgrounded the application.
    private var sessionGeneration = 0
    private var foregroundRequested = false
    private var initReply: MethodChannel.Result? = null
    private var prepReply: MethodChannel.Result? = null
    private var prepStartMs: Long = 0
    private var prepConsecutiveReady = 0
    private var prepGeneration = 0
    private var aeLockRequested = false
    private companion object {
        const val TAG = "CoffeeCamera2"
        const val CAPTURE_TIMEOUT_MS = 8000L
    }

    private class StillCapture(val reply: MethodChannel.Result) {
        val startedAt = SystemClock.elapsedRealtime()
        var jpeg: ByteArray? = null
        var jpegTimestamp: Long? = null
        var jpegArrivedAt: Long? = null
        var metadata: TotalCaptureResult? = null
        var metadataArrivedAt: Long? = null
        var unmatchedJpegs = 0
    }

    private val captureDeadline = CaptureDeadline<StillCapture>(
        CAPTURE_TIMEOUT_MS,
        { task, delay -> bg.postDelayed(task, delay) },
        { task -> bg.removeCallbacks(task) },
    )

    private fun reply(reply: MethodChannel.Result?, payload: Any?) {
        if (reply != null) main.post { reply.success(payload) }
    }
    private fun error(reply: MethodChannel.Result?, code: String, message: String, details: Any? = null) {
        if (reply != null) main.post { reply.error(code, message, details) }
    }

    val viewFactory = object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            return object : PlatformView {
                private val texture = TextureView(context)
                private val host = FrameLayout(context).apply {
                    addView(texture, FrameLayout.LayoutParams(-1, -1))
                }
                init {
                    bg.post {
                        preview = texture
                        main.post {
                            texture.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                                override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) {
                                    bg.post { maybeOpenCamera() }
                                }
                                override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {}
                                override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
                                    bg.post {
                                        foregroundRequested = false
                                        releaseCamera()
                                    }
                                    return true
                                }
                                override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {}
                            }
                            if (texture.isAvailable) bg.post { maybeOpenCamera() }
                        }
                    }
                }
                override fun getView(): View = host
                override fun dispose() {
                    bg.post {
                        foregroundRequested = false
                        releaseCamera()
                        preview = null
                    }
                }
            }
        }
    }

    fun invoke(method: String, result: MethodChannel.Result) {
        when (method) {
            "initialize" -> bg.post {
                if (initReply != null) {
                    error(result, "initialization_busy", "Camera2 initialize already pending")
                    return@post
                }
                foregroundRequested = true
                initReply = result
                if (activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                    main.post {
                        activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), 46513)
                    }
                } else maybeOpenCamera()
            }
            "prepare" -> bg.post { prepare(result) }
            "capture" -> bg.post { capture(result) }
            "capabilities" -> bg.post { reply(result, deviceInfo()) }
            "release" -> bg.post {
                foregroundRequested = false
                releaseCamera()
                reply(result, mapOf("released" to true))
            }
            else -> error(result, "not_implemented", method)
        }
    }

    fun onPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != 46513) return
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            bg.post { if (foregroundRequested) maybeOpenCamera() }
        } else {
            bg.post {
                error(initReply, "permission_denied", "Camera permission was denied")
                initReply = null
            }
        }
    }

    private fun deviceInfo(): Map<String, Any?> = mapOf(
        "backend" to "android_camera2",
        "device_name" to "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}",
        "android_api_level" to android.os.Build.VERSION.SDK_INT,
        "focus_exposure_target" to "center_sensor_region",
        "camera_id" to selectedId,
        "hardware_level" to (cameraCharacteristics?.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL)),
        "sensor_timestamp_source" to (cameraCharacteristics?.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)),
        "capture_width" to stillSize.width,
        "capture_height" to stillSize.height,
        "preview_width" to previewSize.width,
        "preview_height" to previewSize.height,
        "fixed_focus" to fixedFocus,
        "af_regions_supported" to hasAfRegions,
        "ae_regions_supported" to hasAeRegions,
        "ae_lock_supported" to aeLockSupported,
        "af_state" to nameAf(lastAf),
        "ae_state" to nameAe(lastAe),
        "sensor_timestamp_ns" to latestPreviewTimestamp,
        "camera2_session_initialized" to initialized,
    )

    private fun chooseSize(sizes: Array<Size>, limitPixels: Long, targetRatio: Double): Size {
        val candidates = sizes.filter { it.width.toLong() * it.height <= limitPixels }
        if (candidates.isEmpty()) {
            // On low-memory phones never select an enormous sensor output just
            // because no size falls below the requested safe pixel budget.
            return sizes.minByOrNull { it.width.toLong() * it.height }!!
        }
        return candidates.sortedWith(compareBy<Size> {
            abs(it.width.toDouble() / it.height - targetRatio) > 0.15
        }.thenByDescending { it.width.toLong() * it.height }).first()
    }

    private fun maybeOpenCamera() {
        if (!foregroundRequested) return
        if (initialized) {
            reply(initReply, deviceInfo()); initReply = null; return
        }
        if (device != null || opening) return
        val surface = preview?.surfaceTexture
        if (surface == null || preview?.isAvailable != true || initReply == null) return
        if (activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return
        try {
            selectedId = manager.cameraIdList.firstOrNull {
                manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            } ?: manager.cameraIdList.first()
            val info = manager.getCameraCharacteristics(selectedId)
            cameraCharacteristics = info
            val config = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?: throw IllegalStateException("No StreamConfigurationMap")
            val jpegSizes = config.getOutputSizes(android.graphics.ImageFormat.JPEG)
                ?: throw IllegalStateException("No JPEG output sizes")
            stillSize = chooseSize(jpegSizes, 6_000_000L, 4.0 / 3.0)
            val previewSizes = config.getOutputSizes(SurfaceTexture::class.java)
                ?: throw IllegalStateException("No preview output sizes")
            previewSize = chooseSize(previewSizes, 2_100_000L, 4.0 / 3.0)
            surface.setDefaultBufferSize(previewSize.width, previewSize.height)
            previewSurface = Surface(surface)
            fixedFocus = (info.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0.0f) == 0.0f
            hasAfRegions = (info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AF) ?: 0) > 0
            hasAeRegions = (info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0
            aeLockSupported = info.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE) == true
            reader = ImageReader.newInstance(stillSize.width, stillSize.height,
                android.graphics.ImageFormat.JPEG, 2).apply {
                setOnImageAvailableListener({ imageReader ->
                    if (reader !== imageReader) return@setOnImageAvailableListener
                    val request = captureDeadline.current
                    try {
                        imageReader.acquireNextImage()?.use { image ->
                            if (request == null) return@use
                            request.jpegArrivedAt = SystemClock.elapsedRealtime()
                            val timestamp = image.timestamp
                            val expected = request.metadata?.get(CaptureResult.SENSOR_TIMESTAMP)
                            if (expected != null && timestamp != expected) {
                                request.unmatchedJpegs++
                                return@use
                            }
                            val buffer = image.planes[0].buffer
                            request.jpeg = ByteArray(buffer.remaining()).also { buffer.get(it) }
                            request.jpegTimestamp = timestamp
                        }
                    } catch (e: Exception) {
                        if (request != null) {
                            failPhoto(request, "jpeg_read_failed", e.message ?: "JPEG read failed")
                        }
                        return@setOnImageAvailableListener
                    }
                    if (request != null) maybeCompletePhoto(request)
                }, bg)
            }
            opening = true
            val openingGeneration = sessionGeneration
            manager.openCamera(selectedId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    bg.post {
                        if (!foregroundRequested || openingGeneration != sessionGeneration) {
                            camera.close()
                            return@post
                        }
                        opening = false
                        device = camera
                        createSession()
                    }
                }
                override fun onDisconnected(camera: CameraDevice) {
                    bg.post {
                        camera.close()
                        if (openingGeneration != sessionGeneration) return@post
                        opening = false
                        releaseCamera()
                    }
                }
                override fun onError(camera: CameraDevice, code: Int) {
                    bg.post {
                        camera.close()
                        if (openingGeneration != sessionGeneration) return@post
                        opening = false
                        error(initReply, "camera_open_error", "Camera2 open error: $code")
                        initReply = null
                        releaseCamera()
                    }
                }
            }, bg)
        } catch (e: Exception) {
            opening = false
            error(initReply, "camera_initialization_failed", e.message ?: "Camera2 initialization failed")
            initReply = null
            releaseCamera()
        }
    }

    private fun centerRegion(): MeteringRectangle? {
        val rect = cameraCharacteristics?.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: return null
        val halfWidth = max(1, rect.width() / 9)
        val halfHeight = max(1, rect.height() / 9)
        val cx = rect.centerX(); val cy = rect.centerY()
        return MeteringRectangle(cx - halfWidth, cy - halfHeight,
            halfWidth * 2, halfHeight * 2, MeteringRectangle.METERING_WEIGHT_MAX)
    }

    private fun configure3A(builder: CaptureRequest.Builder, lockAe: Boolean) {
        builder.set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
        builder.set(CaptureRequest.CONTROL_AF_MODE,
            if (fixedFocus) CaptureRequest.CONTROL_AF_MODE_OFF else CaptureRequest.CONTROL_AF_MODE_AUTO)
        builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
        if (aeLockSupported) builder.set(CaptureRequest.CONTROL_AE_LOCK, lockAe)
        val region = centerRegion()
        if (region != null) {
            if (hasAfRegions) builder.set(CaptureRequest.CONTROL_AF_REGIONS, arrayOf(region))
            if (hasAeRegions) builder.set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(region))
        }
    }

    private fun createSession() {
        val openingGeneration = sessionGeneration
        val camera = device ?: return
        val previewOut = previewSurface ?: return
        val jpegOut = reader?.surface ?: return
        try {
            camera.createCaptureSession(listOf(previewOut, jpegOut), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(c: CameraCaptureSession) {
                    bg.post {
                        if (!foregroundRequested || openingGeneration != sessionGeneration ||
                            device !== camera) {
                            c.close()
                            return@post
                        }
                        session = c
                        previewBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            addTarget(previewOut)
                            configure3A(this, false)
                        }
                        c.setRepeatingRequest(previewBuilder!!.build(), monitor, bg)
                        initialized = true
                        reply(initReply, deviceInfo()); initReply = null
                    }
                }
                override fun onConfigureFailed(c: CameraCaptureSession) {
                    bg.post {
                        if (openingGeneration != sessionGeneration) {
                            c.close()
                            return@post
                        }
                        error(initReply, "session_failed", "Camera2 session configuration failed")
                        initReply = null
                        releaseCamera()
                    }
                }
            }, bg)
        } catch (e: Exception) {
            error(initReply, "session_exception", e.message ?: "Session failed")
            initReply = null; releaseCamera()
        }
    }

    private val monitor = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(s: CameraCaptureSession, request: CaptureRequest,
                                        r: TotalCaptureResult) {
            lastAf = r.get(CaptureResult.CONTROL_AF_STATE)
            lastAe = r.get(CaptureResult.CONTROL_AE_STATE)
            latestPreviewTimestamp = r.get(CaptureResult.SENSOR_TIMESTAMP)
            if (prepReply != null) {
                val goodAf = fixedFocus || lastAf == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED ||
                    lastAf == CaptureResult.CONTROL_AF_STATE_PASSIVE_FOCUSED
                val goodAe = lastAe == CaptureResult.CONTROL_AE_STATE_CONVERGED ||
                    lastAe == CaptureResult.CONTROL_AE_STATE_LOCKED
                prepConsecutiveReady = if (goodAf && goodAe) prepConsecutiveReady + 1 else 0
                if (prepConsecutiveReady >= 2) completePrepare("camera2_converged")
            }
        }
    }

    private fun prepare(result: MethodChannel.Result) {
        val cam = device
        val c = session
        val builder = previewBuilder
        if (!initialized || c == null || cam == null || builder == null) {
            error(result, "camera_not_ready", "Camera2 session has not initialized"); return
        }
        if (prepReply != null || captureDeadline.current != null) {
            error(result, "busy", "Camera already preparing or capturing"); return
        }
        prepReply = result
        prepStartMs = SystemClock.elapsedRealtime()
        prepConsecutiveReady = 0
        prepGeneration++
        val generation = prepGeneration
        aeLockRequested = false
        try {
            configure3A(builder, false)
            builder.set(CaptureRequest.CONTROL_AF_TRIGGER, CaptureRequest.CONTROL_AF_TRIGGER_IDLE)
            c.setRepeatingRequest(builder.build(), monitor, bg)
            if (!fixedFocus) {
                val trigger = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                    addTarget(previewSurface!!)
                    configure3A(this, false)
                    set(CaptureRequest.CONTROL_AF_TRIGGER, CaptureRequest.CONTROL_AF_TRIGGER_START)
                }
                c.capture(trigger.build(), monitor, bg)
            }
            // 2700ms timeout; fallback always identified as fallback, never
            // represented as genuine AF/AE convergence.
            bg.postDelayed({
                if (prepReply != null && generation == prepGeneration) {
                    completePrepare("camera2_timeout_fixed_delay_fallback")
                }
            }, 2700L)
        } catch (e: Exception) {
            val pending = prepReply; prepReply = null
            error(pending, "prepare_failed", e.message ?: "Camera2 focus/AE error")
        }
    }

    private fun completePrepare(reason: String) {
        val pending = prepReply ?: return
        prepReply = null
        val duration = SystemClock.elapsedRealtime() - prepStartMs
        val actualConvergence = reason == "camera2_converged"
        val c = session
        val builder = previewBuilder
        try {
            if (c != null && builder != null && aeLockSupported) {
                builder.set(CaptureRequest.CONTROL_AE_LOCK, true)
                builder.set(CaptureRequest.CONTROL_AF_TRIGGER, CaptureRequest.CONTROL_AF_TRIGGER_IDLE)
                c.setRepeatingRequest(builder.build(), monitor, bg)
                aeLockRequested = true
            }
        } catch (_: Exception) { aeLockRequested = false }
        reply(pending, mapOf(
            "readiness_source" to "camera2_capture_result",
            "af_ae_converged" to actualConvergence,
            "fallback_used" to !actualConvergence,
            "fallback_reason" to if (actualConvergence) null else "timeout_or_unavailable_capture_metadata",
            "status" to reason,
            "wait_elapsed_ms" to duration,
            "af_state" to nameAf(lastAf),
            "ae_state" to nameAe(lastAe),
            "af_supported" to !fixedFocus,
            "af_lock_reported" to (lastAf == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED),
            "ae_lock_requested" to aeLockRequested,
            "ae_lock_reported_at_prepare" to (lastAe == CaptureResult.CONTROL_AE_STATE_LOCKED),
            "consecutive_ready_results" to prepConsecutiveReady,
        ))
    }

    private fun capture(result: MethodChannel.Result) {
        val camera = device
        val c = session
        val destination = reader
        if (!initialized || camera == null || c == null || destination == null) {
            error(result, "camera_not_ready", "Camera2 capture unavailable"); return
        }
        if (captureDeadline.current != null || prepReply != null) {
            error(result, "camera_busy", "Previous operation is not complete"); return
        }
        val request = StillCapture(result)
        captureDeadline.start(request) {
            failPhoto(it, "capture_timeout", "Camera2 did not complete capture within ${CAPTURE_TIMEOUT_MS} ms")
        }
        try {
            val orientation = cameraCharacteristics?.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            val rotation = when (activity.windowManager.defaultDisplay.rotation) {
                Surface.ROTATION_90 -> 90
                Surface.ROTATION_180 -> 180
                Surface.ROTATION_270 -> 270
                else -> 0
            }
            val jpegOrientation = (orientation - rotation + 360) % 360
            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(destination.surface)
                configure3A(this, aeLockRequested)
                set(CaptureRequest.JPEG_ORIENTATION, jpegOrientation)
            }
            c.capture(builder.build(), object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, req: CaptureRequest,
                                                r: TotalCaptureResult) {
                    if (captureDeadline.current !== request) return
                    request.metadata = r
                    request.metadataArrivedAt = SystemClock.elapsedRealtime()
                    maybeCompletePhoto(request)
                }

                override fun onCaptureFailed(s: CameraCaptureSession, req: CaptureRequest,
                                             failure: CaptureFailure) {
                    failPhoto(request, "capture_failed", "Camera2 capture failure ${failure.reason}")
                }

                override fun onCaptureBufferLost(s: CameraCaptureSession, req: CaptureRequest,
                                                 target: Surface, frameNumber: Long) {
                    failPhoto(request, "capture_buffer_lost", "Camera2 JPEG buffer lost for frame $frameNumber")
                }

                override fun onCaptureSequenceAborted(s: CameraCaptureSession, sequenceId: Int) {
                    failPhoto(request, "capture_aborted", "Camera2 aborted capture sequence $sequenceId")
                }
            }, bg)
        } catch (e: Exception) {
            failPhoto(request, "capture_exception", e.message ?: "Unknown still capture error")
        }
    }

    private fun maybeCompletePhoto(request: StillCapture) {
        if (captureDeadline.current !== request) return
        val jpeg = request.jpeg ?: return
        val r = request.metadata ?: return
        val expected = r.get(CaptureResult.SENSOR_TIMESTAMP)
        if (expected != null && request.jpegTimestamp != expected) {
            request.unmatchedJpegs++
            request.jpeg = null
            request.jpegTimestamp = null
            return
        }

        val file = File(activity.cacheDir, "coffee_${SystemClock.elapsedRealtimeNanos()}.jpg")
        try {
            file.writeBytes(jpeg)
        } catch (e: Exception) {
            file.delete()
            failPhoto(request, "jpeg_write_failed", e.message ?: "JPEG write failed")
            return
        }
        check(captureDeadline.finish(request))
        val payload = requestDiagnostics(request) + mapOf(
            "file_path" to file.absolutePath,
            "camera_id" to selectedId,
            "jpeg_width" to stillSize.width,
            "jpeg_height" to stillSize.height,
            "sensor_timestamp_ns" to expected,
            "jpeg_image_timestamp_ns" to request.jpegTimestamp,
            "sensor_exposure_time_ns" to r.get(CaptureResult.SENSOR_EXPOSURE_TIME),
            "sensor_sensitivity_iso" to r.get(CaptureResult.SENSOR_SENSITIVITY),
            "ae_state_at_capture" to nameAe(r.get(CaptureResult.CONTROL_AE_STATE)),
            "af_state_at_capture" to nameAf(r.get(CaptureResult.CONTROL_AF_STATE)),
            "ae_lock_reported_at_capture" to
                (r.get(CaptureResult.CONTROL_AE_STATE) == CaptureResult.CONTROL_AE_STATE_LOCKED),
            "timestamp_provenance" to "camera2_total_capture_result",
        )
        reply(request.reply, payload)
    }

    private fun requestDiagnostics(request: StillCapture): Map<String, Any?> = mapOf(
        "capture_elapsed_ms" to SystemClock.elapsedRealtime() - request.startedAt,
        "jpeg_received_after_ms" to request.jpegArrivedAt?.minus(request.startedAt),
        "metadata_received_after_ms" to request.metadataArrivedAt?.minus(request.startedAt),
        "unmatched_jpegs" to request.unmatchedJpegs,
    )

    private fun failPhoto(request: StillCapture, code: String, message: String) {
        if (!captureDeadline.finish(request)) return
        val details = requestDiagnostics(request)
        if (code != "camera_released") Log.w(TAG, "$code: $message, $details")
        error(request.reply, code, message, details)
    }

    private fun nameAf(state: Int?): String = when (state) {
        CaptureResult.CONTROL_AF_STATE_INACTIVE -> "INACTIVE"
        CaptureResult.CONTROL_AF_STATE_PASSIVE_SCAN -> "PASSIVE_SCAN"
        CaptureResult.CONTROL_AF_STATE_PASSIVE_FOCUSED -> "PASSIVE_FOCUSED"
        CaptureResult.CONTROL_AF_STATE_ACTIVE_SCAN -> "ACTIVE_SCAN"
        CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED -> "FOCUSED_LOCKED"
        CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED -> "NOT_FOCUSED_LOCKED"
        CaptureResult.CONTROL_AF_STATE_PASSIVE_UNFOCUSED -> "PASSIVE_UNFOCUSED"
        null -> "UNAVAILABLE"
        else -> "OTHER_$state"
    }

    private fun nameAe(state: Int?): String = when (state) {
        CaptureResult.CONTROL_AE_STATE_INACTIVE -> "INACTIVE"
        CaptureResult.CONTROL_AE_STATE_SEARCHING -> "SEARCHING"
        CaptureResult.CONTROL_AE_STATE_CONVERGED -> "CONVERGED"
        CaptureResult.CONTROL_AE_STATE_LOCKED -> "LOCKED"
        CaptureResult.CONTROL_AE_STATE_FLASH_REQUIRED -> "FLASH_REQUIRED"
        CaptureResult.CONTROL_AE_STATE_PRECAPTURE -> "PRECAPTURE"
        null -> "UNAVAILABLE"
        else -> "OTHER_$state"
    }

    private fun releaseCamera() {
        sessionGeneration++
        initialized = false
        opening = false
        prepGeneration++
        captureDeadline.current?.let {
            failPhoto(it, "camera_released", "Camera session was released")
        }
        try { session?.stopRepeating() } catch (_: Exception) {}
        try { session?.close() } catch (_: Exception) {}
        try { device?.close() } catch (_: Exception) {}
        try { reader?.close() } catch (_: Exception) {}
        try { previewSurface?.release() } catch (_: Exception) {}
        session = null; device = null; reader = null; previewSurface = null; previewBuilder = null
        error(initReply, "camera_released", "Camera initialization was cancelled"); initReply = null
        error(prepReply, "camera_released", "Camera session was released"); prepReply = null
        lastAf = null; lastAe = null; latestPreviewTimestamp = null
    }

    fun destroy() {
        bg.post {
            foregroundRequested = false
            releaseCamera()
            error(initReply, "camera_destroyed", "Activity destroyed"); initReply = null
            thread.quitSafely()
        }
    }
}
