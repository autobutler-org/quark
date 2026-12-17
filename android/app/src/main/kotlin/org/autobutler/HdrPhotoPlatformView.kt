package org.autobutler

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.graphics.ImageDecoder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.ImageView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.lang.ref.WeakReference
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * Native HDR photo rendering for Android 14+ (#4503): answers whether the
 * display supports extended dynamic range, switches the activity window's
 * color mode to [ActivityInfo.COLOR_MODE_HDR] while an HDR photo is showing,
 * and embeds an [ImageView] decoded through [ImageDecoder] so Ultra HDR gain
 * maps render without down-sampling through Flutter's 8-bit SDR pipeline.
 */
object HdrPhotoChannel {
    private const val CHANNEL_NAME = "org.autobutler.quark/hdr_photo"
    private const val VIEW_TYPE = "org.autobutler.quark/hdr_photo_view"

    private val decodeExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activityRef: WeakReference<Activity>? = null
    private var savedColorMode: Int? = null
    private var activeViews = 0
    private var hdrModeRequested = false

    fun register(flutterEngine: FlutterEngine, activity: Activity) {
        activityRef = WeakReference(activity)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "screenShowsHdr" -> result.success(screenShowsHdr())
                    "setHdrMode" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        setHdrMode(enabled)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            VIEW_TYPE,
            HdrPhotoViewFactory(this),
        )
    }

    fun detach() {
        mainHandler.post {
            hdrModeRequested = false
            activeViews = 0
            applyWindowColorMode(enabled = false)
            activityRef = null
        }
    }

    private fun screenShowsHdr(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
        val activity = activityRef?.get() ?: return false
        return activity.display?.isHdrSdrRatioAvailable == true
    }

    private fun setHdrMode(enabled: Boolean) {
        val activity = activityRef?.get() ?: return
        activity.runOnUiThread {
            hdrModeRequested = enabled
            applyWindowColorMode(enabled = enabled)
        }
    }

    internal fun onViewCreated() {
        val activity = activityRef?.get() ?: return
        activity.runOnUiThread {
            activeViews++
            applyWindowColorMode(enabled = true)
        }
    }

    internal fun onViewDisposed() {
        val activity = activityRef?.get() ?: return
        activity.runOnUiThread {
            if (activeViews > 0) activeViews--
            if (activeViews == 0 && !hdrModeRequested) {
                applyWindowColorMode(enabled = false)
            }
        }
    }

    internal fun decodeOffUiThread(task: () -> Unit) {
        decodeExecutor.execute(task)
    }

    internal fun postToMain(task: () -> Unit) {
        mainHandler.post(task)
    }

    private fun applyWindowColorMode(enabled: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        val window = activityRef?.get()?.window ?: return
        if (enabled) {
            if (savedColorMode == null) {
                savedColorMode = window.colorMode
            }
            if (window.colorMode != ActivityInfo.COLOR_MODE_HDR) {
                window.colorMode = ActivityInfo.COLOR_MODE_HDR
            }
        } else {
            val previous = savedColorMode ?: return
            savedColorMode = null
            if (window.colorMode != previous) {
                window.colorMode = previous
            }
        }
    }
}

/**
 * Creates [HdrPhotoPlatformView] instances for Flutter's hybrid composition
 * platform view host (#4503).
 */
class HdrPhotoViewFactory(
    private val channel: HdrPhotoChannel,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        HdrPhotoPlatformView(context, args, channel)
}

/**
 * Hosts a non-interactive [ImageView] that decodes the photo's original bytes
 * off the UI thread with [ImageDecoder] (preserving Ultra HDR gain maps on
 * Android 14+) and stays invisible until decoded so Flutter's SDR image shows
 * underneath (#4503).
 */
class HdrPhotoPlatformView(
    context: Context,
    args: Any?,
    private val channel: HdrPhotoChannel,
) : PlatformView {
    private val imageView: ImageView = ImageView(context).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        isClickable = false
        isFocusable = false
        isFocusableInTouchMode = false
        visibility = View.INVISIBLE
        setBackgroundColor(Color.TRANSPARENT)
    }

    @Volatile
    private var disposed = false

    init {
        channel.onViewCreated()
        val bytes = (args as? Map<*, *>)?.get("bytes") as? ByteArray
        if (
            bytes != null &&
            bytes.isNotEmpty() &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE
        ) {
            channel.decodeOffUiThread {
                if (disposed) return@decodeOffUiThread
                val bitmap = try {
                    val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
                    ImageDecoder.decodeBitmap(source)
                } catch (_: Throwable) {
                    null
                }
                if (bitmap == null) return@decodeOffUiThread
                channel.postToMain {
                    if (disposed) {
                        bitmap.recycle()
                        return@postToMain
                    }
                    imageView.setImageBitmap(bitmap)
                    imageView.visibility = View.VISIBLE
                }
            }
        }
    }

    override fun getView(): View = imageView

    override fun dispose() {
        if (disposed) return
        disposed = true
        imageView.setImageDrawable(null)
        channel.onViewDisposed()
    }
}
