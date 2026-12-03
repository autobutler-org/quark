package org.autobutler

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * What phone backup asks the phone (#4162): whether the connection is Wi-Fi,
 * so a Wi-Fi-only backup stays off mobile data, whether it is on a charger,
 * for Only while charging (#4165), and the model, which names the phone's
 * backup folder. Registered in the app's engine and in a background wake's.
 */
object PhoneChannel {
    fun register(messenger: BinaryMessenger, context: Context) {
        val appContext = context.applicationContext
        MethodChannel(messenger, "org.autobutler.quark/phone").setMethodCallHandler { call, result ->
            when (call.method) {
                "isOnWifi" -> result.success(isOnWifi(appContext))
                "isCharging" -> result.success(isCharging(appContext))
                "deviceModel" -> result.success(Build.MODEL ?: "")
                else -> result.notImplemented()
            }
        }
    }

    // Wired Ethernet counts: like Wi-Fi, it is not the mobile plan. A VPN
    // reports the transport underneath it as well as its own.
    private fun isOnWifi(context: Context): Boolean {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    // Plugged in at all, so a full battery still on the charger counts, as it
    // does for WorkManager's charging constraint. The battery broadcast is
    // sticky, so a null receiver reads the last one without registering.
    private fun isCharging(context: Context): Boolean {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return false
        return battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
    }
}
