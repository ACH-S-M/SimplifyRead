package com.example.readlyynes

import android.graphics.*
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import java.io.File
import kotlin.math.*

class PageProcessor(private val draft: File) {
    private fun decode(file: File, limit: Int): Bitmap {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, options)
        require(options.outMimeType in listOf("image/jpeg", "image/png"))
        require(options.outWidth in 1..30000 && options.outHeight in 1..30000)
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        val longest = max(options.outWidth, options.outHeight)
        while (longest / options.inSampleSize >= limit * 2 ||
            options.outWidth.toLong()*options.outHeight / options.inSampleSize / options.inSampleSize > 13000000)
            options.inSampleSize *= 2
        val bitmap = requireNotNull(BitmapFactory.decodeFile(file.path, options))
        val exif = ExifInterface(file)
        val matrix = Matrix()
        if (exif.isFlipped) matrix.postScale(-1f, 1f)
        matrix.postRotate(exif.rotationDegrees.toFloat())
        val upright = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (upright !== bitmap) bitmap.recycle()
        return upright
    }

    private fun save(bitmap: Bitmap, quality: Int): File {
        val file = File.createTempFile("page", ".jpg", draft)
        try {
            file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it)) }
            return file
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
    }

    fun inspect(file: File): Map<String, Any> {
        val preview = decode(file, 720)
        try {
            return mapOf("source" to file.path, "preview" to save(preview, 88).path,
                "width" to preview.width, "height" to preview.height, "corners" to corners(preview))
        } finally { preview.recycle() }
    }

    // Use extremes of light paper against a darker background. Fall back to full frame.
    private fun corners(image: Bitmap): List<Double> {
        val full = listOf(0.0,0.0,1.0,0.0,1.0,1.0,0.0,1.0)
        val scores = DoubleArray(4) { Double.NEGATIVE_INFINITY }
        val points = full.toMutableList()
        for (y in 0 until image.height step 4) for (x in 0 until image.width step 4) {
            val color = image.getPixel(x,y)
            if (minOf(Color.red(color),Color.blue(color),Color.green(color)) < 170) continue
            val a = x.toDouble()/image.width
            val b = y.toDouble()/image.height
            doubleArrayOf(-a-b,a-b,a+b,b-a).forEachIndexed { i, score ->
                if (score > scores[i]) {
                    scores[i] = score
                    points[2*i] = a
                    points[2*i+1] = b
                }
            }
        }
        if (scores.any { !it.isFinite() } || scores.sum() < 2.5) return full
        return points.map { if (it < .03) 0.0 else if (it > .97) 1.0 else it }
    }

    fun process(call: MethodCall): Map<String, Any> {
        val limit = call.argument<Int>("edge")!!
        val source = decode(File(call.argument<String>("source")!!), limit)
        try {
            val points = call.argument<List<Double>>("corners")!!
            val src = FloatArray(8) { (points[it] * (if (it%2==0) source.width else source.height)).toFloat() }
            fun length(i: Int, j: Int) = hypot(src[i]-src[j],src[i+1]-src[j+1])
            val width = max(length(0,2),length(4,6))
            val height = max(length(2,4),length(6,0))
            val scale = min(1f, limit / max(width,height))
            val w = (width*scale).roundToInt()
            val h = (height*scale).roundToInt()
            require(w > 0 && h > 0)
            val turns = call.argument<Int>("turns")!!
            val output = if (turns%2 == 0) Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888)
                else Bitmap.createBitmap(h,w,Bitmap.Config.ARGB_8888)
            try {
                val x = output.width.toFloat()
                val y = output.height.toFloat()
                val corners = floatArrayOf(0f,0f,x,0f,x,y,0f,y)
                val dst = FloatArray(8) { corners[(it+2*turns)%8] }
                val matrix = Matrix()
                require(matrix.setPolyToPoly(src,0,dst,0,4))
                val filter = call.argument<Int>("filter")!!
                val paint = Paint(Paint.FILTER_BITMAP_FLAG)
                if (filter != 0) paint.colorFilter = ColorMatrixColorFilter(ColorMatrix().apply { setSaturation(0f) })
                Canvas(output).apply {
                    drawColor(Color.WHITE)
                    drawBitmap(source,matrix,paint)
                }
                if (filter == 2) {
                    val row = IntArray(output.width)
                    for (i in 0 until output.height) {
                        output.getPixels(row,0,row.size,0,i,row.size,1)
                        for (j in row.indices) row[j] = if (Color.red(row[j]) < 155) Color.BLACK else Color.WHITE
                        output.setPixels(row,0,row.size,0,i,row.size,1)
                    }
                }
                return mapOf("path" to save(output,call.argument<Int>("jpeg")!!).path,
                    "w" to output.width, "h" to output.height)
            } finally { output.recycle() }
        } finally { source.recycle() }
    }
}
