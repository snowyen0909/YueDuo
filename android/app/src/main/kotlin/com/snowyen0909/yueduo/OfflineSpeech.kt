package com.snowyen0909.yueduo

import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import io.flutter.plugin.common.MethodCall

// Called only from the offline_tts serial background queue.
class OfflineSpeech {
    private var tts: OfflineTts? = null

    fun handle(call: MethodCall): Map<String, Any> {
        if (call.method == "load") {
            val cfg = requireNotNull(call.argument<Map<String, String>>("cfg"))
            val config = OfflineTtsConfig()
            config.ruleFsts = cfg.getValue("ruleFsts")
            config.ruleFars = cfg.getValue("ruleFars")
            config.model.numThreads = (Runtime.getRuntime().availableProcessors() - 1).coerceIn(1, 4)
            when (cfg["kind"]) {
                "kokoro" -> with(config.model.kokoro) {
                    model = cfg.getValue("model")
                    voices = cfg.getValue("voices")
                    tokens = cfg.getValue("tokens")
                    lexicon = cfg.getValue("lexicon")
                }
                "matcha" -> with(config.model.matcha) {
                    acousticModel = cfg.getValue("model")
                    vocoder = cfg.getValue("vocoder")
                    tokens = cfg.getValue("tokens")
                    lexicon = cfg.getValue("lexicon")
                }
                else -> with(config.model.vits) {
                    model = cfg.getValue("model")
                    tokens = cfg.getValue("tokens")
                    lexicon = cfg.getValue("lexicon")
                }
            }
            tts?.release()
            tts = null
            val engine = OfflineTts(null, config)
            check(engine.sampleRate() > 0) { "無法載入語音模型" }
            tts = engine
            return mapOf("speakers" to engine.numSpeakers(), "sampleRate" to engine.sampleRate())
        }
        val engine = checkNotNull(tts) { "還沒有載入語音模型" }
        val audio = engine.generate(
            requireNotNull(call.argument<String>("text")),
            call.argument<Int>("sid") ?: 0,
            call.argument<Double>("speed")?.toFloat() ?: 1f)
        return mapOf("samples" to audio.samples, "sampleRate" to audio.sampleRate)
    }
}
