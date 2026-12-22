package org.autobutler

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Measures a recording's waveform with the phone's own decoder (#4929): one
 * byte for each hundredth of a second, the loudest sample in it from 0 to 255,
 * or null for a file the phone cannot decode.
 */
object AudioPeaksChannel {
    private const val WINDOWS_PER_SECOND = 100
    private const val DEQUEUE_TIMEOUT_US = 10_000L
    private const val MEASURE_TIMEOUT_MS = 120_000L

    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "org.autobutler.quark/audio_peaks").setMethodCallHandler { call, result ->
            if (call.method != "measure") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            if (path == null) {
                result.error("bad_args", "path is required", null)
                return@setMethodCallHandler
            }
            executor.execute {
                val windows = try {
                    measure(path)
                } catch (e: Exception) {
                    null
                }
                main.post { result.success(windows) }
            }
        }
    }

    private fun measure(path: String): ByteArray? {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull { mimeOf(extractor, it).startsWith("audio/") }
                ?: return null
            extractor.selectTrack(track)
            val codec = MediaCodec.createDecoderByType(mimeOf(extractor, track))
            try {
                codec.configure(extractor.getTrackFormat(track), null, null, 0)
                codec.start()
                return decode(extractor, codec)
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun mimeOf(extractor: MediaExtractor, track: Int): String =
        extractor.getTrackFormat(track).getString(MediaFormat.KEY_MIME).orEmpty()

    private fun decode(extractor: MediaExtractor, codec: MediaCodec): ByteArray? {
        val deadline = SystemClock.elapsedRealtime() + MEASURE_TIMEOUT_MS
        val info = MediaCodec.BufferInfo()
        val out = ByteArrayOutputStream()
        var windows: Windows? = null
        var fed = false
        while (SystemClock.elapsedRealtime() < deadline) {
            if (!fed) fed = feed(extractor, codec)
            val index = codec.dequeueOutputBuffer(info, DEQUEUE_TIMEOUT_US)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                windows = Windows(codec.outputFormat, out)
            } else if (index >= 0) {
                codec.getOutputBuffer(index)?.let { buffer ->
                    buffer.position(info.offset)
                    buffer.limit(info.offset + info.size)
                    windows?.add(buffer.slice().order(ByteOrder.nativeOrder()))
                }
                codec.releaseOutputBuffer(index, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return windows?.finish()
            }
        }
        return null
    }

    private fun feed(extractor: MediaExtractor, codec: MediaCodec): Boolean {
        val index = codec.dequeueInputBuffer(DEQUEUE_TIMEOUT_US)
        if (index < 0) return false
        val size = codec.getInputBuffer(index)?.let { extractor.readSampleData(it, 0) } ?: -1
        if (size < 0) {
            codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            return true
        }
        codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
        extractor.advance()
        return false
    }

    private class Windows(format: MediaFormat, private val out: ByteArrayOutputStream) {
        private val isFloat = format.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
            format.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
        private val windowSamples = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) *
            max(1, format.getInteger(MediaFormat.KEY_SAMPLE_RATE) / WINDOWS_PER_SECOND)
        private var loudest = 0f
        private var samples = 0

        fun add(pcm: ByteBuffer) {
            if (isFloat) {
                val floats = pcm.asFloatBuffer()
                while (floats.hasRemaining()) add(abs(floats.get()))
            } else {
                val shorts = pcm.asShortBuffer()
                while (shorts.hasRemaining()) add(abs(shorts.get() / 32768f))
            }
        }

        fun finish(): ByteArray? {
            if (samples > 0) close()
            return out.toByteArray().takeIf { it.isNotEmpty() }
        }

        private fun add(sample: Float) {
            loudest = max(loudest, sample)
            samples++
            if (samples == windowSamples) close()
        }

        private fun close() {
            out.write((min(loudest, 1f) * 255).roundToInt())
            loudest = 0f
            samples = 0
        }
    }
}
