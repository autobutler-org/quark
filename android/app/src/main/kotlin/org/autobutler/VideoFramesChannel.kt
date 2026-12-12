package org.autobutler

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Reads the exact frame of a video at a time, as a JPEG (#4159): the frame a
 * person picked as a Live Photo's key photo has to be the one they saw, not
 * the sync frame before it, which is all the thumbnail plugin asks
 * MediaMetadataRetriever for. One retriever is kept per open source, so
 * scrubbing a strip of frames reads the clip's header once.
 */
object VideoFramesChannel {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val open = HashMap<String, MediaMetadataRetriever>()

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "org.autobutler.quark/video_frames").setMethodCallHandler { call, result ->
            when (call.method) {
                "frameAt" -> {
                    val url = call.argument<String>("url")
                    val atMs = call.argument<Number>("atMs")?.toLong()
                    val longEdge = call.argument<Number>("longEdge")?.toInt()
                    if (url == null || atMs == null || longEdge == null) {
                        result.error("bad_args", "url, atMs and longEdge are required", null)
                        return@setMethodCallHandler
                    }
                    executor.execute {
                        val jpeg = try {
                            frameAt(url, atMs, longEdge)
                        } catch (e: Exception) {
                            null
                        }
                        main.post { result.success(jpeg) }
                    }
                }
                "close" -> {
                    val url = call.argument<String>("url")
                    executor.execute {
                        open.remove(url)?.release()
                        main.post { result.success(null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun frameAt(url: String, atMs: Long, longEdge: Int): ByteArray? {
        val retriever = open.getOrPut(url) {
            MediaMetadataRetriever().apply { setDataSource(url, HashMap()) }
        }
        val atUs = atMs * 1000
        // Both calls keep the frame's aspect ratio, and its rotation, so a
        // square box bounds the long edge whichever way the clip was shot.
        val frame: Bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            retriever.getScaledFrameAtTime(atUs, MediaMetadataRetriever.OPTION_CLOSEST, longEdge, longEdge)
        } else {
            retriever.getFrameAtTime(atUs, MediaMetadataRetriever.OPTION_CLOSEST)?.let { full ->
                val scale = minOf(1.0, longEdge.toDouble() / max(full.width, full.height))
                if (scale >= 1.0) full else Bitmap.createScaledBitmap(
                    full,
                    max(1, (full.width * scale).roundToInt()),
                    max(1, (full.height * scale).roundToInt()),
                    true,
                )
            }
        } ?: return null
        val out = ByteArrayOutputStream()
        frame.compress(Bitmap.CompressFormat.JPEG, 92, out)
        return out.toByteArray()
    }
}
