package com.example.readlyynes

import kotlin.math.max
import kotlin.math.min

/** Estimate paper brightness by closing dark strokes, then compare ink to the local paper. */
internal class PaperContrast(private val width: Int, private val height: Int) {
    private val longest = max(width, height)
    private val radius = (longest / 90).coerceIn(10, 36)
    private val background = ByteArray(width * height)
    private val positions = IntArray(longest)
    private val levels = IntArray(longest)

    // Fill narrow strokes in a copy to estimate the local paper. The paired
    // min pass keeps a sharp shadow boundary from becoming a black stripe.
    fun binarize(
        src: IntArray, dst: IntArray, thresholdPercent: Int,
        locked: List<RiskBox>, cancelled: () -> Boolean
    ): List<RiskBox> {
        for (y in 0 until height) {
            if (cancelled()) throw InterruptedException("cancelled")
            val start = y * width
            for (i in start until start + width) background[i] = luminance(src[i]).toByte()
        }
        for (dilate in listOf(true, false)) {
            for (y in 0 until height) {
                if (cancelled()) throw InterruptedException("cancelled")
                sweep(y * width, 1, width, dilate)
            }
            for (x in 0 until width) {
                if (cancelled()) throw InterruptedException("cancelled")
                sweep(x, width, height, dilate)
            }
        }

        val manual = BooleanArray(width)
        val recovered = mutableListOf<RiskBox>()
        for (y in 0 until height) {
            if (cancelled()) throw InterruptedException("cancelled")
            if (locked.isNotEmpty()) {
                manual.fill(false)
                for (b in locked) if (y in b.top until b.bottom) {
                    manual.fill(true, b.left.coerceIn(0, width), b.right.coerceIn(0, width))
                }
            }
            val base = y * width
            var first = width
            var last = -1
            for (x in 0 until width) {
                val i = base + x
                val paper = background[i].toInt() and 255
                val value = luminance(src[i])
                val drop = paper - value
                // Locked areas always use the same, more sensitive source
                // threshold regardless of the selected shadow intensity.
                val cut = if (manual[x]) 9 else max(11, paper * thresholdPercent / 100)
                var ink = drop >= cut
                if (!ink && !manual[x] && drop >= 9) {
                    // Recover a faint dot or hairline only when it is darker
                    // than BOTH sides. A one-way change in illumination fails.
                    for (radius in RADII) {
                        val left = luminance(src[base + max(0, x - radius)])
                        val right = luminance(src[base + min(width - 1, x + radius)])
                        val up = luminance(src[max(0, y - radius) * width + x])
                        val down = luminance(src[min(height - 1, y + radius) * width + x])
                        if (max(min(left, right), min(up, down)) - value >= 9) {
                            ink = true
                            // Antialiased edges adjoining strong ink are normal.
                            // Only flag independent pale strokes for manual review.
                            val strong = paper - cut
                            if ((x == 0 || luminance(src[i-1]) > strong) &&
                                (x + 1 == width || luminance(src[i+1]) > strong) &&
                                (y == 0 || luminance(src[i-width]) > strong) &&
                                (y + 1 == height || luminance(src[i+width]) > strong)) {
                                first = min(first, x)
                                last = x
                            }
                            break
                        }
                    }
                }
                dst[i] = if (ink) BLACK else WHITE
            }
            if (last >= first) {
                val previous = recovered.lastOrNull()
                if (previous != null && y <= previous.bottom + 2) {
                    recovered[recovered.lastIndex] = RiskBox(
                        min(previous.left, first), previous.top, max(previous.right, last + 1),
                        y + 1, "stroke_loss"
                    )
                } else recovered.add(RiskBox(first, y, last + 1, y + 1, "stroke_loss"))
            }
        }
        return recovered
    }

    companion object {
        const val BLACK = -0x1000000
        const val WHITE = -1
        private val RADII = intArrayOf(2, 5, 10)

        // PDF DeviceGray, 1 bit per sample. Each row begins on a byte boundary.
        fun packRow(pixels: IntArray, start: Int, width: Int, row: ByteArray) {
            row.fill(0)
            for (x in 0 until width) {
                val pixel = pixels[start + x]
                check(pixel == BLACK || pixel == WHITE)
                if (pixel == WHITE) {
                    val j = x ushr 3
                    row[j] = (row[j].toInt() or (128 ushr (x and 7))).toByte()
                }
            }
        }
    }

    private fun luminance(pixel: Int): Int {
        val red = (pixel ushr 16) and 255
        val green = (pixel ushr 8) and 255
        val blue = pixel and 255
        return (77 * red + 150 * green + 29 * blue) ushr 8
    }

    // A monotonic queue keeps each pass linear. Only one byte per pixel is
    // retained for the whole page, with the two line buffers reused across passes.
    private fun sweep(start: Int, stride: Int, length: Int, maximum: Boolean) {
        var head = 0
        var tail = 0
        var next = 0
        for (i in 0 until length) {
            while (head < tail && positions[head] < i - radius) head++
            while (next < length && next <= i + radius) {
                val gray = background[start + next * stride].toInt() and 255
                val value = if (maximum) gray else -gray
                while (head < tail && levels[tail - 1] <= value) tail--
                positions[tail] = next
                levels[tail] = value
                tail++
                next++
            }
            val level = if (maximum) levels[head] else -levels[head]
            background[start + i * stride] = level.toByte()
        }
    }
}
