package com.snowyen0909.yueduo

import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.GenerationConfig
import com.k2fsa.sherpa.onnx.WaveReader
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
                "zipvoice" -> with(config.model.zipvoice) {
                    encoder = cfg.getValue("encoder")
                    decoder = cfg.getValue("decoder")
                    vocoder = cfg.getValue("vocoder")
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
        val text = requireNotNull(call.argument<String>("text"))
        val rate = call.argument<Double>("speed")?.toFloat() ?: 1f
        val audio = if (call.method == "gen_clone") {
            val wave = WaveReader.readWave(requireNotNull(call.argument<String>("refAudioPath")))
            check(wave.sampleRate > 0 && wave.samples.isNotEmpty()) { "無法讀取參考錄音" }
            val options = GenerationConfig().apply {
                referenceAudio = wave.samples
                referenceSampleRate = wave.sampleRate
                referenceText = requireNotNull(call.argument<String>("refText"))
                numSteps = call.argument<Int>("numSteps") ?: 4
                speed = rate
            }
            engine.generateWithConfig(text, options)
        } else {
            engine.generate(text, call.argument<Int>("sid") ?: 0, rate)
        }
        check(audio.sampleRate > 0 && audio.samples.isNotEmpty()) { "無法合成語音" }
        return mapOf("samples" to audio.samples, "sampleRate" to audio.sampleRate)
    }
}
