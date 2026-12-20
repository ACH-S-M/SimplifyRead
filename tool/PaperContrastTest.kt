package com.example.readlyynes

import java.awt.Color
import java.awt.Font
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.random.Random

private const val WIDTH = 1000
private const val HEIGHT = 420

private fun sample(): BufferedImage {
    val page = BufferedImage(WIDTH, HEIGHT, BufferedImage.TYPE_BYTE_GRAY)
    val graphics = page.createGraphics()
    graphics.color = Color.WHITE
    graphics.fillRect(0, 0, WIDTH, HEIGHT)
    graphics.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON)
    graphics.color = Color.BLACK
    graphics.font = Font("SansSerif", Font.BOLD, 58)
    graphics.drawString("BACA 2026   MERAPI17", 32, 90)
    graphics.font = Font("Serif", Font.PLAIN, 40)
    graphics.drawString("Rute 19    Jaringan dan subnet", 66, 204)
    graphics.drawLine(8, 310, WIDTH - 8, 310)
    graphics.dispose()
    return page
}

private fun process(pixels: IntArray, width: Int): IntArray {
    val output = IntArray(pixels.size)
    PaperContrast(width, pixels.size / width).binarize(pixels, output, 15, emptyList()) { false }
    return output
}

fun main() {
    val sample = sample()
    val mask = IntArray(WIDTH * HEIGHT) { sample.raster.getSample(it % WIDTH, it / WIDTH, 0) }
    val patterns = listOf("even", "gradient", "hard edge", "soft shadow")
    for (pattern in patterns) {
        val noise = Random(17)
        val pixels = IntArray(mask.size) { i ->
            val x = i % WIDTH
            val y = i / WIDTH
            val paper = when (pattern) {
                "even" -> 239
                "gradient" -> 68 + 175 * x / WIDTH
                "hard edge" -> if (x < 280 + y) 84 else 245
                else -> 75 + (abs(x - y / 2 - 260) - 100).coerceIn(0, 170)
            }
            // The one-pixel line is lighter than the printed text.
            val density = if (y == 310) .32 else .85
            val level = (paper * (1 - density * (255 - mask[i]) / 255)).roundToInt()
            val gray = (level + noise.nextInt(-4, 5)).coerceIn(0, 255)
            -0x1000000 or (gray * 0x010101)
        }
        val binary = process(pixels, WIDTH)
        var paperCount = 0
        var oldFalseInk = 0
        var falseInk = 0
        var lostInk = 0
        var inkCount = 0
        var thinLost = 0
        for (i in mask.indices) {
            check(binary[i] == Color.BLACK.rgb || binary[i] == Color.WHITE.rgb)
            if (mask[i] == 255) {
                paperCount++
                if ((pixels[i] and 255) < 155) oldFalseInk++
                if (binary[i] == Color.BLACK.rgb) falseInk++
            } else if (mask[i] < 32) {
                inkCount++
                if (binary[i] == Color.WHITE.rgb) lostInk++
                if (i / WIDTH == 310 && binary[i] == Color.WHITE.rgb) thinLost++
            }
        }
        println("$pattern: false black $oldFalseInk -> $falseInk / $paperCount, " +
            "missed ink $lostInk / $inkCount, thin lost $thinLost")
        check(falseInk < paperCount / 200)
        check(lostInk < inkCount / 100 && thinLost < WIDTH / 100)
    }
    for (width in listOf(1, 5, 120)) {
        val blank = IntArray(120) { 0xff555555.toInt() }
        check(process(blank, width).all { it == Color.WHITE.rgb })
    }
}
