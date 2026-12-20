package com.example.readlyynes

import kotlin.math.*

/**
 * Safeguards stroke visibility, detects unreadable glare/occluded/ultra-dark zones,
 * and measures bi-directional stroke evidence on the working source (PRD v2.2 §3.4, §4.D, A03, A05, A07).
 */
internal object StrokeGuard {

    /**
     * Detect tiles on the working source that are unreadable due to:
     *  - pitch-black occlusion / extreme deep shadow (very low luminance + flat variance), OR
     *  - blown-out specular glare patch interrupting surrounding text content.
     */
    fun detectSourceRiskRegions(
        width: Int,
        height: Int,
        sourcePixels: IntArray,
        field: BackgroundField,
        cancelled: () -> Boolean = { false }
    ): List<RiskBox> {
        if (width < 32 || height < 32) return emptyList()
        val cols = 8
        val rows = 10
        val cellW = max(1, width / cols)
        val cellH = max(1, height / rows)
        val risks = mutableListOf<RiskBox>()

        val tileStrokeScore = FloatArray(cols * rows)
        val tileDarkFrac = FloatArray(cols * rows)
        val tileGlareFrac = FloatArray(cols * rows)
        val tileMeanLum = FloatArray(cols * rows)
        val tileProtect = FloatArray(cols * rows)

        val stepX = max(1, cellW / 24)
        val stepY = max(1, cellH / 24)

        for (ry in 0 until rows) {
            if (cancelled()) throw InterruptedException("cancelled")
            val y0 = ry * cellH
            val y1 = if (ry == rows - 1) height else (ry + 1) * cellH
            for (cx in 0 until cols) {
                val x0 = cx * cellW
                val x1 = if (cx == cols - 1) width else (cx + 1) * cellW
                var darkCnt = 0
                var glareCnt = 0
                var lumSum = 0f
                var protSum = 0f
                var strokeCnt = 0
                var samples = 0

                var y = y0
                while (y < y1) {
                    val rowOff = y * width
                    val gy = ((y.toFloat() / height) * field.gridH).toInt().coerceIn(0, field.gridH - 1)
                    var x = x0
                    while (x < x1) {
                        val p = sourcePixels[rowOff + x]
                        val r = (p ushr 16) and 255
                        val g = (p ushr 8) and 255
                        val b = p and 255
                        val l = ShadowCorrector.linearLuminance(p)
                        val gx = ((x.toFloat() / width) * field.gridW).toInt().coerceIn(0, field.gridW - 1)
                        val bg = field.bgLinear[gy * field.gridW + gx]
                        val prot = field.protectMap[gy * field.gridW + gx]

                        lumSum += l
                        protSum += prot
                        // Pitch-black / extreme dark pixel (linear < 0.014 -> sRGB < 32).
                        if (l < 0.014f && prot < 0.4f) darkCnt++
                        // Saturated specular glare (near pure clipped 255 on all 3 channels).
                        if (r >= 254 && g >= 254 && b >= 254) glareCnt++
                        // Genuine ink pixel (never mistaking normal bright paper 230 next to 255 glare for ink!).
                        if (bg > 0.04f && l < 0.55f && (bg - l) > max(0.03f, bg * 0.22f) && prot < 0.4f) strokeCnt++
                        samples++
                        x += stepX
                    }
                    y += stepY
                }

                val idx = ry * cols + cx
                val inv = 1f / max(1, samples)
                tileDarkFrac[idx] = darkCnt * inv
                tileGlareFrac[idx] = glareCnt * inv
                tileMeanLum[idx] = lumSum * inv
                tileProtect[idx] = protSum * inv
                tileStrokeScore[idx] = strokeCnt * inv
            }
        }

        // Flag unreadable tiles:
        // 1) Extreme dark / finger or opaque object occlusion (not a colored table header).
        // 2) Blown-out specular glare surrounded by active text tiles (so blank white margins are NOT flagged!).
        for (ry in 0 until rows) {
            for (cx in 0 until cols) {
                val idx = ry * cols + cx
                val x0 = cx * cellW
                val y0 = ry * cellH
                val x1 = if (cx == cols - 1) width else (cx + 1) * cellW
                val y1 = if (ry == rows - 1) height else (ry + 1) * cellH

                if (tileDarkFrac[idx] > 0.55f && tileMeanLum[idx] < 0.035f && tileProtect[idx] < 0.40f) {
                    risks.add(RiskBox(x0, y0, x1, y1, "dark"))
                    continue
                }

                // Specular glare check: clipped white (>= 45% pixels >= 254) interrupting surrounding
                // normal non-clipped paper (meanLum < 0.88) that contains real text strokes.
                if (tileGlareFrac[idx] > 0.45f && tileStrokeScore[idx] < 0.04f) {
                    var neighborText = 0
                    var neighborNormalPaper = 0
                    for (dy in -2..2) {
                        for (dx in -2..2) {
                            if (dx == 0 && dy == 0) continue
                            val nx = cx + dx
                            val ny = ry + dy
                            if (nx in 0 until cols && ny in 0 until rows) {
                                val nIdx = ny * cols + nx
                                if (tileStrokeScore[nIdx] > 0.008f) neighborText++
                                if (tileGlareFrac[nIdx] < 0.25f && tileMeanLum[nIdx] < 0.88f) neighborNormalPaper++
                            }
                        }
                    }
                    if (neighborText >= 3 && neighborNormalPaper >= 4) {
                        risks.add(RiskBox(x0, y0, x1, y1, "glare"))
                    }
                }
            }
        }

        return ShadowCorrector.mergeRiskBoxes(risks)
    }

