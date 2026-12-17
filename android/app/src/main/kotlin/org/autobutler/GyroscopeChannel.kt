package org.autobutler

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Streams the phone's gyroscope for moving the phone to look around in a
 * panorama or a 360 photo (#4506). No plugin dependency: `isAvailable` asks
 * [SensorManager] whether a gyroscope exists, and the event channel forwards
 * `[x, y, z, timestampSec]` angular-velocity samples in rad/s only while a
 * listener is active.
 */
object GyroscopeChannel {
    private const val METHOD_CHANNEL = "org.autobutler.quark/gyroscope"
    private const val EVENT_CHANNEL = "org.autobutler.quark/gyroscope/events"

    fun register(messenger: BinaryMessenger, context: Context) {
        val sensorManager =
            context.applicationContext.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" ->
                    result.success(sensorManager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null)
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(GyroscopeStreamHandler(sensorManager))
    }

    private class GyroscopeStreamHandler(
        private val sensorManager: SensorManager?,
    ) : EventChannel.StreamHandler {
        private var listener: SensorEventListener? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            val manager = sensorManager
            val sensor = manager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            if (manager == null || sensor == null) {
                events.endOfStream()
                return
            }
            unregister()
            val sensorListener = object : SensorEventListener {
                override fun onSensorChanged(event: SensorEvent) {
                    events.success(
                        listOf(
                            event.values[0].toDouble(),
                            event.values[1].toDouble(),
                            event.values[2].toDouble(),
                            event.timestamp / 1_000_000_000.0,
                        ),
                    )
                }

                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
            }
            listener = sensorListener
            manager.registerListener(sensorListener, sensor, SensorManager.SENSOR_DELAY_GAME)
        }

        override fun onCancel(arguments: Any?) {
            unregister()
        }

        private fun unregister() {
            val current = listener ?: return
            listener = null
            sensorManager?.unregisterListener(current)
        }
    }
}
