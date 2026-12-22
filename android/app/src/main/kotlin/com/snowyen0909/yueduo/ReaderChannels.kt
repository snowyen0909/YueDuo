package com.snowyen0909.yueduo

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.roundToInt
import kotlin.math.sqrt

// Separate serial queues keep PDF scrolling responsive during OCR.
fun registerReaderChannels(messenger: BinaryMessenger) {
    fun register(name: String, methods: Set<String>, handler: (MethodCall) -> Any) {
        MethodChannel(messenger, "yueduo/$name", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, result ->
            if (call.method !in methods) {
                result.notImplemented()
            } else {
                try {
                    result.success(handler(call))
                } catch (e: Exception) {
                    result.error(name, e.message ?: e.javaClass.simpleName, null)
                }
            }
        }
    }
    register("pdf_render", setOf("pageCount", "renderPage"), ::pdf)
    register("manga_ocr", setOf("recognize"), ::recognize)
    register("offline_tts", setOf("load", "gen", "gen_clone"), OfflineSpeech()::handle)
}

private fun pdf(call: MethodCall): Any {
    val file = File(requireNotNull(call.argument<String>("path")))
    val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    val renderer = try {
        PdfRenderer(descriptor)
    } catch (e: Exception) {
        descriptor.close()
        throw e
    }
    // PdfRenderer owns the file descriptor after construction.
    renderer.use {
        if (call.method == "pageCount") return it.pageCount
        val index = requireNotNull(call.argument<Int>("page"))
        require(index in 0 until it.pageCount) { "PDF 頁碼超出範圍" }
        it.openPage(index).use { page ->
            val width = (call.argument<Int>("maxWidth") ?: 1600).coerceIn(1, 4096)
            require(page.width > 0 && page.height > 0)
            val scale = minOf(width.toDouble() / page.width, 8192.0 / page.height,
                sqrt(8_000_000.0 / page.width / page.height))
            val bitmap = Bitmap.createBitmap(
                (page.width * scale).roundToInt().coerceAtLeast(1),
                (page.height * scale).roundToInt().coerceAtLeast(1),
                Bitmap.Config.ARGB_8888)
            try {
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                val stream = ByteArrayOutputStream()
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, 92, stream))
                return stream.toByteArray()
            } finally {
                bitmap.recycle()
            }
        }
    }
}

private fun recognize(call: MethodCall): List<Map<String, Any>> {
    val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    require(bounds.outWidth > 0 && bounds.outHeight > 0) { "圖片解碼失敗" }
    val options = BitmapFactory.Options().apply { inSampleSize = 1 }
    while (bounds.outWidth.toLong() * bounds.outHeight / options.inSampleSize /
            options.inSampleSize > 8_000_000) {
        options.inSampleSize *= 2
    }
    val bitmap = requireNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options))
    try {
        val image = InputImage.fromBitmap(bitmap, 0)
        fun read(lang: String) = when (lang) {
            "ko" -> TextRecognition.getClient(KoreanTextRecognizerOptions.Builder().build())
            "en" -> TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            else -> TextRecognition.getClient(JapaneseTextRecognizerOptions.Builder().build())
        }.use { client -> Tasks.await(client.process(image)) }

        val result = when (val lang = call.argument<String>("lang")) {
            "ja", "ko", "en" -> read(lang)
            else -> {
                // Both CJK models support Latin. Prefer Japanese when kana are present.
                val ja = read("ja")
                if (ja.text.any { it in 'ぁ'..'ヿ' }) ja else {
                    val ko = read("ko")
                    if (ko.text.any { it in '가'..'힣' } || ja.text.isBlank()) ko else ja
                }
            }
        }
        val w = bitmap.width.toDouble()
        val h = bitmap.height.toDouble()
        return result.textBlocks.flatMap { it.lines }.mapNotNull { line ->
            val box = line.boundingBox ?: return@mapNotNull null
            if (line.text.isBlank() || !box.intersect(0, 0, bitmap.width, bitmap.height)) {
                return@mapNotNull null
            }
            mapOf("text" to line.text.trim(), "x" to box.left / w, "y" to box.top / h,
                "w" to box.width() / w, "h" to box.height() / h)
        }
    } finally {
        bitmap.recycle()
    }
}