    // Keep the existing entry point for standalone regression tools.
    @Suppress("UNUSED_PARAMETER")
    fun detectStrokeLoss(
        width: Int, height: Int, sourcePixels: IntArray, correctedPixels: IntArray,
        field: BackgroundField, cancelled: () -> Boolean = { false }
    ) = damagedLines(width, height, sourcePixels, correctedPixels, cancelled)

    private fun gray(p: Int) =
        (77 * ((p ushr 16) and 255) + 150 * ((p ushr 8) and 255) + 29 * (p and 255)) ushr 8

    private fun contrast(pixels: IntArray, i: Int, dx: Int, dy: Int): Int {
        val horizontal = min(gray(pixels[i - dx]), gray(pixels[i + dx]))
        val vertical = min(gray(pixels[i - dy]), gray(pixels[i + dy]))
        return max(horizontal, vertical) - gray(pixels[i])
    }

    // Sample every pixel. A short run of pale ink or one strong point can be
    // significant even when the rest of a line is perfectly preserved.
    fun damagedLines(
        width: Int, height: Int, src: IntArray, dst: IntArray,
        cancelled: () -> Boolean = { false }
    ): List<RiskBox> {
        val ink = BooleanArray(height)
        val lost = BooleanArray(height)
        val above = BooleanArray(width)
        for (y in 0 until height) {
            if (y % 32 == 0 && cancelled()) throw InterruptedException("cancelled")
            val ry = min(5, min(y, height - 1 - y))
            var prior = false
            var count = 0
            for (x in 0 until width) {
                val rx = min(5, min(x, width - 1 - x))
                val i = y * width + x
                val near = contrast(src, i, min(rx, 2), min(ry, 2) * width)
                val far = contrast(src, i, rx, ry * width)
                val before = max(near, far)
                var damaged = false
                if (before >= 9) {
                    count++
                    val after = if (near >= far) contrast(dst, i, min(rx, 2), min(ry, 2) * width)
                        else contrast(dst, i, rx, ry * width)
                    damaged = after * 5 < before * 4 && before - after >= 4
                    if (damaged && (before >= 30 || prior || above[x])) lost[y] = true
                }
                above[x] = damaged
                prior = damaged
            }
            ink[y] = count >= 2
        }
        // Restore whole lines, stopping in the nearest blank gutter. If no
        // gutter exists, the band deliberately extends to the page edge.
        val bands = mutableListOf<RiskBox>()
        var y = 0
        while (y < height) {
            if (!lost[y]) { y++; continue }
            var t = y
            var b = y + 1
            while (t > 0 && (ink[t - 1] || (t > 1 && ink[t - 2]))) t--
            while (b < height && (ink[b] || (b + 1 < height && ink[b + 1]))) b++
            bands.add(RiskBox(0, max(0, t - 1), width, min(height, b + 1), "stroke_loss"))
            y = b
        }
        return bands
    }

    fun restore(
        width: Int, height: Int, src: IntArray, dst: IntArray,
        regions: List<RiskBox>, cancelled: () -> Boolean = { false }
    ) {
        for (box in regions) {
            val left = box.left.coerceIn(0, width)
            val right = box.right.coerceIn(0, width)
            if (left >= right) continue
            for (y in max(0, box.top) until min(height, box.bottom)) {
                if (y % 32 == 0 && cancelled()) throw InterruptedException("cancelled")
                val start = y * width + left
                src.copyInto(dst, start, start, y * width + right)
            }
        }
    }

    fun normalizedRegions(raw: List<List<Double>>, w: Int, h: Int): List<RiskBox> =
        raw.map { coords ->
            require(coords.size == 4 && coords.all { it in 0.0..1.0 })
            require(coords[0] < coords[2] && coords[1] < coords[3])
            RiskBox(floor(coords[0] * w).toInt(), floor(coords[1] * h).toInt(),
                ceil(coords[2] * w).toInt(), ceil(coords[3] * h).toInt(), "manual")
        }

    internal data class BoxEvidence(
        /** Fraction of sampled pixels inside the box that form bi-directional ink stroke valleys. */
        val strokeFraction: Float,
        /** Count of distinct valley pixels found inside the box. */
        val valleyCount: Int,
        /** Maximum background illumination step inside/along the box. */
        val shadowEdgeStrength: Float,
        /** Mean shadow level in [0, 1] inside the box. */
        val shadowLevel: Float,
        /** Average local ink contrast (relative drop below flanking paper). */
        val meanStrokeContrast: Float
    )

