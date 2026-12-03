package org.autobutler

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The device's IANA zone, which the app sends with each calendar event
        // so the Quark steps its occurrences in it (#3732). java.util.TimeZone
        // rather than java.time.ZoneId, which needs API 26 and minSdk is 24.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.autobutler.quark/time_zone")
            .setMethodCallHandler { call, result ->
                if (call.method == "localTimeZone") {
                    result.success(TimeZone.getDefault().id)
                } else {
                    result.notImplemented()
                }
            }
        // Whether the active network may cost the user money, such as mobile
        // data, so a kept album waits for Wi-Fi unless they allow otherwise
        // (#4222). No network at all reads as metered.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.autobutler.quark/network")
            .setMethodCallHandler { call, result ->
                if (call.method == "isMetered") {
                    val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                    result.success(manager.activeNetwork == null || manager.isActiveNetworkMetered)
                } else {
                    result.notImplemented()
                }
            }
        // What phone backup asks the phone (#4162): whether the connection is
        // Wi-Fi, so a Wi-Fi-only backup stays off mobile data, and the model,
        // which names the phone's backup folder.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "org.autobutler.quark/phone")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isOnWifi" -> result.success(isOnWifi())
                    "deviceModel" -> result.success(Build.MODEL ?: "")
                    else -> result.notImplemented()
                }
            }
    }

    // Wired Ethernet counts: like Wi-Fi, it is not the mobile plan. A VPN
    // reports the transport underneath it as well as its own.
    private fun isOnWifi(): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }
}
