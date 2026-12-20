package com.example.readlyynes

import java.awt.BasicStroke
import java.awt.Color
import java.awt.Font
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import kotlin.math.*
import kotlin.random.Random

private fun imagePixels(img: BufferedImage): IntArray {
    val w = img.width
    val h = img.height
    val out = IntArray(w * h)
    img.getRGB(0, 0, w, h, out, 0, w)
    return out
}

private fun makeCanvas(w: Int, h: Int, bg: Color): Pair<BufferedImage, java.awt.Graphics2D> {
    val img = BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB)
    val g = img.createGraphics()
    g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON)
    g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
    g.color = bg
    g.fillRect(0, 0, w, h)
    return img to g
}

private fun testA01InteriorPhoneShadowBoundary() {
    val w = 800
    val h = 1000
    val (img, g) = makeCanvas(w, h, Color(58, 44, 34)) // dark wooden desk
    // Paper sheet occupying normalized [0.10..0.90] x [0.08..0.92]
    val px0 = 80; val py0 = 80; val pw = 640; val ph = 840
    g.color = Color(242, 242, 240)
    g.fillRect(px0, py0, pw, ph)
    // Printed text on paper
    g.color = Color(25, 25, 25)
    g.font = Font("SansSerif", Font.BOLD, 34)
    g.drawString("Catatan Jaringan Komputer", 140, 200)
    g.drawString("subnet 10.0.0.0/24", 140, 520)
    // Phone shadow rectangle ENTIRELY inside paper (dark rectangle!)
    g.color = Color(0, 0, 0, 165)
    g.fillRect(220, 320, 360, 420)
    g.dispose()

    val result = PageBoundaryDetector.detect(w, h, imagePixels(img))
    val expected = listOf(0.10, 0.08, 0.90, 0.08, 0.90, 0.92, 0.10, 0.92)
    val shadowBox = listOf(220.0 / w, 320.0 / h, 580.0 / w, 320.0 / h, 580.0 / w, 740.0 / h, 220.0 / w, 740.0 / h)
    val pageIoU = PageBoundaryDetector.quadIoU(result.corners, expected)
    val shadowIoU = PageBoundaryDetector.quadIoU(result.corners, shadowBox)
    val area = PageBoundaryDetector.polygonArea(result.corners)

    println("A01: pageIoU=${"%.3f".format(pageIoU)}, shadowIoU=${"%.3f".format(shadowIoU)}, area=${"%.3f".format(area)}, ambiguous=${result.ambiguous}")
    check(shadowIoU < 0.65) { "A01 FAILED: auto-cropped onto dark phone shadow! corners=${result.corners}" }
    check(pageIoU >= 0.90 || (result.ambiguous && area >= 0.65)) {
        "A01 FAILED: neither matched full sheet nor requested confirmation with wider frame: corners=${result.corners}"
    }
}

private fun testA02OutsideHandShadowAndDeskText() {
    val w = 900
    val h = 900
    val (img, g) = makeCanvas(w, h, Color(96, 82, 68)) // desk
    // Printed text on desk outside paper!
    g.color = Color(20, 20, 20)
    g.font = Font("SansSerif", Font.BOLD, 36)
    g.drawString("LUAR42 MEJA", 40, 845)
    // Hand shadow cast outside document on desk
    g.color = Color(28, 24, 20)
    g.fillOval(580, 740, 260, 150)
    // Document page [0.12..0.88] x [0.08..0.76]
    g.color = Color(244, 244, 242)
    g.fillRect(108, 72, 684, 612)
    g.color = Color(22, 22, 22)
    g.drawString("ISI DOKUMEN 2026", 180, 260)
    g.dispose()

    val result = PageBoundaryDetector.detect(w, h, imagePixels(img))
    val expected = listOf(108.0 / w, 72.0 / h, 792.0 / w, 72.0 / h, 792.0 / w, 684.0 / h, 108.0 / w, 684.0 / h)
    val iou = PageBoundaryDetector.quadIoU(result.corners, expected)
    // Verify bottom edge stays above desk text y=810..850 (0.90)
    val maxY = max(result.corners[5], result.corners[7])
    println("A02: pageIoU=${"%.3f".format(iou)}, bottomY=${"%.3f".format(maxY)}, ambiguous=${result.ambiguous}")
    check(iou >= 0.93) { "A02 FAILED: page boundary IoU too low ($iou), corners=${result.corners}" }
    check(maxY < 0.85) { "A02 FAILED: desk text at y=0.90 leaked into crop (maxY=$maxY)" }
}

