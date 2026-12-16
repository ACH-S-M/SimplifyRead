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

private class PrintedOcrEngine : ImageEngine<List<Map<String, Any>>> {
    private val client = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    override fun recognize(image: Bitmap): List<Map<String, Any>> {
        val text = Tasks.await(client.process(InputImage.fromBitmap(image, 0)))
        return buildList {
            text.textBlocks.forEachIndexed { blockIndex, block ->
                block.lines.forEachIndexed { lineIndex, line ->
                    for (word in line.elements) {
                        val box = word.boundingBox ?: continue
                        if (!box.intersect(0,0,image.width,image.height)) continue
                        add(mapOf("text" to word.text, "block" to blockIndex, "line" to lineIndex,
                            "box" to listOf(box.left,box.top,box.right,box.bottom)))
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
    private val start = settings.optLong("decoder_start_token_id", decoderConfig.optLong("decoder_start_token_id",2))
    private val end = settings.optLong("eos_token_id", decoderConfig.optLong("eos_token_id",2))
    private val side = settings.getJSONObject("encoder").getInt("image_size")
    private fun load(name: String): OrtSession {
        val bytes = assets.open("trocr/${name}_model_quantized.onnx").use { it.readBytes() }
        return OrtSession.SessionOptions().use {
            it.setIntraOpNumThreads(2)
            env.createSession(bytes, it)
        }
    }
    private val encoder = load("encoder")
    private val decoder = try { load("decoder") } catch (e: Throwable) { encoder.close(); throw e }

    override fun recognize(image: Bitmap): String {
        val square = Bitmap.createBitmap(side,side,Bitmap.Config.ARGB_8888)
        val pixels = IntArray(side*side)
        try {
            val scale = side.toFloat()/max(image.width,image.height)
            val x = (side-image.width*scale)/2
            val y = (side-image.height*scale)/2
            Canvas(square).apply {
                drawColor(Color.WHITE)
                drawBitmap(image,null,RectF(x,y,side-x,side-y),Paint(Paint.FILTER_BITMAP_FLAG))
            }
            square.getPixels(pixels,0,side,0,0,side,side)
        } finally { square.recycle() }
        val input = FloatArray(pixels.size*3)
        for (channel in 0..2) {
            val mean = processor.getJSONArray("image_mean").getDouble(channel).toFloat()
            val std = processor.getJSONArray("image_std").getDouble(channel).toFloat()
            for (i in pixels.indices) {
                val component = (pixels[i] shr (16-channel*8)) and 255
                input[channel*pixels.size+i] = (component/255f-mean)/std
            }
        }
        val shape = longArrayOf(1,3,side.toLong(),side.toLong())
        OnnxTensor.createTensor(env,FloatBuffer.wrap(input),shape).use { tensor ->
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
            val shape = longArrayOf(1,ids.size.toLong())
            val next = OnnxTensor.createTensor(env,LongBuffer.wrap(ids.toLongArray()),shape).use { prefix ->
                decoder.run(mapOf("input_ids" to prefix,"encoder_hidden_states" to hidden),setOf("logits")).use { output ->
                    val logits = output[0] as OnnxTensor
                    val scores = logits.floatBuffer
                    val size = logits.info.shape.last().toInt()
                    val offset = scores.limit()-size
                    var best = 0
                    for (i in 1 until size) if (scores[offset+i] > scores[offset+best]) best = i
                    best.toLong()
                }
            }
            if (next == end) return result.toString().replace('▁',' ').trim()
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

class RecognitionEngines(private val context: Context) : AutoCloseable {
    private var handwriting: HandwritingEngine? = null
    private var printed: PrintedOcrEngine? = null
    private var current: Bitmap? = null
    private var path: String? = null

    fun recognize(call: MethodCall): Any {
        val file = call.argument<String>("path")!!
        val action = call.argument<String>("action")!!
        if (file != path || action == "detect") {
            current?.recycle()
            current = null
            path = null
            val options = BitmapFactory.Options().apply { inMutable = true }
            current = requireNotNull(BitmapFactory.decodeFile(file,options))
            path = file
        }
        val image = checkNotNull(current)
        fun rect(coords: List<Double>): Rect {
            val r = Rect(coords[0].toInt(),coords[1].toInt(),coords[2].roundToInt(),coords[3].roundToInt())
            require(r.intersect(0,0,image.width,image.height))
            return r
        }
        val white = Paint().apply { color = Color.WHITE }
        val canvas = Canvas(image)
        for (area in call.argument<List<List<Double>>>("ignore").orEmpty()) canvas.drawRect(rect(area),white)
        if (action == "line") {
            val box = rect(call.argument<List<Double>>("box")!!)
            val engine = handwriting ?: HandwritingEngine(context).also { handwriting = it }
            val crop = Bitmap.createBitmap(image,box.left,box.top,box.width(),box.height())
            try { return engine.recognize(crop) }
            finally { if (crop !== image) crop.recycle() }
        }
        val areas = call.argument<List<List<Double>>>("areas").orEmpty().map { rect(it) }
        if (action == "detect") return areas.flatMap { lines(image,it) }
        // Discard the masked copy before running HTR on the same page.
        try {
            for (box in areas) canvas.drawRect(box,white)
            val engine = printed ?: PrintedOcrEngine().also { printed = it }
            return engine.recognize(image)
        } finally {
            image.recycle()
            path = null
            current = null
        }
    }

    private fun lines(image: Bitmap, area: Rect): List<List<Int>> {
        return LineDetector(area.width(), area.height()).detect { y, row ->
            image.getPixels(row, 0, row.size, area.left, area.top + y, row.size, 1)
        }.map { box ->
            listOf(area.left + box.left, area.top + box.top, area.left + box.right, area.top + box.bottom)
        }
    }

    override fun close() {
        current?.recycle()
        current = null
        path = null
        printed?.close()
        printed = null
        handwriting?.close()
        handwriting = null
    }
}
