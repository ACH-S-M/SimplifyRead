package com.example.readlyynes

import android.graphics.*
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.util.zip.DeflaterOutputStream
import kotlin.math.*

class PageProcessor(
    private val draft: File,
    private val debugEnabled: Boolean = false
) {
    private fun decode(file: File, limit: Int): Bitmap {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, options)
        require(options.outMimeType in listOf("image/jpeg", "image/png"))
        require(options.outWidth in 1..30000 && options.outHeight in 1..30000)
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        val longest = max(options.outWidth, options.outHeight)
        while (longest / options.inSampleSize >= limit * 2 ||
            options.outWidth.toLong() * options.outHeight / options.inSampleSize / options.inSampleSize > 13000000
        ) {
            options.inSampleSize *= 2
        }
        val bitmap = requireNotNull(BitmapFactory.decodeFile(file.path, options))
        val exif = ExifInterface(file)
        val matrix = Matrix()
        if (exif.isFlipped) matrix.postScale(-1f, 1f)
        matrix.postRotate(exif.rotationDegrees.toFloat())
        val upright = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (upright !== bitmap) bitmap.recycle()
        return upright
    }

    private fun save(bitmap: Bitmap, prefix: String, quality: Int, lossless: Boolean = false): File {
        val format = if (lossless) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
        val file = File.createTempFile(prefix, if (lossless) ".png" else ".jpg", draft)
        try {
            file.outputStream().use { check(bitmap.compress(format, quality, it)) }
            return file
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
    }

    // Compress raw PDF samples, never a PNG/JPEG container.
    private fun saveSamples(pixels: IntArray, w: Int, h: Int, binary: Boolean, cancelled: () -> Boolean): File {
        val file = File.createTempFile("rgb", ".zlib", draft)
        try {
            DeflaterOutputStream(file.outputStream().buffered()).use { out ->
                val row = ByteArray(if (binary) (w + 7) / 8 else w * 3)
                for (y in 0 until h) {
                    if (cancelled()) throw InterruptedException("cancelled")
                    if (binary) {
                        PaperContrast.packRow(pixels, y * w, w, row)
                    } else for (x in 0 until w) {
                        val pixel = pixels[y * w + x]
                        row[3*x] = (pixel ushr 16).toByte()
                        row[3*x+1] = (pixel ushr 8).toByte()
                        row[3*x+2] = pixel.toByte()
                    }
                    out.write(row)
                }
            }
            return file
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
    }

    private fun checkedJpeg(
        bitmap: Bitmap, original: IntArray, quality: Int, cancelled: () -> Boolean
    ): File? {
        val w = bitmap.width
        val h = bitmap.height
        for (q in listOf(quality, 98).distinct()) {
            if (cancelled()) throw InterruptedException("cancelled")
            val file = save(bitmap, "page", q)
            var keep = false
            try {
                val decoded = BitmapFactory.decodeFile(file.path) ?: continue
                val checkPixels = try {
                    if (decoded.width != w || decoded.height != h) continue
                    IntArray(w*h).also { decoded.getPixels(it, 0, w, 0, 0, w, h) }
                } finally {
                    decoded.recycle()
                }
                if (StrokeGuard.damagedLines(w, h, original, checkPixels, cancelled).isEmpty()) {
                    keep = true
                    return file
                }
            } finally {
                if (!keep) file.delete()
            }
        }
        return null
    }

    private fun deleteDraftFile(path: String?, keep: Set<String>) {
        if (path.isNullOrEmpty() || path in keep) return
        val file = File(path)
        if (file.canonicalFile.parentFile == draft.canonicalFile && file.exists()) {
            file.delete()
        }
    }

    fun inspect(file: File, cancelled: () -> Boolean = { false }): Map<String, Any> {
        val preview = decode(file, 720)
        try {
            if (cancelled()) throw InterruptedException("cancelled")
            val pixels = IntArray(preview.width * preview.height)
            preview.getPixels(pixels, 0, preview.width, 0, 0, preview.width, preview.height)
            val boundary = PageBoundaryDetector.detect(preview.width, preview.height, pixels, cancelled)
            val previewFile = save(preview, "preview", 88)
            var debugPolyPath = ""
            if (debugEnabled) {
                debugPolyPath = renderDebugPolygon(preview, boundary).path
            }
            return mapOf(
                "source" to file.path,
                "preview" to previewFile.path,
                "width" to preview.width,
                "height" to preview.height,
                "corners" to boundary.corners,
                "ambiguous" to boundary.ambiguous,
                "boundaryHint" to (boundary.message ?: ""),
                "debugPolygon" to debugPolyPath
            )
        } finally {
            preview.recycle()
        }
    }

    fun process(call: MethodCall, cancelled: () -> Boolean = { false }): Map<String, Any> {
        val limit = call.argument<Int>("edge")!!
        val jpeg = call.argument<Int>("jpeg")!!
        val binary = call.argument<Boolean>("binary") != false
        val shadowMode = ShadowMode.fromCode(call.argument<Int>("shadowMode"))
        val reuseWorking = call.argument<Boolean>("reuseWorking") == true
        val existingWorkingPath = call.argument<String>("workingSource")
        val oldRaster = call.argument<String>("oldRaster")
        val oldRgb = call.argument<String>("oldRgb")
        val previewOnly = call.argument<Boolean>("previewOnly") == true
        val manual = call.argument<List<List<Double>>>("locked").orEmpty()
        val oldWorking = call.argument<String>("oldWorking")
        val pageId = call.argument<String>("pageId") ?: ""
        val revision = call.argument<Int>("revision") ?: 0

        var workingBitmap: Bitmap? = null
        var workingFile: File? = null

        try {
            if (cancelled()) throw InterruptedException("cancelled")

            // Reuse existing perspective-corrected working source when only shadowMode/filter changed.
            if (reuseWorking && !existingWorkingPath.isNullOrEmpty() && File(existingWorkingPath).exists()) {
                val decoded = BitmapFactory.decodeFile(existingWorkingPath)
                if (decoded != null) {
                    val maxSide = max(decoded.width, decoded.height)
                    if (maxSide <= limit + 4) {
                        workingBitmap = decoded
                        workingFile = File(existingWorkingPath)
                    } else {
                        decoded.recycle()
                    }
                }
            }

            if (workingBitmap == null) {
                val source = decode(File(call.argument<String>("source")!!), limit)
                try {
                    if (cancelled()) throw InterruptedException("cancelled")
                    val points = call.argument<List<Double>>("corners")!!
                    val src = FloatArray(8) {
                        (points[it] * (if (it % 2 == 0) source.width else source.height)).toFloat()
                    }
                    fun length(i: Int, j: Int) = hypot(src[i] - src[j], src[i + 1] - src[j + 1])
                    val width = max(length(0, 2), length(4, 6))
                    val height = max(length(2, 4), length(6, 0))
                    val scale = min(1f, limit / max(width, height))
                    val w = (width * scale).roundToInt()
                    val h = (height * scale).roundToInt()
                    require(w > 0 && h > 0)
                    val turns = call.argument<Int>("turns") ?: 0
                    val warped = if (turns % 2 == 0) {
                        Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    } else {
                        Bitmap.createBitmap(h, w, Bitmap.Config.ARGB_8888)
                    }
                    try {
                        val x = warped.width.toFloat()
                        val y = warped.height.toFloat()
                        val corners = floatArrayOf(0f, 0f, x, 0f, x, y, 0f, y)
                        val dst = FloatArray(8) { corners[(it + 2 * turns) % 8] }
                        val matrix = Matrix()
                        require(matrix.setPolyToPoly(src, 0, dst, 0, 4))
                        Canvas(warped).apply {
                            drawColor(Color.WHITE)
                            drawBitmap(source, matrix, Paint(Paint.FILTER_BITMAP_FLAG))
                        }
                        workingBitmap = warped
                        workingFile = save(warped, "work", 100, lossless = true)
                    } catch (e: Throwable) {
                        warped.recycle()
                        throw e
                    }
                } finally {
                    source.recycle()
                }
            }

            if (cancelled()) throw InterruptedException("cancelled")
            val work = checkNotNull(workingBitmap)
            val w = work.width
            val h = work.height
            val srcPixels = IntArray(w * h)
            work.getPixels(srcPixels, 0, w, 0, 0, w, h)
            // Release workingBitmap promptly after copying pixels into flat IntArray.
            work.recycle()
            workingBitmap = null

            val outKind = if (binary) OutputKind.PDF_BW else OutputKind.PDF_COLOR

            val locked = StrokeGuard.normalizedRegions(manual, w, h)
            val outPixels = IntArray(w * h)
            val result = ShadowCorrector.process(
                width = w,
                height = h,
                sourcePixels = srcPixels,
                destPixels = outPixels,
                mode = shadowMode,
                outputKind = outKind,
                locked = locked,
                cancelled = cancelled
            )

            if (cancelled()) throw InterruptedException("cancelled")

            val outBitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val pdfFile: File
            var rgbFile: File? = null
            try {
                outBitmap.setPixels(outPixels, 0, w, 0, 0, w, h)
                // Do not let lossy encoding alter a manually locked region.
                val checked = if (binary || previewOnly || locked.isNotEmpty() || result.fallbackApplied) null
                    else checkedJpeg(outBitmap, outPixels, jpeg, cancelled)
                pdfFile = checked ?: save(outBitmap, "page", 100, lossless = true)
                if (!previewOnly && checked == null) rgbFile = saveSamples(outPixels, w, h, binary, cancelled)
            } finally {
                outBitmap.recycle()
            }

            // Debug layers strictly gated behind debugEnabled (never created in release builds!).
            var debugBgPath = ""
            var debugShadowPath = ""
            var debugOcrPath = ""
            if (debugEnabled) {
                debugBgPath = renderFieldDebug(result.field.gridW, result.field.gridH, result.field.bgLinear, "dbg_bg").path
                debugShadowPath = renderShadowMapDebug(result.field.gridW, result.field.gridH, result.field.shadowMap, "dbg_sh").path
                // The lossless preview itself is the OCR input.
                if (binary) debugOcrPath = pdfFile.path
            }

            val keep = setOf(pdfFile.path, workingFile!!.path)
            if (cancelled()) throw InterruptedException("cancelled")
            deleteDraftFile(oldRgb, keep)
            deleteDraftFile(oldRaster, keep)
            if (oldWorking != workingFile.path) deleteDraftFile(oldWorking, keep)

            return mapOf(
                "path" to pdfFile.path,
                "rgb" to (rgbFile?.path ?: ""),
                "binary" to binary,
                "workingSource" to workingFile.path,
                "w" to w,
                "h" to h,
                "appliedShadowMode" to result.appliedMode.code,
                "fallbackApplied" to result.fallbackApplied,
                "riskRegions" to result.riskRegions.map { r ->
                    mapOf(
                        "box" to listOf(r.left, r.top, r.right, r.bottom),
                        "reason" to r.reason
                    )
                },
                "debugBackground" to debugBgPath,
                "debugShadowMap" to debugShadowPath,
                "debugOcrInput" to debugOcrPath,
                "pageId" to pageId,
                "revision" to revision
            )
        } finally {
            workingBitmap?.let { if (!it.isRecycled) it.recycle() }
        }
    }

    private fun renderDebugPolygon(preview: Bitmap, boundary: BoundaryResult): File {
        val copy = preview.copy(Bitmap.Config.ARGB_8888, true)
        try {
            val canvas = Canvas(copy)
            val w = copy.width.toFloat()
            val h = copy.height.toFloat()
            val altPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = 2f
                color = Color.argb(170, 255, 160, 0)
            }
            for (cand in boundary.candidates.drop(1).take(3)) {
                drawQuad(canvas, cand.corners, w, h, altPaint)
            }
            val mainPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = 4f
                color = if (boundary.ambiguous) Color.RED else Color.rgb(0, 180, 140)
            }
            drawQuad(canvas, boundary.corners, w, h, mainPaint)
            return save(copy, "dbg_poly", 82)
        } finally {
            copy.recycle()
        }
    }

    private fun drawQuad(canvas: Canvas, c: List<Double>, w: Float, h: Float, paint: Paint) {
        if (c.size != 8) return
        val path = Path().apply {
            moveTo((c[0] * w).toFloat(), (c[1] * h).toFloat())
            lineTo((c[2] * w).toFloat(), (c[3] * h).toFloat())
            lineTo((c[4] * w).toFloat(), (c[5] * h).toFloat())
            lineTo((c[6] * w).toFloat(), (c[7] * h).toFloat())
            close()
        }
        canvas.drawPath(path, paint)
    }

    private fun renderFieldDebug(gw: Int, gh: Int, values: FloatArray, prefix: String): File {
        val bmp = Bitmap.createBitmap(gw, gh, Bitmap.Config.ARGB_8888)
        try {
            val px = IntArray(gw * gh) { i ->
                val g = ShadowCorrector.toSrgb(values[i])
                -0x1000000 or (g * 0x010101)
            }
            bmp.setPixels(px, 0, gw, 0, 0, gw, gh)
            return save(bmp, prefix, 85)
        } finally {
            bmp.recycle()
        }
    }

    private fun renderShadowMapDebug(gw: Int, gh: Int, map: FloatArray, prefix: String): File {
        val bmp = Bitmap.createBitmap(gw, gh, Bitmap.Config.ARGB_8888)
        try {
            val px = IntArray(gw * gh) { i ->
                val v = (map[i].coerceIn(0f, 1f) * 255f).roundToInt()
                // Visualizes shadow intensity clearly: cool pale = bright, deep blue/amber = shadow.
                val r = (240 - (v * 0.7f)).roundToInt().coerceIn(0, 255)
                val g = (245 - (v * 0.85f)).roundToInt().coerceIn(0, 255)
                val b = (250 - (v * 0.25f)).roundToInt().coerceIn(0, 255)
                -0x1000000 or (r shl 16) or (g shl 8) or b
            }
            bmp.setPixels(px, 0, gw, 0, 0, gw, gh)
            return save(bmp, prefix, 85)
        } finally {
            bmp.recycle()
        }
    }
}
