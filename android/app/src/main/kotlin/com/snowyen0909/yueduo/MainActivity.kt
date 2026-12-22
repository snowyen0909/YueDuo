package com.snowyen0909.yueduo

import android.content.Intent
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private lateinit var controls: MethodChannel
    private var turnPages = false
    private val recording = VoiceRecording(this)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        registerReaderChannels(messenger)
        MethodChannel(messenger, "yueduo/voice_clone").setMethodCallHandler(recording::handle)
        controls = MethodChannel(messenger, "yueduo/controls")
        controls.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "volumeKeys" -> turnPages = call.arguments == true
                    "playback" -> {
                        val service = Intent(this, PlaybackService::class.java)
                        if (call.arguments == true) startForegroundService(service)
                        else stopService(service)
                    }
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            } catch (e: Exception) {
                result.error("controls", e.message, null)
            }
        }
        PlaybackService.onPauseRequest = { controls.invokeMethod("pause", null) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        recording.close()
        PlaybackService.onPauseRequest = null
        stopService(Intent(this, PlaybackService::class.java))
        controls.setMethodCallHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onStop() {
        recording.stopCapture()
        super.onStop()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == VoiceRecording.REQUEST) recording.permissionResult()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val direction = when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP -> -1
            KeyEvent.KEYCODE_VOLUME_DOWN -> 1
            else -> 0
        }
        if (!turnPages || direction == 0) return super.dispatchKeyEvent(event)
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            controls.invokeMethod("turn", direction)
        }
        return true
    }
}