    /**
     * Evaluate physical evidence of genuine ink strokes on the working source inside [left, top, right, bottom].
     *
     * Key physical invariant (PRD §4.D & A03):
     *  - Real characters / digits / dots / slashes have bi-directional dark valleys (dark pixel
     *    flanked on BOTH left & right, OR BOTH top & bottom, by lighter local paper), even in deep shadow!
     *  - A razor-sharp shadow boundary on blank paper is a MONOTONIC step (one side bright, one side dark),
     *    so `min(left, right) - center` and `min(up, down) - center` are BOTH <= noise (~0)!
     */
    fun inspectBoxEvidence(
        width: Int,
        height: Int,
        sourcePixels: IntArray,
        field: BackgroundField,
        left: Int,
        top: Int,
        right: Int,
        bottom: Int
    ): BoxEvidence {
        val x0 = left.coerceIn(0, width - 1)
        val y0 = top.coerceIn(0, height - 1)
        val x1 = right.coerceIn(x0 + 1, width)
        val y1 = bottom.coerceIn(y0 + 1, height)
        val bw = x1 - x0
        val bh = y1 - y0

        // Choose flank radius proportionate to character stroke width (2..max(4, min(bh, bw)/3)).
        val rSmall = 2
        val rMed = (min(bw, bh) / 3).coerceIn(3, 14)
        val stepX = max(1, bw / 48)
        val stepY = max(1, bh / 32)

        var valleys = 0
        var contrastSum = 0f
        var samples = 0
        var maxEdge = 0f
        var shadowSum = 0f

        var y = y0
        while (y < y1) {
            val rowOff = y * width
            val gy = ((y.toFloat() / height) * field.gridH).toInt().coerceIn(0, field.gridH - 1)
            var x = x0
            while (x < x1) {
                val gx = ((x.toFloat() / width) * field.gridW).toInt().coerceIn(0, field.gridW - 1)
                val fIdx = gy * field.gridW + gx
                val e = field.edgeMap[fIdx]
                if (e > maxEdge) maxEdge = e
                shadowSum += field.shadowMap[fIdx]

                val c = ShadowCorrector.linearLuminance(sourcePixels[rowOff + x])

                // Test bi-directional valleys at two scales (thin strokes & bold strokes / dots).
                var bestDrop = 0f
                var bestFlank = 0.05f
                for (r in intArrayOf(rSmall, rMed)) {
                    val l = ShadowCorrector.linearLuminance(sourcePixels[rowOff + max(0, x - r)])
                    val ri = ShadowCorrector.linearLuminance(sourcePixels[rowOff + min(width - 1, x + r)])
                    val u = ShadowCorrector.linearLuminance(sourcePixels[max(0, y - r) * width + x])
                    val d = ShadowCorrector.linearLuminance(sourcePixels[min(height - 1, y + r) * width + x])
                    // Also check diagonals for slashes `/` and thin strokes!
                    val ul = ShadowCorrector.linearLuminance(sourcePixels[max(0, y - r) * width + max(0, x - r)])
                    val dr = ShadowCorrector.linearLuminance(sourcePixels[min(height - 1, y + r) * width + min(width - 1, x + r)])
                    val ur = ShadowCorrector.linearLuminance(sourcePixels[max(0, y - r) * width + min(width - 1, x + r)])
                    val dl = ShadowCorrector.linearLuminance(sourcePixels[min(height - 1, y + r) * width + max(0, x - r)])

                    val flank = maxOf(min(l, ri), min(u, d), min(ul, dr), min(ur, dl))
                    val drop = flank - c
                    if (drop > bestDrop) {
                        bestDrop = drop
                        bestFlank = flank
                    }
                }

                // Require meaningful relative drop below BOTH opposite flanks (eliminates monotonic shadow steps!).
                val minDrop = max(0.022f, bestFlank * 0.14f)
                // In deep shadow a visible sRGB difference can be tiny in linear
                // light. Keep the same faint-stroke evidence as binarization.
                val visible = bestDrop > 0f &&
                    ShadowCorrector.toSrgb(bestFlank) - ShadowCorrector.toSrgb(c) >= 9
                if ((bestFlank > 0.03f && bestDrop >= minDrop) || visible) {
                    valleys++
                    contrastSum += (bestDrop / bestFlank)
                }
                samples++
                x += stepX
            }
            y += stepY
        }

        val inv = 1f / max(1, samples)
        return BoxEvidence(
            strokeFraction = valleys * inv,
            valleyCount = valleys,
            shadowEdgeStrength = maxEdge,
            shadowLevel = shadowSum * inv,
            meanStrokeContrast = if (valleys > 0) contrastSum / valleys else 0f
        )
    }
}
