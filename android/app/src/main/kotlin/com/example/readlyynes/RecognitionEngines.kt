package com.example.readlyynes

import android.content.Context
import android.graphics.*
import ai.onnxruntime.*
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodCall
import org.json.JSONArray
import org.json.JSONObject
import java.nio.FloatBuffer
import java.nio.LongBuffer
import kotlin.math.*

private interface ImageEngine<T> : AutoCloseable {
    fun recognize(image: Bitmap): T
}

private class PrintedOcrEngine : ImageEngine<List<WordDetection>> {
    private val client = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    override fun recognize(image: Bitmap): List<WordDetection> {
        val text = Tasks.await(client.process(InputImage.fromBitmap(image, 0)))
        return buildList {
            text.textBlocks.forEachIndexed { blockIndex, block ->
                block.lines.forEachIndexed { lineIndex, line ->
                    for (word in line.elements) {
                        val box = word.boundingBox ?: continue
                        if (!box.intersect(0, 0, image.width, image.height)) continue
                        add(
                            WordDetection(
                                text = word.text,
                                left = box.left,
                                top = box.top,
                                right = box.right,
                                bottom = box.bottom,
                                block = blockIndex,
                                line = lineIndex
                            )
                        )
                    }
                }
            }
        }
    }

    override fun close() = client.close()
}

private class HandwritingEngine(context: Context) : ImageEngine<String> {
    private val assets = context.assets
    private val env = OrtEnvironment.getEnvironment()
    private fun config(name: String) = assets.open("trocr/$name.json").bufferedReader().use { it.readText() }
    private val tokens = JSONArray(config("tokens"))
    private val settings = JSONObject(config("config"))
    private val processor = JSONObject(config("preprocessor_config"))
    private val decoderConfig = settings.getJSONObject("decoder")
    private val start = settings.optLong("decoder_start_token_id", decoderConfig.optLong("decoder_start_token_id", 2))
    private val end = settings.optLong("eos_token_id", decoderConfig.optLong("eos_token_id", 2))
    private val side = settings.getJSONObject("encoder").getInt("image_size")
    private fun load(name: String): OrtSession {
        val bytes = assets.open("trocr/${name}_model_quantized.onnx").use { it.readBytes() }
        return OrtSession.SessionOptions().use {
            it.setIntraOpNumThreads(2)
            env.createSession(bytes, it)
        }
    }

    private val encoder = load("encoder")
    private val decoder = try {
        load("decoder")
    } catch (e: Throwable) {
        encoder.close(); throw e
    }

    override fun recognize(image: Bitmap): String {
        val square = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        val pixels = IntArray(side * side)
        try {
            val scale = side.toFloat() / max(image.width, image.height)
            val x = (side - image.width * scale) / 2
            val y = (side - image.height * scale) / 2
            Canvas(square).apply {
                drawColor(Color.WHITE)
                drawBitmap(image, null, RectF(x, y, side - x, side - y), Paint(Paint.FILTER_BITMAP_FLAG))
            }
            square.getPixels(pixels, 0, side, 0, 0, side, side)
        } finally {
            square.recycle()
        }
        val input = FloatArray(pixels.size * 3)
        for (channel in 0..2) {
            val mean = processor.getJSONArray("image_mean").getDouble(channel).toFloat()
            val std = processor.getJSONArray("image_std").getDouble(channel).toFloat()
            for (i in pixels.indices) {
                // Scaling can interpolate black and white. Quantize again before normalization.
                val component = if ((pixels[i] and 255) < 192) 0 else 255
                input[channel * pixels.size + i] = (component / 255f - mean) / std
            }
        }
        val shape = longArrayOf(1, 3, side.toLong(), side.toLong())
        OnnxTensor.createTensor(env, FloatBuffer.wrap(input), shape).use { tensor ->
            encoder.run(mapOf("pixel_values" to tensor)).use { features ->
                return decode(features[0] as OnnxTensor)
            }
        }
    }

    private fun decode(hidden: OnnxTensor): String {
        val ids = mutableListOf(start)
        val result = StringBuilder()
        // The non-merged decoder consumes the complete prefix, without a KV cache.
        repeat(96) {
            val shape = longArrayOf(1, ids.size.toLong())
            val next = OnnxTensor.createTensor(env, LongBuffer.wrap(ids.toLongArray()), shape).use { prefix ->
                decoder.run(mapOf("input_ids" to prefix, "encoder_hidden_states" to hidden), setOf("logits")).use { output ->
                    val logits = output[0] as OnnxTensor
                    val scores = logits.floatBuffer
                    val size = logits.info.shape.last().toInt()
                    val offset = scores.limit() - size
                    var best = 0
                    for (i in 1 until size) if (scores[offset + i] > scores[offset + best]) best = i
                    best.toLong()
                }
            }
            if (next == end) return result.toString().replace('▁', ' ').trim()
            ids.add(next)
            if (next > 3) result.append(tokens.getString(next.toInt()))
        }
        throw IllegalStateException("Incomplete line")
    }

