// cspell:words cloudwebrtc
package org.autobutler

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Keeps a chat voice room going with the phone locked or another app open
 * (#5942), on `org.autobutler.quark/voice_room`.
 * `lib/services/chat_room_device_phone.dart` is the other side.
 *
 * `show` starts [VoiceRoomService] and updates it, `stop` ends it. The app is
 * told of `muted` and `leave` from the notification, of `interrupted` by a
 * phone call, and of `outputs` as headphones come and go. LiveKit does the
 * rest of the sound. Main thread only.
 */
object VoiceRoomChannel {
    /** What the notification shows. */
    class Status(val title: String, val isMuted: Boolean, val canTalk: Boolean)

    private const val CAMERA_PERMISSION_REQUEST = 5845

    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activityRef: WeakReference<Activity>? = null
    private var pendingCameraPermission: MethodChannel.Result? = null
    private var sound: VoiceRoomSound? = null

    /** The room the app is in. Null when it is in none, which ends the service. */
    internal var status: Status? = null
        private set

    /** The running service, once it is in the foreground. */
    internal var service: VoiceRoomService? = null

    /** Whether a room is going on, so the back button must not end the app. */
    val isActive: Boolean get() = status != null

    fun attach(messenger: BinaryMessenger, context: Context) {
        appContext = context.applicationContext
        activityRef = (context as? Activity)?.let(::WeakReference)
        channel = MethodChannel(messenger, "org.autobutler.quark/voice_room").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> {
                        show(call)
                        result.success(null)
                    }
                    "stop" -> {
                        stop()
                        result.success(null)
                    }
                    "audioInputs" -> result.success(audioInputs())
                    "selectAudioInput" -> selectAudioInput(call.argument<String>("deviceId"), result)
                    "requestCameraPermission" -> requestCameraPermission(result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** The app's engine is going, and the room with it. */
    fun detach() {
        stop()
        pendingCameraPermission?.success(false)
        pendingCameraPermission = null
        activityRef = null
        channel = null
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != CAMERA_PERMISSION_REQUEST) return false
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        pendingCameraPermission?.success(granted)
        pendingCameraPermission = null
        return true
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.success(false)
            return
        }
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        val activity = activityRef?.get()
        if (activity == null) {
            result.success(false)
            return
        }
        pendingCameraPermission?.success(false)
        pendingCameraPermission = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.CAMERA),
            CAMERA_PERMISSION_REQUEST,
        )
    }

    internal fun tell(event: String, arguments: Map<String, Boolean>? = null) {
        channel?.invokeMethod(event, arguments)
    }

    private fun show(call: MethodCall) {
        val context = appContext ?: return
        val isNew = status == null
        status = Status(
            title = call.argument<String>("title") ?: "",
            isMuted = call.argument<Boolean>("isMuted") ?: true,
            canTalk = call.argument<Boolean>("canTalk") ?: false,
        )
        val running = service
        if (running != null) {
            running.update()
        } else if (isNew) {
            // The join is on screen now. Android refuses the microphone to a
            // service started later.
            try {
                ContextCompat.startForegroundService(context, Intent(context, VoiceRoomService::class.java))
            } catch (e: IllegalStateException) {
                Log.w("VoiceRoom", "Could not start the service", e)
            }
        }
        if (sound == null) sound = VoiceRoomSound(context).also { it.start() }
        if (call.argument<Boolean>("isInside") == true) sound?.holdFocus()
    }

    private fun stop() {
        status = null
        sound?.stop()
        sound = null
        setPreferredInput(null)
        // One still starting has to reach the foreground first, or Android ends
        // the app. It ends itself then.
        service?.finish()
    }

    private data class AudioInput(val id: String, val name: String, val isBluetooth: Boolean)

    private fun audioInputs(): List<Map<String, Any>> {
        val context = appContext ?: return emptyList()
        val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val devices = manager.getDevices(AudioManager.GET_DEVICES_INPUTS)
        // A phone has several built-in microphones (bottom, back); offer one.
        val builtIn = devices.firstOrNull {
            it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC && addressOf(it) == "bottom"
        } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
        val hasSco = devices.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
        val listed = mutableListOf<Map<String, Any>>()
        for (device in devices) {
            if (device.type == AudioDeviceInfo.TYPE_BUILTIN_MIC && device.id != builtIn?.id) continue
            if (device.type == AudioDeviceInfo.TYPE_BLE_HEADSET && hasSco) continue
            val input = describeInput(device) ?: continue
            if (listed.none { it["id"] == input.id }) {
                listed.add(
                    mapOf(
                        "id" to input.id,
                        "name" to input.name,
                        "isBluetooth" to input.isBluetooth,
                    ),
                )
            }
        }
        return listed
    }

    private fun selectAudioInput(deviceId: String?, result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.error("unavailable", "No context", null)
            return
        }
        val target = if (deviceId == null) {
            null
        } else {
            val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val match = manager.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull {
                describeInput(it)?.id == deviceId
            }
            if (match == null) {
                result.error("missing", "No such microphone", null)
                return
            }
            match
        }
        if (setPreferredInput(target)) {
            result.success(null)
        } else {
            result.error("unavailable", "Audio device module is unavailable", null)
        }
    }

    private fun setPreferredInput(device: AudioDeviceInfo?): Boolean = try {
        val plugin: com.cloudwebrtc.webrtc.FlutterWebRTCPlugin? =
            com.cloudwebrtc.webrtc.FlutterWebRTCPlugin.sharedSingleton
        val adm = plugin?.javaClass?.getMethod("getAudioDeviceModule")?.invoke(plugin)
        if (adm == null) {
            false
        } else {
            adm.javaClass.getMethod("setPreferredInputDevice", AudioDeviceInfo::class.java)
                .invoke(adm, device)
            true
        }
    } catch (e: Exception) {
        Log.w("VoiceRoom", "Could not select audio input", e)
        false
    }

    @SuppressLint("InlinedApi")
    private fun describeInput(device: AudioDeviceInfo): AudioInput? {
        val product = device.productName?.toString()?.trim().orEmpty()
        return when (device.type) {
            AudioDeviceInfo.TYPE_BUILTIN_MIC ->
                AudioInput("microphone-${addressOf(device)}", "Built-in microphone", isBluetooth = false)
            AudioDeviceInfo.TYPE_WIRED_HEADSET ->
                AudioInput("wired-headset", "Wired headset", isBluetooth = false)
            AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE ->
                AudioInput(
                    if (product.isEmpty()) "usb-headset" else "usb-$product",
                    product.ifEmpty { "USB headset" },
                    isBluetooth = false,
                )
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO ->
                AudioInput("bluetooth", product.ifEmpty { "Bluetooth headset" }, isBluetooth = true)
            AudioDeviceInfo.TYPE_BLE_HEADSET ->
                AudioInput("ble-headset", product.ifEmpty { "Bluetooth headset" }, isBluetooth = true)
            else -> null
        }
    }

    private fun addressOf(device: AudioDeviceInfo): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) device.address else ""
}

