package org.autobutler

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Rational
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Android's picture-in-picture for a video (#5841), on
 * `org.autobutler.quark/picture_in_picture`.
 *
 * The whole activity shrinks into the system's window, and the app draws the
 * video alone while `changed` says it is open. `arm` lets Android 12 and later
 * shrink it by themselves when the user goes to the home screen.
 */
object PictureInPictureChannel {
    // Android throws for a window wider or taller than this.
    private const val MAX_ASPECT_RATIO = 2.39

    private var activityRef: WeakReference<Activity>? = null
    private var channel: MethodChannel? = null

    fun register(messenger: BinaryMessenger, activity: Activity) {
        activityRef = WeakReference(activity)
        channel = MethodChannel(messenger, "org.autobutler.quark/picture_in_picture").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" -> result.success(isSupported())
                    "start" -> result.success(start(call.argument<Double>("aspectRatio") ?: 1.0))
                    "stop" -> {
                        stop()
                        result.success(null)
                    }
                    "arm" -> {
                        setAutoEnter(call.argument<Double>("aspectRatio") ?: 1.0)
                        result.success(null)
                    }
                    "disarm" -> {
                        setAutoEnter(null)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        activityRef = null
    }

    /** Tells the app its window opened or went, [closed] when the user closed it. */
    fun changed(isOpen: Boolean, closed: Boolean) {
        channel?.invokeMethod("changed", mapOf("isOpen" to isOpen, "closed" to (!isOpen && closed)))
    }

    private fun isSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            activityRef?.get()?.packageManager
                ?.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) == true

    /** False when Android refused, as it does once the user has turned it off for Quark. */
    private fun start(aspectRatio: Double): Boolean {
        val activity = activityRef?.get() ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !isSupported()) return false
        return try {
            activity.enterPictureInPictureMode(params(aspectRatio).build())
        } catch (_: IllegalStateException) {
            false
        }
    }

    /** Brings the app back to the full screen. */
    private fun stop() {
        val activity = activityRef?.get() ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !activity.isInPictureInPictureMode) return
        activity.startActivity(
            Intent(activity, activity.javaClass).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
        )
    }

    /** Shrinks to [aspectRatio] on the way to the home screen, or not at all when null. */
    private fun setAutoEnter(aspectRatio: Double?) {
        val activity = activityRef?.get() ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || !isSupported()) return
        val params = if (aspectRatio == null) PictureInPictureParams.Builder() else params(aspectRatio)
        activity.setPictureInPictureParams(params.setAutoEnterEnabled(aspectRatio != null).build())
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun params(aspectRatio: Double): PictureInPictureParams.Builder {
        val ratio = aspectRatio.coerceIn(1 / MAX_ASPECT_RATIO, MAX_ASPECT_RATIO)
        return PictureInPictureParams.Builder().setAspectRatio(Rational((ratio * 10000).toInt(), 10000))
    }
}