    override fun close() {
        decoder.close()
        encoder.close()
    }
}

/**
 * Separates printed OCR input and HTR input from the PDF image while sharing
 * the exact same page coordinate system (PRD v2.2 §2 B03, §4.C, §4.D).
 *
 * All recognition inputs derive from the perspective-corrected workingSource
 * (never double-processed from an already-filtered PDF JPEG), and strictly respect
 * ShadowMode.OFF ("Mati") by leaving the image uncorrected.
 */
class RecognitionEngines(private val context: Context) : AutoCloseable {
    private var handwriting: HandwritingEngine? = null
    private var printed: PrintedOcrEngine? = null

    // Active-page HTR cache (cleared automatically on page switch, finish, or close()).
    private var htrBitmap: Bitmap? = null
    private var htrKey: String? = null

    fun recognize(call: MethodCall, cancelled: () -> Boolean = { false }): Any {
        if (cancelled()) throw InterruptedException("cancelled")
        val sourcePath = call.argument<String>("workingSource")?.takeIf { it.isNotEmpty() }
            ?: call.argument<String>("path")!!
        val locked = call.argument<List<List<Double>>>("locked").orEmpty()
        val action = call.argument<String>("action")!!
        val shadowMode = ShadowMode.fromCode(call.argument<Int>("shadowMode"))
        val ignoreRaw = call.argument<List<List<Double>>>("ignore").orEmpty()
        val areasRaw = call.argument<List<List<Double>>>("areas").orEmpty()
        val riskRaw = call.argument<List<Map<String, Any>>>("riskRegions").orEmpty()

        val risks = riskRaw.mapNotNull { m ->
            val box = (m["box"] as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }
            if (box != null && box.size == 4) {
                RiskBox(box[0], box[1], box[2], box[3], (m["reason"] as? String) ?: "risk")
            } else null
        }

        if (action == "print") {
            val bands = call.argument<List<List<Double>>>("bands").orEmpty()
            return runPrintedOcr(sourcePath, shadowMode, locked, ignoreRaw, areasRaw, risks, bands, cancelled)
        }

        if (action == "detect") {
            return runLineDetection(sourcePath, shadowMode, locked, ignoreRaw, areasRaw, cancelled)
        }

        if (action == "line") {
            return runHandwritingLine(sourcePath, shadowMode, locked, ignoreRaw, call.argument<List<Double>>("box")!!, cancelled)
        }

        throw IllegalArgumentException("Unknown action: $action")
    }

    private fun runPrintedOcr(
        sourcePath: String,
        shadowMode: ShadowMode,
        locked: List<List<Double>>,
        ignoreRaw: List<List<Double>>,
        areasRaw: List<List<Double>>,
        risks: List<RiskBox>,
        bands: List<List<Double>>,
        cancelled: () -> Boolean
    ): List<Map<String, Any>> {
        // Release any stale HTR buffer before allocating printed OCR buffers (RAM hygiene A09).
        clearHtrCache()

        val srcBitmap = requireNotNull(BitmapFactory.decodeFile(sourcePath))
        val w = srcBitmap.width
        val h = srcBitmap.height
        val srcPixels = IntArray(w * h)
        try {
            srcBitmap.getPixels(srcPixels, 0, w, 0, 0, w, h)
        } finally {
            srcBitmap.recycle()
        }

        if (cancelled()) throw InterruptedException("cancelled")

        val ignoreRects = ignoreRaw.mapNotNull { toRectOrNull(it, w, h) }
        val areaRects = areasRaw.mapNotNull { toRectOrNull(it, w, h) }
        val field = ShadowCorrector.estimateField(w, h, srcPixels, cancelled)
        val combinedRisks = ShadowCorrector.mergeRiskBoxes(
            risks + StrokeGuard.detectSourceRiskRegions(w, h, srcPixels, field, cancelled)
        )

        val engine = printed ?: PrintedOcrEngine().also { printed = it }

        // Every pass uses the same binary pipeline as the displayed page.
        val locks = StrokeGuard.normalizedRegions(locked, w, h)
        val clips = bands.mapNotNull { toRectOrNull(it, w, h) }
        val primaryWords = runPrintedPass(
            locks = locks,
            clips = clips,
            engine = engine,
            w = w,
            h = h,
            srcPixels = srcPixels,
            field = field,
            mode = shadowMode,
            ignoreRects = ignoreRects,
            areaRects = areaRects,
            cancelled = cancelled
        )

        if (cancelled()) throw InterruptedException("cancelled")

        // PRD §4.D: Compare Normal vs Light on shadowed pages / shadow edges / risk regions.
        val comparedWords = if (shadowMode != ShadowMode.OFF &&
            shadowMode != ShadowMode.LIGHT &&
            OcrQualityGuard.shouldCompareWithLight(primaryWords, field, combinedRisks, w, h)
        ) {
            val lightWords = runPrintedPass(
                locks = locks,
                clips = clips,
                engine = engine,
                w = w,
                h = h,
                srcPixels = srcPixels,
                field = field,
                mode = ShadowMode.LIGHT,
                ignoreRects = ignoreRects,
                areaRects = areaRects,
                cancelled = cancelled
            )
            OcrQualityGuard.reconcile(
                normalWords = primaryWords,
                lightWords = lightWords,
                width = w,
                height = h,
                sourcePixels = srcPixels,
                field = field,
                riskRegions = combinedRisks
            )
        } else {
            OcrQualityGuard.filterSinglePass(
                words = primaryWords,
                width = w,
                height = h,
                sourcePixels = srcPixels,
                field = field,
                riskRegions = combinedRisks
            )
        }

        val finalWords = if (shadowMode != ShadowMode.OFF &&
            (combinedRisks.isNotEmpty() || locks.isNotEmpty() || comparedWords.any { it.needsReview })
        ) {
            val reference = runPrintedPass(engine, w, h, srcPixels, field, ShadowMode.OFF,
                ignoreRects, areaRects, locks, clips, cancelled)
            OcrQualityGuard.compareReference(comparedWords, reference, w, h, srcPixels, field)
        } else comparedWords
        return finalWords.map { word ->
            buildMap<String, Any> {
                put("text", word.text)
                put("block", word.block)
                put("line", word.line)
                put("box", listOf(word.left, word.top, word.right, word.bottom))
                put("needsReview", word.needsReview)
                word.alternative?.let { put("alternative", it) }
                if (!word.note.isNullOrEmpty()) put("note", word.note)
            }
        }
    }