private fun testA03BlankPaperSharpShadowsAndFalseCharGuard() {
    val w = 800
    val h = 600
    val patterns = listOf("vertical_sharp", "diagonal_sharp", "phone_corner_concave")
    for (pattern in patterns) {
        val noise = Random(42)
        val src = IntArray(w * h) { i ->
            val x = i % w
            val y = i / w
            val shaded = when (pattern) {
                "vertical_sharp" -> x < 400
                "diagonal_sharp" -> x < 200 + y
                else -> x in 220..580 && y in 160..460
            }
            val base = if (shaded) 82 else 244
            val v = (base + noise.nextInt(-3, 4)).coerceIn(0, 255)
            -0x1000000 or (v * 0x010101)
        }
        val field = ShadowCorrector.estimateField(w, h, src)
        for (mode in ShadowMode.entries) {
            val ocrOut = IntArray(w * h)
            ShadowCorrector.process(w, h, src, ocrOut, mode, OutputKind.OCR_PRINTED, precomputedField = field)
            var darkBlobs = 0
            for (p in ocrOut) {
                if ((p and 255) < 165) darkBlobs++
            }
            val frac = darkBlobs.toDouble() / ocrOut.size
            check(frac < 0.003) { "A03 FAILED ($pattern / $mode): false dark halo pixels=${"%.4f".format(frac)}" }

            // LineDetector must detect ZERO lines on blank shadowed paper!
            val lines = LineDetector(w, h).detectAdaptive(
                read = { y, row -> System.arraycopy(src, y * w, row, 0, w) },
                areaLeft = 0,
                areaTop = 0,
                pageWidth = w,
                pageHeight = h,
                field = field
            )
            check(lines.isEmpty()) { "A03 FAILED ($pattern / $mode): LineDetector emitted ${lines.size} false lines" }

            // Hallucinated OCR boxes along the sharp shadow edge MUST be dropped by OcrQualityGuard!
            val fakeNormal = listOf(
                WordDetection("|", 390, 120, 412, 220),
                WordDetection("I", 392, 260, 410, 310),
                WordDetection("l/", 215, 200, 238, 250)
            )
            val filtered = OcrQualityGuard.reconcile(fakeNormal, emptyList(), w, h, src, field, emptyList())
            check(filtered.isEmpty()) { "A03 FAILED ($pattern / $mode): fake shadow-edge glyphs survived: $filtered" }
        }
        println("A03 ($pattern): 0 false lines, 0 surviving fake glyphs, clean background")
    }
}

