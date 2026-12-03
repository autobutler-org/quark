package org.autobutler

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    // This activity's engine, as the backup lock knows it.
    private val backupOwner = "app:${System.identityHashCode(this)}"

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
        PhoneChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // The backup lock and schedule (#4165), and the notification
        // permission a long background run needs to show its progress.
        PhoneBackupChannel.register(flutterEngine.dartExecutor.binaryMessenger, this, backupOwner) { call, result ->
            if (call.method == "requestNotifications") {
                requestNotifications()
                result.success(null)
                true
            } else {
                false
            }
        }
    }

    // An engine that goes away mid-run never says unlock.
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        PhoneBackupLock.release(backupOwner)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun requestNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATIONS_REQUEST)
    }

    private companion object {
        const val NOTIFICATIONS_REQUEST = 4165
    }
}