    private fun runPrintedPass(
        engine: PrintedOcrEngine,
        w: Int,
        h: Int,
        srcPixels: IntArray,
        field: BackgroundField,
        mode: ShadowMode,
        ignoreRects: List<Rect>,
        areaRects: List<Rect>,
        locks: List<RiskBox>,
        clips: List<Rect>,
        cancelled: () -> Boolean
    ): List<WordDetection> {
        val pixels = IntArray(w * h)
        ShadowCorrector.process(
            width = w,
            height = h,
            sourcePixels = srcPixels,
            destPixels = pixels,
            mode = mode,
            outputKind = OutputKind.OCR_PRINTED,
            locked = locks,
            precomputedField = field,
            cancelled = cancelled
        )
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        try {
            bmp.setPixels(pixels, 0, w, 0, 0, w, h)
            val canvas = Canvas(bmp)
            val white = Paint().apply { color = Color.WHITE }
            for (r in ignoreRects) canvas.drawRect(r, white)
            for (r in areaRects) canvas.drawRect(r, white)
            if (cancelled()) throw InterruptedException("cancelled")
            if (clips.isEmpty()) return engine.recognize(bmp)
            val words = mutableListOf<WordDetection>()
            for (clip in clips) {
                if (cancelled()) throw InterruptedException("cancelled")
                val crop = Bitmap.createBitmap(bmp, clip.left, clip.top, clip.width(), clip.height())
                try {
                    for (word in engine.recognize(crop)) {
                        words.add(word.copy(left = word.left + clip.left, right = word.right + clip.left,
                            top = word.top + clip.top, bottom = word.bottom + clip.top,
                            block = -1 - clip.top - word.block))
                    }
                } finally {
                    if (crop !== bmp) crop.recycle()
                }
            }
            return words
        } finally {
            bmp.recycle()
        }
    }

