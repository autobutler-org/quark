// cspell:ignore ryanheise audioservice
package org.autobutler

import android.content.Context
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.os.Build
import androidx.annotation.RequiresApi
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.autobutler.vault.VaultAutofillAppLinksChannel
import org.autobutler.vault.VaultAutofillSaveBridge
import org.autobutler.vault.VaultAutofillSettingsChannel
import java.util.TimeZone

// AudioServiceActivity shares its Flutter engine with the music player's
// media service (#4802), so music playing in the background goes on after
// the activity goes away; the engine goes once neither needs it.
class MainActivity : AudioServiceActivity() {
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
        // Exact frames of a Live Photo's motion, for its key photo (#4159).
        VideoFramesChannel.register(flutterEngine.dartExecutor.binaryMessenger)
        AudioPeaksChannel.register(flutterEngine.dartExecutor.binaryMessenger)
        // Background phone backup's wakes and schedule (#4165).
        PhoneBackupBackground.attach(flutterEngine.dartExecutor.binaryMessenger, this, isApp = true)
        // Periodic background notification sync (#5524).
        NotificationSyncBackground.attach(flutterEngine.dartExecutor.binaryMessenger, this, isApp = true)
        // Opt-in zero-Google instant chat foreground service (#5525).
        ChatAlertsForegroundBridge.attachApp(flutterEngine.dartExecutor.binaryMessenger, this)
        flutterEngine.addEngineLifecycleListener(EngineGone)
        // The phone's own scheduled alerts, the morning summary's (#4852).
        LocalAlertsChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // Quark's one calendar in the phone's own calendar app (#4890).
        PhoneCalendarChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // Native ImageView platform view and window HDR mode for HDR photos (#4503).
        HdrPhotoChannel.register(flutterEngine, this)
        // Gyroscope stream for moving the phone to look around in panoramas and
        // 360 photos (#4506).
        GyroscopeChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // App-window reader brightness override and restore (#5482).
        ScreenBrightnessChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // A video in the system's own small window (#5841).
        PictureInPictureChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // A voice room with the phone locked or another app open (#5942).
        VoiceRoomChannel.attach(flutterEngine.dartExecutor.binaryMessenger, this)
        // Biometric-protected vault keystore (#3595).
        VaultKeystoreChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // Android AutofillService status and chooser settings (#3600).
        VaultAutofillSettingsChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // Pending native Android app links recorded during autofill (#3601).
        VaultAutofillAppLinksChannel.register(flutterEngine.dartExecutor.binaryMessenger, this)
        // Save new logins submitted through Android autofill (#3602).
        VaultAutofillSaveBridge.attach(flutterEngine.dartExecutor.binaryMessenger, this, isApp = true)
    }

    // Back out of the last page ends the activity, and a voice room with it, so
    // it goes to the home screen instead (#5942).
    override fun popSystemNavigator(): Boolean = VoiceRoomChannel.isActive && moveTaskToBack(true)

    private var isShown = false

    override fun onStart() {
        super.onStart()
        isShown = true
    }

    override fun onStop() {
        isShown = false
        super.onStop()
    }

    // Android stops the activity before it says a closed window is gone, and
    // keeps it started when the user expands the window (#5841).
    @RequiresApi(Build.VERSION_CODES.O)
    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        PictureInPictureChannel.changed(isOpen = isInPictureInPictureMode, closed = !isShown)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (LocalAlertsChannel.onRequestPermissionsResult(requestCode, grantResults)) return
        if (PhoneCalendarChannel.onRequestPermissionsResult(this, requestCode)) return
        if (VoiceRoomChannel.onRequestPermissionsResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    // A wake this engine was running never gets its answer once it is gone.
    // The engine can outlive this activity while music plays, so this waits
    // for the engine rather than the activity. One object, so a second
    // activity on the same engine adds nothing.
    private object EngineGone : FlutterEngine.EngineLifecycleListener {
        override fun onPreEngineRestart() {}

        override fun onEngineWillDestroy() {
            PhoneBackupBackground.detachApp()
            NotificationSyncBackground.detachApp()
            ChatAlertsForegroundBridge.detachApp()
            PhoneCalendarChannel.detach()
            HdrPhotoChannel.detach()
            ScreenBrightnessChannel.detach()
            PictureInPictureChannel.detach()
            VoiceRoomChannel.detach()
            VaultKeystoreChannel.detach()
            VaultAutofillSettingsChannel.detach()
            VaultAutofillAppLinksChannel.detach()
            VaultAutofillSaveBridge.detachApp()
        }
    }
}