private fun testA04SubnetShadowCrossingAndConflictFlag() {
    val w = 1000
    val h = 360
    val (img, g) = makeCanvas(w, h, Color(244, 244, 242))
    g.color = Color(24, 24, 24)
    g.font = Font("SansSerif", Font.BOLD, 56)
    g.drawString("subnet 10.0.0.0/24", 80, 180)
    g.dispose()

    val cleanPx = imagePixels(img)
    // Apply phone shadow cutting across "10.0.0.0/24" (x >= 340) and extending into empty right & bottom margins!
    val noise = Random(7)
    val shadowed = IntArray(w * h) { i ->
        val x = i % w
        val y = i / w
        val p = cleanPx[i]
        val lum = (p and 255) / 255.0
        val factor = if (x >= 340) 0.34 else 1.0
        val v = (lum * factor * 255.0 + noise.nextInt(-2, 3)).roundToInt().coerceIn(0, 255)
        -0x1000000 or (v * 0x010101)
    }

    val field = ShadowCorrector.estimateField(w, h, shadowed)
    val corrected = IntArray(w * h)
    ShadowCorrector.process(w, h, shadowed, corrected, ShadowMode.AUTO, OutputKind.OCR_PRINTED, precomputedField = field)

    // Check ink pixels of "10.0.0.0/24" inside the shadow (x in 340..660, y in 125..195) stayed dark & readable!
    var inkTotal = 0
    var inkPreserved = 0
    var marginTotal = 0
    var marginFalseDark = 0
    for (y in 0 until h) {
        for (x in 0 until w) {
            val idx = y * w + x
            val origInk = (cleanPx[idx] and 255) < 80
            val outGray = corrected[idx] and 255
            if (origInk && x >= 340) {
                inkTotal++
                if (outGray < 150) inkPreserved++
            }
            // Empty shadowed margin on right & bottom
            if (x > 740 || y > 240) {
                marginTotal++
                if (outGray < 185) marginFalseDark++
            }
        }
    }
    val inkRet = inkPreserved.toDouble() / max(1, inkTotal)
    val marginErr = marginFalseDark.toDouble() / max(1, marginTotal)
    println("A04: shaded ink preserved=${"%.2f%%".format(inkRet * 100)} ($inkPreserved/$inkTotal), margin false dark=${"%.4f%%".format(marginErr * 100)}")
    check(inkRet >= 0.96) { "A04 FAILED: digits/punctuation in shadow lost contrast ($inkRet)" }
    check(marginErr < 0.002) { "A04 FAILED: false dark noise in empty shadowed margin ($marginErr)" }

    // Check OcrQualityGuard: keeps real shaded word AND flags Normal vs Light conflict for review!
    val normalWords = listOf(
        WordDetection("subnet", 75, 130, 285, 190),
        WordDetection("10000/24", 300, 130, 665, 190), // missing dots in Normal
        WordDetection("|", 336, 250, 348, 340) // false vertical line in blank margin!
    )
    val lightWords = listOf(
        WordDetection("subnet", 75, 130, 285, 190),
        WordDetection("10.0.0.0/24", 300, 130, 665, 190) // preserved dots in Light
    )
    val reconciled = OcrQualityGuard.reconcile(normalWords, lightWords, w, h, shadowed, field, emptyList())
    println("A04 reconciled: ${reconciled.map { "${it.text}(review=${it.needsReview})" }}")
    check(reconciled.size == 2) { "A04 FAILED: expected 2 real words (margin '|' dropped), got $reconciled" }
    val ipWord = reconciled.first { it.text.contains("24") }
    check(ipWord.needsReview) { "A04 FAILED: conflicting punctuation/digits must be flagged needsReview" }
    check(ipWord.text == "10.0.0.0/24") { "A04 FAILED: expected punctuation-preserving candidate, got ${ipWord.text}" }
}

private fun testA05ThinPencilAcrossShadow() {
    val w = 900
    val h = 320
    val (img, g) = makeCanvas(w, h, Color(244, 244, 242))
    // Thin low-contrast pencil strokes (~2px wide, light graphite gray ~148 on 244 paper)
    // spanning BOTH bright (x < 380) and shaded (x > 430) halves!
    g.color = Color(148, 148, 148)
    g.stroke = BasicStroke(2.2f)
    g.font = Font("Serif", Font.PLAIN, 36)
    g.drawString("catatan pensil tipis melintasi bayangan 12.5/80", 60, 140)
    g.drawLine(60, 210, 820, 210)
    g.dispose()

    val cleanPx = imagePixels(img)
    // Smooth + sharp shadow crossing halfway across the pencil line
    val shadowed = IntArray(w * h) { i ->
        val x = i % w
        val p = cleanPx[i]
        val v = (p and 255) / 255.0
        val shadow = when {
            x < 380 -> 1.0
            x < 430 -> 1.0 - 0.62 * (x - 380) / 50.0
            else -> 0.38
        }
        val out = (v * shadow * 255.0).roundToInt().coerceIn(0, 255)
        -0x1000000 or (out * 0x010101)
    }

    val field = ShadowCorrector.estimateField(w, h, shadowed)
    for (kind in listOf(OutputKind.PDF_COLOR, OutputKind.HTR_BW, OutputKind.OCR_PRINTED)) {
        val out = IntArray(w * h)
        ShadowCorrector.process(w, h, shadowed, out, ShadowMode.AUTO, kind, precomputedField = field)
        var strokeTotal = 0
        var strokeVisible = 0
        for (x in 65..815) {
            val paper = out[195 * w + x] and 255
            val stroke = min(out[210 * w + x] and 255, out[209 * w + x] and 255)
            strokeTotal++
            if (paper - stroke >= 18) strokeVisible++
        }
        val visFrac = strokeVisible.toDouble() / strokeTotal
        println("A05 ($kind): thin pencil visible=${"%.2f%%".format(visFrac * 100)} ($strokeVisible/$strokeTotal)")
        check(visFrac >= 0.98) { "A05 FAILED ($kind): thin pencil retention $visFrac < 98%" }
    }

    // HTR LineDetector must receive the ENTIRE line across both bright and shaded halves!
    val lines = LineDetector(w, h).detectAdaptive(
        read = { y, row -> System.arraycopy(shadowed, y * w, row, 0, w) },
        areaLeft = 0,
        areaTop = 0,
        pageWidth = w,
        pageHeight = h,
        field = field
    )
    println("A05 LineDetector boxes: $lines")
    check(lines.any { it.left <= 90 && it.right >= 700 }) { "A05 FAILED: pencil line truncated across shadow: $lines" }
}