    private fun runLineDetection(
        sourcePath: String,
        shadowMode: ShadowMode,
        locked: List<List<Double>>,
        ignoreRaw: List<List<Double>>,
        areasRaw: List<List<Double>>,
        cancelled: () -> Boolean
    ): List<List<Int>> {
        clearHtrCache()
        val srcBitmap = requireNotNull(BitmapFactory.decodeFile(sourcePath))
        val w = srcBitmap.width
        val h = srcBitmap.height
        val srcPixels = IntArray(w * h)
        try {
            srcBitmap.getPixels(srcPixels, 0, w, 0, 0, w, h)
        } finally {
            srcBitmap.recycle()
        }

        if (cancelled()) throw InterruptedException("cancelled")

        val field = ShadowCorrector.estimateField(w, h, srcPixels, cancelled)
        val htrPixels = IntArray(w * h)
        // Detect geometry on the source and recognize the binary crop.
        ShadowCorrector.process(
            width = w,
            height = h,
            sourcePixels = srcPixels,
            destPixels = htrPixels,
            mode = shadowMode,
            outputKind = OutputKind.HTR_BW,
            locked = StrokeGuard.normalizedRegions(locked, w, h),
            precomputedField = field,
            cancelled = cancelled
        )

        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bmp.setPixels(htrPixels, 0, w, 0, 0, w, h)
        val ignoreRects = ignoreRaw.mapNotNull { toRectOrNull(it, w, h) }
        val white = Paint().apply { color = Color.WHITE }
        val canvas = Canvas(bmp)
        for (r in ignoreRects) canvas.drawRect(r, white)

        // Mask ignored regions in srcPixels too so LineDetector skips ignored areas.
        for (r in ignoreRects) {
            for (y in r.top until r.bottom) {
                val off = y * w
                for (x in r.left until r.right) srcPixels[off + x] = Color.WHITE
            }
        }

        htrBitmap = bmp
        htrKey = "$sourcePath:${shadowMode.code}:${ignoreRaw.hashCode()}:$locked"

        val areas = areasRaw.mapNotNull { toRectOrNull(it, w, h) }
        return areas.flatMap { area ->
            val detected = LineDetector(area.width(), area.height()).detectAdaptive(
                read = { y, row ->
                    System.arraycopy(srcPixels, (area.top + y) * w + area.left, row, 0, area.width())
                },
                areaLeft = area.left,
                areaTop = area.top,
                pageWidth = w,
                pageHeight = h,
                field = field
            )
            detected.mapNotNull { box ->
                val left = area.left + box.left
                val top = area.top + box.top
                val right = area.left + box.right
                val bottom = area.top + box.bottom
                // Verify real bi-directional stroke evidence on workingSource (eliminates A03 blank shadow edges!).
                val ev = StrokeGuard.inspectBoxEvidence(w, h, srcPixels, field, left, top, right, bottom)
                if (ev.valleyCount >= 3 || ev.strokeFraction >= 0.008f) {
                    listOf(left, top, right, bottom)
                } else null
            }
        }
    }

    private fun runHandwritingLine(
        sourcePath: String,
        shadowMode: ShadowMode,
        locked: List<List<Double>>,
        ignoreRaw: List<List<Double>>,
        boxCoords: List<Double>,
        cancelled: () -> Boolean
    ): String {
        val key = "$sourcePath:${shadowMode.code}:${ignoreRaw.hashCode()}:$locked"
        if (htrBitmap == null || htrKey != key) {
            clearHtrCache()
            val srcBitmap = requireNotNull(BitmapFactory.decodeFile(sourcePath))
            val w = srcBitmap.width
            val h = srcBitmap.height
            val srcPixels = IntArray(w * h)
            try {
                srcBitmap.getPixels(srcPixels, 0, w, 0, 0, w, h)
            } finally {
                srcBitmap.recycle()
            }
            val field = ShadowCorrector.estimateField(w, h, srcPixels, cancelled)
            val htrPixels = IntArray(w * h)
            ShadowCorrector.process(
                width = w,
                height = h,
                sourcePixels = srcPixels,
                destPixels = htrPixels,
                mode = shadowMode,
                outputKind = OutputKind.HTR_BW,
                locked = StrokeGuard.normalizedRegions(locked, w, h),
                precomputedField = field,
                cancelled = cancelled
            )
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            bmp.setPixels(htrPixels, 0, w, 0, 0, w, h)
            val white = Paint().apply { color = Color.WHITE }
            val canvas = Canvas(bmp)
            for (r in ignoreRaw.mapNotNull { toRectOrNull(it, w, h) }) canvas.drawRect(r, white)
            htrBitmap = bmp
            htrKey = key
        }

        if (cancelled()) throw InterruptedException("cancelled")
        val image = checkNotNull(htrBitmap)
        val box = toRectOrNull(boxCoords, image.width, image.height)
            ?: throw IllegalArgumentException("Invalid line box")
        val engine = handwriting ?: HandwritingEngine(context).also { handwriting = it }
        val crop = Bitmap.createBitmap(image, box.left, box.top, box.width(), box.height())
        try {
            return engine.recognize(crop)
        } finally {
            if (crop !== image) crop.recycle()
        }
    }

    private fun toRectOrNull(coords: List<Double>, w: Int, h: Int): Rect? {
        if (coords.size < 4) return null
        val r = Rect(coords[0].toInt(), coords[1].toInt(), coords[2].roundToInt(), coords[3].roundToInt())
        return if (r.intersect(0, 0, w, h) && r.width() > 0 && r.height() > 0) r else null
    }

    private fun clearHtrCache() {
        htrBitmap?.let { if (!it.isRecycled) it.recycle() }
        htrBitmap = null
        htrKey = null
    }

    override fun close() {
        clearHtrCache()
        printed?.close()
        printed = null
        handwriting?.close()
        handwriting = null
    }
}