/** Follows phone calls, through audio focus, and headphones while in a room. */
private class VoiceRoomSound(context: Context) {
    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val handler = Handler(Looper.getMainLooper())
    private var isHolding = false
    private var request: AudioFocusRequest? = null

    // A phone call takes the sound for a while and gives it back. An app that
    // takes it for good, such as a music player, leaves the room alone.
    // ponytail: after that this hears of no phone call until the next room.
    // Android still keeps the microphone from the room during one. Follow
    // AudioManager's mode as well (API 31) if that is not enough.
    private val onFocus = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> interrupted(true)
            AudioManager.AUDIOFOCUS_GAIN -> interrupted(false)
        }
    }

    private val onDevices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = tellOutputs()

        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = tellOutputs()
    }

    /** Follows headphones. Android reports the ones already there at once. */
    fun start() = manager.registerAudioDeviceCallback(onDevices, handler)

    /**
     * Follows phone calls. LiveKit asks for the sound as the join starts and
     * hears nothing back, so this asks again once inside, after it.
     */
    fun holdFocus() {
        if (isHolding) return
        isHolding = true
        val answer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val asked = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                // During a phone call the answer is "once it ends".
                .setAcceptsDelayedFocusGain(true)
                .setOnAudioFocusChangeListener(onFocus, handler)
                .build()
            request = asked
            manager.requestAudioFocus(asked)
        } else {
            @Suppress("DEPRECATION")
            manager.requestAudioFocus(onFocus, AudioManager.STREAM_VOICE_CALL, AudioManager.AUDIOFOCUS_GAIN)
        }
        if (answer == AudioManager.AUDIOFOCUS_REQUEST_DELAYED) interrupted(true)
    }

    fun stop() {
        manager.unregisterAudioDeviceCallback(onDevices)
        val asked = request
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && asked != null) {
            manager.abandonAudioFocusRequest(asked)
        } else {
            @Suppress("DEPRECATION")
            manager.abandonAudioFocus(onFocus)
        }
    }

    private fun interrupted(isInterrupted: Boolean) =
        VoiceRoomChannel.tell("interrupted", mapOf("isInterrupted" to isInterrupted))

    private fun tellOutputs() {
        val types = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
        VoiceRoomChannel.tell(
            "outputs",
            mapOf(
                "hasHeadset" to types.any { it in HEADSETS },
                "hasEarpiece" to (AudioDeviceInfo.TYPE_BUILTIN_EARPIECE in types),
            ),
        )
    }

    private companion object {
        // The headphones LiveKit sends a conversation to.
        @SuppressLint("InlinedApi")
        val HEADSETS = setOf(
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_BLE_HEADSET,
        )
    }
}

