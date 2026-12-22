package com.snowyen0909.yueduo

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import kotlin.math.abs

// Recording starts only after the consent action in the sheet and Android permission.
// The worker owns the recorder and writes a bounded mono PCM WAV in the app cache.
class VoiceRecording(private val activity: Activity) {
    companion object {
        const val REQUEST = 8216
        private const val RATE = 24000
    }

    private val worker = Executors.newSingleThreadExecutor()
    private var pending: Pair<String, Result>? = null
    @Volatile private var capturing = false
    @Volatile private var samples = 0
    @Volatile private var lastSpeech = 0
    @Volatile private var level = 0.0
    private var file: File? = null
    private var failure: String? = null

    fun handle(call: MethodCall, result: Result) {
        when (call.method) {
            "startRecording" -> {
                val path = call.argument<String>("path")
                if (path == null || pending != null || capturing) {
                    result.error("busy", "錄音正在使用中", null)
                    return
                }
                pending = path to result
                if (allowed()) permissionResult()
                else activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST)
            }
            "pollMeter" -> result.success(mapOf(
                "level" to level, "recording" to capturing, "hasSpeech" to (lastSpeech > 0),
                "elapsedMs" to samples * 1000 / RATE, "silentMs" to (samples - lastSpeech) * 1000 / RATE))
            "stopRecording" -> {
                stopCapture()
                worker.execute {
                    val error = failure
                    if (error != null) result.error("audio", error, null)
                    else result.success(mapOf("path" to (file?.path ?: ""), "durationMs" to samples * 1000 / RATE))
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun allowed() = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    fun permissionResult() {
        val (path, result) = pending ?: return
        pending = null
        if (!allowed() || activity.isFinishing || activity.isDestroyed) {
            result.error("permission", "請允許使用麥克風，或改用匯入錄音", null)
            return
        }
        samples = 0
        lastSpeech = 0
        level = 0.0
        capturing = true
        worker.execute {
            var recorder: AudioRecord? = null
            var started = false
            file = null
            failure = null
            try {
                val target = File(path).canonicalFile
                require(target.parentFile == activity.cacheDir.canonicalFile && target.name.startsWith("clone_rec_"))
                val channel = AudioFormat.CHANNEL_IN_MONO
                val encoding = AudioFormat.ENCODING_PCM_16BIT
                val minSize = AudioRecord.getMinBufferSize(RATE, channel, encoding)
                check(minSize > 0 && allowed()) { "此裝置不支援 24 kHz 錄音" }
                recorder = AudioRecord(MediaRecorder.AudioSource.MIC, RATE, channel, encoding, maxOf(minSize, 9600))
                recorder.startRecording()
                check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "無法啟動麥克風" }
                started = true
                result.success(true)
                val pcm = ShortArray(RATE * 15)
                while (capturing && samples < pcm.size) {
                    val start = samples
                    val count = recorder.read(pcm, start, minOf(1200, pcm.size - start))
                    check(count > 0) { "錄音已中斷" }
                    var peak = 0
                    for (i in start until start + count) peak = maxOf(peak, abs(pcm[i].toInt()))
                    samples += count
                    level = (peak / 12000.0).coerceAtMost(1.0)
                    if (peak >= 900) lastSpeech = samples
                }
                recorder.stop()
                if (samples > 0) {
                    writeWav(target, pcm, samples)
                    file = target
                }
            } catch (e: Exception) {
                failure = e.message ?: "無法錄音"
                if (!started) result.error("audio", failure, null)
            } finally {
                recorder?.release()
                capturing = false
            }
        }
    }

    fun stopCapture() { capturing = false }

    fun close() {
        stopCapture()
        pending?.second?.success(false)
        pending = null
        worker.shutdown()
    }

    private fun writeWav(target: File, pcm: ShortArray, count: Int) {
        val wav = ByteBuffer.allocate(44 + count * 2).order(ByteOrder.LITTLE_ENDIAN)
        wav.put("RIFF".toByteArray()).putInt(36 + count * 2).put("WAVEfmt ".toByteArray())
        wav.putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
        wav.put("data".toByteArray()).putInt(count * 2)
        wav.asShortBuffer().put(pcm, 0, count)
        target.writeBytes(wav.array())
    }
}