private fun testA06DarkHeaderLogoAndBlueStamp() {
    val w = 800
    val h = 600
    val (img, g) = makeCanvas(w, h, Color(244, 244, 242))
    // Dark navy table header with white text
    g.color = Color(24, 52, 84)
    g.fillRect(60, 60, 680, 72)
    g.color = Color.WHITE
    g.font = Font("SansSerif", Font.BOLD, 32)
    g.drawString("NO   ITEM   JUMLAH", 90, 108)
    // Table rows
    g.color = Color(30, 30, 30)
    g.drawRect(60, 60, 680, 220)
    g.drawString("1    Kertas   100", 90, 185)
    // Yellow highlighter over text
    g.color = Color(255, 242, 110)
    g.fillRect(85, 220, 260, 42)
    g.color = Color(25, 25, 25)
    g.drawString("PENTING", 95, 252)
    // Blue stamp
    g.color = Color(25, 78, 195)
    g.stroke = BasicStroke(6f)
    g.drawOval(500, 340, 150, 150)
    g.fillOval(545, 385, 60, 60)
    g.dispose()

    val cleanPx = imagePixels(img)
    // Cast a mild shadow over the right half of the page
    val shadowed = IntArray(w * h) { i ->
        val x = i % w
        val p = cleanPx[i]
        val f = if (x >= 400) 0.55 else 1.0
        val r = (((p ushr 16) and 255) * f).roundToInt().coerceIn(0, 255)
        val gr = (((p ushr 8) and 255) * f).roundToInt().coerceIn(0, 255)
        val b = ((p and 255) * f).roundToInt().coerceIn(0, 255)
        -0x1000000 or (r shl 16) or (gr shl 8) or b
    }

    val out = IntArray(w * h)
    ShadowCorrector.process(w, h, shadowed, out, ShadowMode.AUTO, OutputKind.PDF_COLOR)

    // 1) Dark header interior (avoiding white text) must NOT be whitened!
    var headerLumSum = 0.0
    var headerCnt = 0
    for (y in 68..78) {
        for (x in 100..700) {
            headerLumSum += ShadowCorrector.linearLuminance(out[y * w + x])
            headerCnt++
        }
    }
    val headerMeanLin = headerLumSum / headerCnt
    // 2) Blue stamp core must remain vividly blue (B >> R)!
    var blueDiffSum = 0.0
    var stampCnt = 0
    for (y in 395..435) {
        for (x in 555..595) {
            val p = out[y * w + x]
            val r = (p ushr 16) and 255
            val b = p and 255
            blueDiffSum += (b - r)
            stampCnt++
        }
    }
    val blueAdvantage = blueDiffSum / stampCnt
    // 3) Yellow highlighter must retain yellow warmth (R+G)/2 - B >= 40!
    var yellowSum = 0.0
    var yellowCnt = 0
    for (y in 224..230) {
        for (x in 240..330) {
            val p = out[y * w + x]
            val r = (p ushr 16) and 255
            val gr = (p ushr 8) and 255
            val b = p and 255
            yellowSum += ((r + gr) * 0.5 - b)
            yellowCnt++
        }
    }
    val yellowWarmth = yellowSum / yellowCnt

    println("A06: headerMeanLin=${"%.3f".format(headerMeanLin)}, stamp(B-R)=${"%.1f".format(blueAdvantage)}, highlighter=${"%.1f".format(yellowWarmth)}")
    check(headerMeanLin < 0.20) { "A06 FAILED: dark table header was bleached (meanLin=$headerMeanLin)" }
    check(blueAdvantage >= 55.0) { "A06 FAILED: blue stamp lost blue color (B-R=$blueAdvantage)" }
    check(yellowWarmth >= 40.0) { "A06 FAILED: yellow highlighter bleached (warmth=$yellowWarmth)" }
}