/**
 * The foreground service of a voice room, with a notification that has mute
 * and leave (#5942).
 *
 * It is a `microphone` service for someone who allowed the microphone, and a
 * `mediaPlayback` one for someone who only listens. It runs from the join
 * until the room is left, however that happens, and is never restarted.
 */
class VoiceRoomService : Service() {
    private var type = 0
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_MUTE -> VoiceRoomChannel.status?.let {
                VoiceRoomChannel.tell("muted", mapOf("isMuted" to !it.isMuted))
            }
            ACTION_LEAVE -> VoiceRoomChannel.tell("leave")
        }
        // Even when the room is already gone: Android demands it of a service
        // started this way.
        update()
        if (VoiceRoomChannel.status == null) finish() else VoiceRoomChannel.service = this
        return START_NOT_STICKY
    }

    /** Shows [VoiceRoomChannel.status] as it is now. */
    fun update() {
        val wanted = if (mayRecord()) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        }
        // Entering the foreground as the same type would be checked again, and
        // refused while another app is open. A move to the microphone can be
        // refused then too, which leaves the type as it was.
        if (type == wanted || (!enterForeground(wanted) && type != 0)) {
            notifications().notify(NOTIFICATION_ID, buildNotification())
        } else if (type == 0 && !enterForeground(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)) {
            finish()
        } else if (wakeLock == null) {
            holdAwake()
        }
    }

    private fun enterForeground(wanted: Int): Boolean = try {
        ServiceCompat.startForeground(this, NOTIFICATION_ID, buildNotification(), wanted)
        type = wanted
        true
    } catch (e: SecurityException) {
        Log.w(TAG, "Type $wanted refused", e)
        false
    } catch (e: IllegalStateException) {
        Log.w(TAG, "The foreground refused", e)
        false
    }

    // Sound keeps the phone awake by itself, but a quiet room has to stay
    // connected too.
    @SuppressLint("WakelockTimeout")
    private fun holdAwake() {
        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "quark:voice_room")
            .also { it.acquire() }
    }

    /** Ends the service and its notification. */
    fun finish() {
        VoiceRoomChannel.service = null
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** Quark was closed from the recents list. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        // The engine may live on for the music.
        VoiceRoomChannel.tell("leave")
        finish()
    }

    override fun onDestroy() {
        VoiceRoomChannel.service = null
        wakeLock?.release()
        wakeLock = null
        super.onDestroy()
    }

    private fun mayRecord() =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun notifications() = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notifications().createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Voice rooms", NotificationManager.IMPORTANCE_LOW)
                    .apply { setShowBadge(false) },
            )
        }
        val status = VoiceRoomChannel.status
        val text = when {
            status == null -> ""
            !status.canTalk -> "Listening"
            status.isMuted -> "Muted"
            else -> "Your microphone is on"
        }
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(status?.title ?: "Voice room")
            .setContentText(text)
            .setOngoing(true)
            .setSilent(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        packageManager.getLaunchIntentForPackage(packageName)?.let {
            builder.setContentIntent(PendingIntent.getActivity(this, 0, it, PENDING_FLAGS))
        }
        if (status?.canTalk == true) {
            builder.addAction(0, if (status.isMuted) "Unmute" else "Mute", action(ACTION_MUTE))
        }
        return builder.addAction(0, "Leave", action(ACTION_LEAVE)).build()
    }

    private fun action(name: String): PendingIntent = PendingIntent.getService(
        this,
        0,
        Intent(this, VoiceRoomService::class.java).setAction(name),
        PENDING_FLAGS,
    )

    private companion object {
        const val TAG = "VoiceRoom"
        const val CHANNEL_ID = "voice_room"
        const val NOTIFICATION_ID = 5942
        const val ACTION_MUTE = "org.autobutler.quark.voice_room.MUTE"
        const val ACTION_LEAVE = "org.autobutler.quark.voice_room.LEAVE"
        const val PENDING_FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    }
}
