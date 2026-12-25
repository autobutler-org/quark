package org.autobutler

import android.app.Activity
import android.provider.Settings
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * App-window screen brightness control for the EPUB and PDF readers (#5482),
 * exposed on `org.autobutler.quark/screen_brightness`.
 *
 * Uses [WindowManager.LayoutParams.screenBrightness] scoped strictly to Quark's
 * [Activity] window, so it requires zero Android permissions, clamps the safety
 * floor at `0.05f` (never turning a phone backlight completely black), and
 * restores the system's manual or adaptive brightness via
 * [WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE].
 */
object ScreenBrightnessChannel {
    private const val METHOD_CHANNEL = "org.autobutler.quark/screen_brightness"
    private const val EVENT_CHANNEL = "org.autobutler.quark/screen_brightness/events"
    private const val MIN_BRIGHTNESS = 0.05f
    private const val MAX_BRIGHTNESS = 1.0f
    private const val FALLBACK_BRIGHTNESS = 0.55

    private var activityRef: WeakReference<Activity>? = null

    fun register(messenger: BinaryMessenger, activity: Activity) {
        activityRef = WeakReference(activity)
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getSystemBrightness" -> result.success(getSystemBrightness())
                "setBrightness" -> {
                    val value = call.argument<Number>("brightness")?.toDouble()
                    if (value == null) {
                        result.error("bad_args", "brightness is required", null)
                    } else {
                        setWindowBrightness(value)
                        result.success(null)
                    }
                }
                "suspendBrightness", "resetBrightness" -> {
                    clearWindowBrightness()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {}

                override fun onCancel(arguments: Any?) {}
            },
        )
    }

    fun detach() {
        clearWindowBrightness()
        activityRef = null
    }

    private fun getSystemBrightness(): Double {
        val activity = activityRef?.get() ?: return FALLBACK_BRIGHTNESS
        return try {
            val raw = Settings.System.getInt(
                activity.contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
            )
            (raw / 255.0).coerceIn(MIN_BRIGHTNESS.toDouble(), MAX_BRIGHTNESS.toDouble())
        } catch (_: Throwable) {
            val current = activity.window?.attributes?.screenBrightness ?: -1f
            if (current in MIN_BRIGHTNESS..MAX_BRIGHTNESS) {
                current.toDouble()
            } else {
                FALLBACK_BRIGHTNESS
            }
        }
    }

    private fun setWindowBrightness(value: Double) {
        val activity = activityRef?.get() ?: return
        val clamped = value.toFloat().coerceIn(MIN_BRIGHTNESS, MAX_BRIGHTNESS)
        activity.runOnUiThread {
            val window = activity.window ?: return@runOnUiThread
            val params = window.attributes
            if (params.screenBrightness != clamped) {
                params.screenBrightness = clamped
                window.attributes = params
            }
        }
    }

    private fun clearWindowBrightness() {
        val activity = activityRef?.get() ?: return
        activity.runOnUiThread {
            val window = activity.window ?: return@runOnUiThread
            val params = window.attributes
            if (params.screenBrightness != WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
                params.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                window.attributes = params
            }
        }
    }
}