private fun testA07OccludedDarkAndGlareRiskDetection() {
    val w = 800
    val h = 1000
    val (img, g) = makeCanvas(w, h, Color(230, 230, 228))
    g.color = Color(25, 25, 25)
    g.font = Font("SansSerif", Font.PLAIN, 30)
    for (row in 1..10) {
        g.drawString("Baris catatan nomor $row tentang protokol jaringan lokal", 60, row * 85)
    }
    // 1) Pitch-black occlusion (finger/opaque object covering part of text)
    g.color = Color(8, 8, 8)
    g.fillRect(100, 200, 220, 180)
    // 2) Blown-out specular glare patch wiping out middle text
    g.color = Color(255, 255, 255)
    g.fillOval(380, 480, 220, 180)
    g.dispose()

    val src = imagePixels(img)
    val res = ShadowCorrector.process(w, h, src, IntArray(w * h), ShadowMode.AUTO, OutputKind.PDF_COLOR)
    val hasDark = res.riskRegions.any { it.reason == "dark" }
    val hasGlare = res.riskRegions.any { it.reason == "glare" }
    println("A07 riskRegions: ${res.riskRegions}")
    check(hasDark) { "A07 FAILED: pitch-black occluded region not flagged" }
    check(hasGlare) { "A07 FAILED: blown-out specular glare patch not flagged" }
}

private fun testOffModeAndBrightPhotoInvariantsAndSpeed() {
    val w = 1280
    val h = 960
    val (img, g) = makeCanvas(w, h, Color(242, 242, 240))
    g.color = Color(24, 24, 24)
    g.font = Font("SansSerif", Font.PLAIN, 36)
    for (row in 1..12) {
        g.drawString("Dokumen terang merata baris $row — 192.168.1.$row", 80, row * 70)
    }
    g.dispose()
    val bright = imagePixels(img)

    // OFF leaves color unchanged, but text recognition is always binary.
    for (kind in listOf(OutputKind.PDF_COLOR, OutputKind.OCR_PRINTED, OutputKind.HTR_BW)) {
        val out = IntArray(w * h)
        val res = ShadowCorrector.process(w, h, bright, out, ShadowMode.OFF, kind)
        check(res.appliedMode == ShadowMode.OFF)
        if (kind == OutputKind.PDF_COLOR) check(out.contentEquals(bright))
        else check(out.all { it == PaperContrast.BLACK || it == PaperContrast.WHITE })
    }

    // 2) AUTO on bright evenly lit page must leave pixels virtually unchanged!
    val autoBright = IntArray(w * h)
    ShadowCorrector.process(w, h, bright, autoBright, ShadowMode.AUTO, OutputKind.PDF_COLOR)
    var diffSum = 0L
    for (i in bright.indices) {
        diffSum += abs((bright[i] and 255) - (autoBright[i] and 255))
    }
    val meanDiff = diffSum.toDouble() / bright.size
    println("Bright photo AUTO mean pixel delta: ${"%.3f".format(meanDiff)}")
    check(meanDiff < 2.0) { "AUTO distorted bright evenly-lit page too much (meanDiff=$meanDiff)" }

    // 3) Speed check at 1280x960 shadowed image (PRD §6 target: p95 preview <= 1000 ms)
    val shadowed = IntArray(w * h) { i ->
        val x = i % w
        val p = bright[i]
        val f = if (x > 520) 0.40 else 1.0
        val v = ((p and 255) * f).roundToInt().coerceIn(0, 255)
        -0x1000000 or (v * 0x010101)
    }
    val times = mutableListOf<Long>()
    val dst = IntArray(w * h)
    repeat(5) {
        val t0 = System.nanoTime()
        ShadowCorrector.process(w, h, shadowed, dst, ShadowMode.AUTO, OutputKind.PDF_COLOR)
        times.add((System.nanoTime() - t0) / 1_000_000)
    }
    times.sort()
    println("1280x960 preview timings (ms): $times (median=${times[2]} ms, max=${times.last()} ms)")
    check(times.last() < 1000L) { "Preview exceeded 1000 ms budget: $times" }
}

private fun testLocalRecovery() {
    val w = 600
    val h = 800
    fun gray(v: Int) = -0x1000000 or (v * 0x010101)
    val src = IntArray(w*h) { gray(238) }
    for (y in 120 until 640) src.fill(gray(190), y*w+120, y*w+460)
    for (y in 220 until 260) src.fill(gray(34), y*w+220, y*w+223)
    for (y in 257 until 260) src.fill(gray(178), y*w+230, y*w+233)
    val dot = 258*w+231
    val dst = src.clone()
    for (y in 257 until 260) dst.fill(gray(190), y*w+230, y*w+233)
    check(StrokeGuard.damagedLines(w, h, src, dst).single().top <= 220)
    val lock = StrokeGuard.normalizedRegions(listOf(listOf(.3, .25, .5, .4)), w, h)
    val before = src.clone()
    for (mode in ShadowMode.entries) {
        val result = ShadowCorrector.process(w, h, src, dst, mode, OutputKind.PDF_BW)
        val printed = IntArray(w*h)
        ShadowCorrector.process(w, h, src, printed, mode, OutputKind.OCR_PRINTED)
        check(dst.contentEquals(printed) && printed.all { it == -1 || it == -0x1000000 })
        check((dst[dot] and 255) < (dst[dot+9] and 255)) { "Lost dot: $mode" }
        check(result.fallbackApplied)
        check(dst[dot + 100*w] != src[dot + 100*w]) { "Unexpected whole page revert" }
        for (kind in OutputKind.entries) {
            ShadowCorrector.process(w, h, src, dst, mode, kind, locked = lock)
            if (kind == OutputKind.PDF_COLOR || kind == OutputKind.BOUNDARY) {
                for (y in 200 until 320) for (x in 180 until 300) check(dst[y*w+x] == src[y*w+x])
            } else {
                check(dst.all { it == PaperContrast.BLACK || it == PaperContrast.WHITE })
                check(dst[dot] == PaperContrast.BLACK && dst[dot+9] == PaperContrast.WHITE)
            }
        }
    }
    val word = WordDetection("105075", 215, 215, 243, 264)
    val actual = word.copy(text = "1.050,75")
    val compared = OcrQualityGuard.compareReference(listOf(word), listOf(actual), w, h, src,
        ShadowCorrector.estimateField(w, h, src))
    check(compared.single().needsReview && compared.single().alternative == actual.text)

    val once = dst.clone()
    repeat(5) {
        for (mode in listOf(ShadowMode.OFF, ShadowMode.STRONG)) {
            ShadowCorrector.process(w, h, src, dst, mode, OutputKind.HTR_BW, locked = lock)
        }
        check(once.contentEquals(dst))
    }
    check(src.contentEquals(before))
    val row = ByteArray(2)
    PaperContrast.packRow(IntArray(9) { if (it == 0) PaperContrast.BLACK else PaperContrast.WHITE }, 0, 9, row)
    check(row.contentEquals(byteArrayOf(0x7f, 0x80.toByte())))
    println("Local dot recovery, binary locks, 1-bit row padding and five mode cycles passed")
}

fun main() {
    testLocalRecovery()
    testA01InteriorPhoneShadowBoundary()
    testA02OutsideHandShadowAndDeskText()
    testA03BlankPaperSharpShadowsAndFalseCharGuard()
    testA04SubnetShadowCrossingAndConflictFlag()
    testA05ThinPencilAcrossShadow()
    testA06DarkHeaderLogoAndBlueStamp()
    testA07OccludedDarkAndGlareRiskDetection()
    testOffModeAndBrightPhotoInvariantsAndSpeed()
    println("ALL PRD v2.2 ANTI-SHADOW KERNEL TESTS PASSED (A01-A07 + OFF/Bright/Speed)")
}
