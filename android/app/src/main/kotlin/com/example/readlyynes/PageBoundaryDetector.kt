package com.example.readlyynes

import kotlin.math.*

internal data class BoundaryCandidate(
    val corners: List<Double>,
    val score: Double,
    val areaFraction: Double,
    val edgeSupport: Double,
    val cutTextPenalty: Double,
    val source: String
)

internal data class BoundaryResult(
    val corners: List<Double>,
    val ambiguous: Boolean,
    val message: String?,
    val candidates: List<BoundaryCandidate>
)

/**
 * Shadow-resilient 4-corner document page detector (PRD v2.2 §2 B01, §3.2, §4.A, A01, A02).
 *
 * Compares quad candidates from the original downscaled image AND a lightly
 * illumination-flattened copy, always including the full frame as a safe candidate.
 * Evaluates:
 *  - edge support along all four sides (with outward paper->background polarity),
 *  - interior corner angle consistency,
 *  - plausible page area (never auto-cropping to an interior dark phone shadow),
 *  - contrast around the boundary (rejecting darker-inside-than-outside contours),
 *  - cut-text indicators (high-frequency strokes crossing candidate borders).
 * When top candidates are ambiguous or a shadow merges with a page edge, selects
 * the wider frame and flags `ambiguous = true` ("Periksa tepi kertas").
 */
internal object PageBoundaryDetector {
    private val FULL_FRAME = listOf(0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0)
    private const val WORK_MAX = 240

    fun detect(
        width: Int,
        height: Int,
        pixels: IntArray,
        cancelled: () -> Boolean = { false }
    ): BoundaryResult {
        if (width < 16 || height < 16) {
            return BoundaryResult(FULL_FRAME, false, null, emptyList())
        }
        val scale = max(1, ceil(max(width, height).toDouble() / WORK_MAX).toInt())
        val w = max(8, width / scale)
        val h = max(8, height / scale)
        val small = IntArray(w * h)
        for (y in 0 until h) {
            val sy = min(height - 1, y * scale) * width
            for (x in 0 until w) {
                small[y * w + x] = pixels[sy + min(width - 1, x * scale)]
            }
        }
        if (cancelled()) throw InterruptedException("cancelled")

        // View 1: Raw luminance & chroma.
        val rawLum = FloatArray(w * h) { i -> ShadowCorrector.linearLuminance(small[i]) }
        val chroma = FloatArray(w * h) { i -> ShadowCorrector.srgbChroma(small[i]) }

        // View 2: Lightly illumination-flattened copy so shaded paper edges recover contrast vs desk.
        val flatPixels = IntArray(w * h)
        val field = ShadowCorrector.estimateField(w, h, small, cancelled)
        ShadowCorrector.process(
            width = w,
            height = h,
            sourcePixels = small,
            destPixels = flatPixels,
            mode = ShadowMode.LIGHT,
            outputKind = OutputKind.BOUNDARY,
            precomputedField = field,
            cancelled = cancelled
        )
        val flatLum = FloatArray(w * h) { i -> ShadowCorrector.linearLuminance(flatPixels[i]) }

        // Gradient maps on both raw and flattened views.
        val rawGradX = FloatArray(w * h)
        val rawGradY = FloatArray(w * h)
        val flatGradX = FloatArray(w * h)
        val flatGradY = FloatArray(w * h)
        computeGradients(rawLum, w, h, rawGradX, rawGradY)
        computeGradients(flatLum, w, h, flatGradX, flatGradY)

        // Generate diverse quad candidates:
        val rawQuads = mutableListOf<Pair<String, List<Double>>>()
        rawQuads.add("full" to FULL_FRAME)

        // Border vs interior paper appearance (detects whether a desk surrounds the sheet).
        val borderStats = sampleBorder(small, rawLum, chroma, w, h)
        val centerStats = sampleCenter(small, rawLum, chroma, w, h)
        val hasDistinctDesk = abs(centerStats.medianLum - borderStats.medianLum) > 0.08f ||
            abs(centerStats.medianChroma - borderStats.medianChroma) > 0.07f ||
            borderStats.darkFraction > 0.35f

        if (hasDistinctDesk) {
            // Candidate from color/luminance distance against desk border on raw image (hole-filled!).
            extractMaskQuad(small, rawLum, chroma, borderStats, w, h, lumThreshBoost = 0.0f)?.let {
                rawQuads.add("raw_mask" to it)
            }
            // Candidate from flattened image (recovers paper corners covered by heavy phone shadow).
            extractMaskQuad(flatPixels, flatLum, chroma, sampleBorder(flatPixels, flatLum, chroma, w, h), w, h, lumThreshBoost = -0.04f)?.let {
                rawQuads.add("flat_mask" to it)
            }
            // Relaxed chroma-aware paper mask (handles bright neutral paper on colored/wood desk even in shade).
            extractChromaNeutralQuad(rawLum, flatLum, chroma, borderStats, w, h)?.let {
                rawQuads.add("neutral_mask" to it)
            }
            // Edge-projection quad from flattened gradients (finds crisp outer paper rectangle even with shadow touching edge).
            extractEdgeBoxQuad(rawLum, flatLum, rawGradX, rawGradY, flatGradX, flatGradY, w, h)?.let {
                rawQuads.add("edge_box" to it)
            }
        }

        // Deduplicate near-identical candidates and score each according to PRD §4.A.
        val scored = mutableListOf<BoundaryCandidate>()
        for ((name, quad) in rawQuads) {
            if (!isValidConvexQuad(quad)) continue
            val cand = scoreCandidate(
                name = name,
                quad = snapEdgesToBorder(quad),
                w = w,
                h = h,
                rawLum = rawLum,
                flatLum = flatLum,
                chroma = chroma,
                rawGradX = rawGradX,
                rawGradY = rawGradY,
                flatGradX = flatGradX,
                flatGradY = flatGradY,
                borderStats = borderStats
            )
            if (cand != null) {
                val dupIdx = scored.indexOfFirst { quadIoU(it.corners, cand.corners) > 0.96 }
                if (dupIdx >= 0) {
                    if (cand.score > scored[dupIdx].score) scored[dupIdx] = cand
                } else {
                    scored.add(cand)
                }
            }
        }

        if (scored.isEmpty()) {
            return BoundaryResult(FULL_FRAME, false, null, emptyList())
        }
        scored.sortByDescending { it.score }

        val best = scored[0]
        val second = scored.firstOrNull { quadIoU(it.corners, best.corners) < 0.90 }

        // Check if a shadow boundary merges with the detected paper edge.
        val shadowTouchesEdge = hasShadowTouchingEdge(best.corners, field, w, h)

        // Ambiguity criteria (PRD §3.2 & §4.A):
        //  1) Two distinct strong candidates with close scores (within 10%)
        //  2) Best non-full candidate has high cut-text penalty or weak shaded edge support
        //  3) Strong shadow merges with paper edge AND another plausible wider candidate exists
        val closeCompetitor = second != null &&
            second.score >= best.score - 0.10 &&
            second.score > 0.42
        val uncertainNonFull = best.source != "full" &&
            (best.cutTextPenalty > 0.28 || (shadowTouchesEdge && best.edgeSupport < 0.52))

        val ambiguous = closeCompetitor || uncertainNonFull

        if (ambiguous) {
            // PRD §3.2: "Jika ada dua kandidat yang sama kuat, tampilkan bingkai lebih luas
            // dan pesan 'Periksa tepi kertas'. Jangan langsung memotong."
            val wider = if (second != null && second.areaFraction > best.areaFraction && second.score >= best.score - 0.12) {
                second.corners
            } else if (best.areaFraction < 0.92) {
                expandQuadSafely(best.corners, 0.03)
            } else {
                FULL_FRAME
            }
            return BoundaryResult(
                corners = wider,
                ambiguous = true,
                message = "Periksa tepi kertas",
                candidates = scored
            )
        }

        return BoundaryResult(
            corners = best.corners,
            ambiguous = false,
            message = null,
            candidates = scored
        )
    }

    private data class RegionStats(
        val medianLum: Float,
        val medianChroma: Float,
        val meanR: Float,
        val meanG: Float,
        val meanB: Float,
        val darkFraction: Float
    )

    private fun sampleBorder(pixels: IntArray, lum: FloatArray, chroma: FloatArray, w: Int, h: Int): RegionStats {
        val margin = max(2, min(w, h) / 28)
        val lums = ArrayList<Float>(w * 4)
        val chrs = ArrayList<Float>(w * 4)
        var sr = 0.0
        var sg = 0.0
        var sb = 0.0
        var dark = 0
        for (y in 0 until h) {
            for (x in 0 until w) {
                if (x < margin || x >= w - margin || y < margin || y >= h - margin) {
                    val idx = y * w + x
                    val l = lum[idx]
                    lums.add(l)
                    chrs.add(chroma[idx])
                    if (l < 0.35f) dark++
                    val p = pixels[idx]
                    sr += ((p ushr 16) and 255) / 255.0
                    sg += ((p ushr 8) and 255) / 255.0
                    sb += (p and 255) / 255.0
                }
            }
        }
        lums.sort()
        chrs.sort()
        val n = max(1, lums.size)
        return RegionStats(
            medianLum = lums[n / 2],
            medianChroma = chrs[n / 2],
            meanR = (sr / n).toFloat(),
            meanG = (sg / n).toFloat(),
            meanB = (sb / n).toFloat(),
            darkFraction = dark.toFloat() / n.toFloat()
        )
    }

    private fun sampleCenter(pixels: IntArray, lum: FloatArray, chroma: FloatArray, w: Int, h: Int): RegionStats {
        val x0 = w / 4
        val x1 = (w * 3) / 4
        val y0 = h / 4
        val y1 = (h * 3) / 4
        val lums = ArrayList<Float>((x1 - x0) * (y1 - y0))
        val chrs = ArrayList<Float>((x1 - x0) * (y1 - y0))
        var sr = 0.0
        var sg = 0.0
        var sb = 0.0
        var dark = 0
        for (y in y0 until y1) {
            for (x in x0 until x1) {
                val idx = y * w + x
                val l = lum[idx]
                lums.add(l)
                chrs.add(chroma[idx])
                if (l < 0.35f) dark++
                val p = pixels[idx]
                sr += ((p ushr 16) and 255) / 255.0
                sg += ((p ushr 8) and 255) / 255.0
                sb += (p and 255) / 255.0
            }
        }
        lums.sort()
        chrs.sort()
        val n = max(1, lums.size)
        return RegionStats(
            medianLum = lums[n / 2],
            medianChroma = chrs[n / 2],
            meanR = (sr / n).toFloat(),
            meanG = (sg / n).toFloat(),
            meanB = (sb / n).toFloat(),
            darkFraction = dark.toFloat() / n.toFloat()
        )
    }

    private fun computeGradients(lum: FloatArray, w: Int, h: Int, gx: FloatArray, gy: FloatArray) {
        for (y in 1 until h - 1) {
            val row = y * w
            for (x in 1 until w - 1) {
                val tl = lum[row - w + x - 1]
                val tc = lum[row - w + x]
                val tr = lum[row - w + x + 1]
                val ml = lum[row + x - 1]
                val mr = lum[row + x + 1]
                val bl = lum[row + w + x - 1]
                val bc = lum[row + w + x]
                val br = lum[row + w + x + 1]
                gx[row + x] = (tr + 2f * mr + br - tl - 2f * ml - bl) * 0.25f
                gy[row + x] = (bl + 2f * bc + br - tl - 2f * tc - tr) * 0.25f
            }
        }
    }

    /**
     * Build a paper mask relative to desk border, flood-fill exterior background so
     * dark interior shadows (A01) are NEVER holes or separate contours, then fit 4 corners.
     */
    private fun extractMaskQuad(
        pixels: IntArray,
        lum: FloatArray,
        chroma: FloatArray,
        border: RegionStats,
        w: Int,
        h: Int,
        lumThreshBoost: Float
    ): List<Double>? {
        val n = w * h
        val mask = BooleanArray(n)
        val deskLum = border.medianLum
        val paperThresh = (deskLum + 0.14f + lumThreshBoost).coerceIn(0.16f, 0.62f)
        for (i in 0 until n) {
            val p = pixels[i]
            val r = ((p ushr 16) and 255) / 255f
            val g = ((p ushr 8) and 255) / 255f
            val b = (p and 255) / 255f
            val colorDist = abs(r - border.meanR) + abs(g - border.meanG) + abs(b - border.meanB)
            val isBrighterPaper = lum[i] > paperThresh && chroma[i] < 0.22f
            val isDistinctNeutral = colorDist > 0.32f && chroma[i] < 0.16f && lum[i] > deskLum + 0.04f
            mask[i] = isBrighterPaper || isDistinctNeutral
        }
        return quadFromPaperMask(mask, w, h)
    }

    private fun extractChromaNeutralQuad(
        rawLum: FloatArray,
        flatLum: FloatArray,
        chroma: FloatArray,
        border: RegionStats,
        w: Int,
        h: Int
    ): List<Double>? {
        val n = w * h
        val mask = BooleanArray(n)
        // Neutral white/gray paper stays low-chroma even in deep shadow, while colored/wooden
        // tables have higher chroma or lower flat luminance.
        val deskDark = border.medianLum < 0.30f
        for (i in 0 until n) {
            val neutral = chroma[i] < max(0.13f, border.medianChroma - 0.05f)
            val brightFlat = flatLum[i] > (border.medianLum + 0.10f).coerceIn(0.20f, 0.68f)
            val notDeskDark = !deskDark || rawLum[i] > border.medianLum + 0.04f || flatLum[i] > 0.45f
            mask[i] = neutral && brightFlat && notDeskDark
        }
        return quadFromPaperMask(mask, w, h)
    }

    private fun extractEdgeBoxQuad(
        rawLum: FloatArray,
        flatLum: FloatArray,
        rawGx: FloatArray,
        rawGy: FloatArray,
        flatGx: FloatArray,
        flatGy: FloatArray,
        w: Int,
        h: Int
    ): List<Double>? {
        // Project signed outward paper edges onto rows (top/bottom) and cols (left/right).
        val topScores = DoubleArray(h / 2)
        val botScores = DoubleArray(h / 2)
        val leftScores = DoubleArray(w / 2)
        val rightScores = DoubleArray(w / 2)

        for (y in 2 until h / 2) {
            var s = 0.0
            for (x in w / 8 until (w * 7) / 8) {
                val idx = y * w + x
                // Top paper edge: downward transition from dark desk to brighter paper (gy > 0).
                val g = max(rawGy[idx], flatGy[idx])
                if (g > 0.04f) s += g
            }
            topScores[y] = s
        }
        for (y in h / 2 until h - 2) {
            var s = 0.0
            for (x in w / 8 until (w * 7) / 8) {
                val idx = y * w + x
                // Bottom paper edge: downward transition from brighter paper to darker desk (gy < 0).
                val g = max(-rawGy[idx], -flatGy[idx])
                if (g > 0.04f) s += g
            }
            botScores[y - h / 2] = s
        }
        for (x in 2 until w / 2) {
            var s = 0.0
            for (y in h / 8 until (h * 7) / 8) {
                val idx = y * w + x
                val g = max(rawGx[idx], flatGx[idx])
                if (g > 0.04f) s += g
            }
            leftScores[x] = s
        }
        for (x in w / 2 until w - 2) {
            var s = 0.0
            for (y in h / 8 until (h * 7) / 8) {
                val idx = y * w + x
                val g = max(-rawGx[idx], -flatGx[idx])
                if (g > 0.04f) s += g
            }
            rightScores[x - w / 2] = s
        }

        val bestTop = topScores.indices.maxByOrNull { topScores[it] } ?: return null
        val bestBot = (botScores.indices.maxByOrNull { botScores[it] } ?: return null) + h / 2
        val bestLeft = leftScores.indices.maxByOrNull { leftScores[it] } ?: return null
        val bestRight = (rightScores.indices.maxByOrNull { rightScores[it] } ?: return null) + w / 2

        if (topScores[bestTop] < w * 0.03 || botScores[bestBot - h / 2] < w * 0.03 ||
            leftScores[bestLeft] < h * 0.03 || rightScores[bestRight - w / 2] < h * 0.03) {
            return null
        }

        val l = bestLeft.toDouble() / w
        val r = bestRight.toDouble() / w
        val t = bestTop.toDouble() / h
        val b = bestBot.toDouble() / h
        if ((r - l) < 0.35 || (b - t) < 0.35) return null
        return listOf(l, t, r, t, r, b, l, b)
    }

    private fun quadFromPaperMask(rawMask: BooleanArray, w: Int, h: Int): List<Double>? {
        val n = w * h
        // 1) Morphological close on binary mask (radius 2) to seal small border shadows/text near edge.
        val dilated = binaryMorph(rawMask, w, h, 2, dilate = true)
        val closed = binaryMorph(dilated, w, h, 2, dilate = false)

        // 2) Flood-fill exterior (non-paper) from the 4 image borders.
        // Anything NOT reached from the image borders is guaranteed inside the sheet -> filled!
        // This completely immunizes the mask against interior phone shadows (A01)!
        val exterior = BooleanArray(n)
        val queue = IntArray(n)
        var head = 0
        var tail = 0
        fun enqueue(idx: Int) {
            if (!closed[idx] && !exterior[idx]) {
                exterior[idx] = true
                queue[tail++] = idx
            }
        }
        for (x in 0 until w) {
            enqueue(x)
            enqueue((h - 1) * w + x)
        }
        for (y in 0 until h) {
            enqueue(y * w)
            enqueue(y * w + (w - 1))
        }
        val dx = intArrayOf(-1, 1, 0, 0)
        val dy = intArrayOf(0, 0, -1, 1)
        while (head < tail) {
            val idx = queue[head++]
            val x = idx % w
            val y = idx / w
            for (d in 0..3) {
                val nx = x + dx[d]
                val ny = y + dy[d]
                if (nx in 0 until w && ny in 0 until h) enqueue(ny * w + nx)
            }
        }

        val filled = BooleanArray(n) { i -> !exterior[i] }

        // 3) Keep largest connected foreground component (ignores small paper scraps on desk).
        val labels = IntArray(n)
        var bestLabel = 0
        var bestCount = 0
        var curLabel = 0
        for (i in 0 until n) {
            if (!filled[i] || labels[i] != 0) continue
            curLabel++
            head = 0
            tail = 0
            labels[i] = curLabel
            queue[tail++] = i
            while (head < tail) {
                val idx = queue[head++]
                val x = idx % w
                val y = idx / w
                for (d in 0..3) {
                    val nx = x + dx[d]
                    val ny = y + dy[d]
                    if (nx in 0 until w && ny in 0 until h) {
                        val ni = ny * w + nx
                        if (filled[ni] && labels[ni] == 0) {
                            labels[ni] = curLabel
                            queue[tail++] = ni
                        }
                    }
                }
            }
            if (tail > bestCount) {
                bestCount = tail
                bestLabel = curLabel
            }
        }

        val areaFrac = bestCount.toDouble() / n.toDouble()
        if (bestLabel == 0 || areaFrac < 0.18 || areaFrac > 0.995) return null

        // 4) Collect boundary points of the largest component and find 4 extremal corners.
        val bx = ArrayList<Double>(w * 4)
        val by = ArrayList<Double>(w * 4)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val idx = y * w + x
                if (labels[idx] != bestLabel) continue
                val isBorder = x == 0 || x == w - 1 || y == 0 || y == h - 1 ||
                    labels[idx - 1] != bestLabel || labels[idx + 1] != bestLabel ||
                    labels[idx - w] != bestLabel || labels[idx + w] != bestLabel
                if (isBorder) {
                    bx.add(x.toDouble() / (w - 1))
                    by.add(y.toDouble() / (h - 1))
                }
            }
        }
        if (bx.size < 16) return null

        // Initial 4 corners via extremal diagonal projections (-x-y, x-y, x+y, -x+y).
        val scores = DoubleArray(4) { Double.NEGATIVE_INFINITY }
        val pts = DoubleArray(8)
        for (k in bx.indices) {
            val px = bx[k]
            val py = by[k]
            val s0 = -px - py
            val s1 = px - py
            val s2 = px + py
            val s3 = py - px
            if (s0 > scores[0]) { scores[0] = s0; pts[0] = px; pts[1] = py }
            if (s1 > scores[1]) { scores[1] = s1; pts[2] = px; pts[3] = py }
            if (s2 > scores[2]) { scores[2] = s2; pts[4] = px; pts[5] = py }
            if (s3 > scores[3]) { scores[3] = s3; pts[6] = px; pts[7] = py }
        }

        // Refine the 4 sides via robust line fitting on boundary points near each edge!
        val refined = refineQuadEdges(pts, bx, by)
        return refined.toList()
    }

    /**
     * Fit 4 lines to boundary points assigned to each side, then intersect adjacent lines.
     * Makes corner estimation accurate even when one corner has a rounded shadow nibble!
     */
    private fun refineQuadEdges(init: DoubleArray, bx: List<Double>, by: List<Double>): DoubleArray {
        // Assign each boundary point to its nearest edge of the initial quad.
        val sideX = Array(4) { ArrayList<Double>() }
        val sideY = Array(4) { ArrayList<Double>() }
        for (k in bx.indices) {
            val px = bx[k]
            val py = by[k]
            var bestSide = -1
            var bestDist = Double.POSITIVE_INFINITY
            for (s in 0..3) {
                val ax = init[s * 2]
                val ay = init[s * 2 + 1]
                val cx = init[((s + 1) % 4) * 2]
                val cy = init[((s + 1) % 4) * 2 + 1]
                val d = pointToSegmentDistance(px, py, ax, ay, cx, cy)
                if (d < bestDist) {
                    bestDist = d
                    bestSide = s
                }
            }
            if (bestSide >= 0 && bestDist < 0.045) {
                sideX[bestSide].add(px)
                sideY[bestSide].add(py)
            }
        }

        // Fit ax + by + c = 0 per side via TLS (2x2 covariance eigenvector).
        val lines = Array(4) { s ->
            if (sideX[s].size >= 8) {
                fitLineTLS(sideX[s], sideY[s])
            } else {
                lineThrough(
                    init[s * 2], init[s * 2 + 1],
                    init[((s + 1) % 4) * 2], init[((s + 1) % 4) * 2 + 1]
                )
            }
        }

        val out = DoubleArray(8)
        for (i in 0..3) {
            val prev = (i + 3) % 4
            val p = intersectLines(lines[prev], lines[i]) ?: return init
            val cx = p.first.coerceIn(0.0, 1.0)
            val cy = p.second.coerceIn(0.0, 1.0)
            // Keep refined corner only if it stays within reasonable distance of initial corner.
            if (hypot(cx - init[i * 2], cy - init[i * 2 + 1]) > 0.14) return init
            out[i * 2] = cx
            out[i * 2 + 1] = cy
        }
        return if (isValidConvexQuad(out.toList())) out else init
    }

    private fun fitLineTLS(xs: List<Double>, ys: List<Double>): DoubleArray {
        val n = xs.size.toDouble()
        var mx = 0.0
        var my = 0.0
        for (i in xs.indices) { mx += xs[i]; my += ys[i] }
        mx /= n; my /= n
        var sxx = 0.0; var syy = 0.0; var sxy = 0.0
        for (i in xs.indices) {
            val dx = xs[i] - mx
            val dy = ys[i] - my
            sxx += dx * dx
            syy += dy * dy
            sxy += dx * dy
        }
        val theta = 0.5 * atan2(2.0 * sxy, sxx - syy)
        // Normal vector is perpendicular to principal direction.
        val a = -sin(theta)
        val b = cos(theta)
        val c = -(a * mx + b * my)
        return doubleArrayOf(a, b, c)
    }

    private fun lineThrough(x1: Double, y1: Double, x2: Double, y2: Double): DoubleArray {
        val a = y1 - y2
        val b = x2 - x1
        val norm = hypot(a, b).coerceAtLeast(1e-9)
        val an = a / norm
        val bn = b / norm
        val cn = -(an * x1 + bn * y1)
        return doubleArrayOf(an, bn, cn)
    }

    private fun intersectLines(l1: DoubleArray, l2: DoubleArray): Pair<Double, Double>? {
        val det = l1[0] * l2[1] - l2[0] * l1[1]
        if (abs(det) < 1e-6) return null
        val x = (l1[1] * l2[2] - l2[1] * l1[2]) / det
        val y = (l2[0] * l1[2] - l1[0] * l2[2]) / det
        return x to y
    }

    private fun pointToSegmentDistance(
        px: Double, py: Double,
        ax: Double, ay: Double,
        bx: Double, by: Double
    ): Double {
        val dx = bx - ax
        val dy = by - ay
        val len2 = dx * dx + dy * dy
        if (len2 < 1e-12) return hypot(px - ax, py - ay)
        val t = (((px - ax) * dx + (py - ay) * dy) / len2).coerceIn(0.0, 1.0)
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
    }

    private fun binaryMorph(src: BooleanArray, w: Int, h: Int, r: Int, dilate: Boolean): BooleanArray {
        val tmp = BooleanArray(w * h)
        val out = BooleanArray(w * h)
        for (y in 0 until h) {
            val off = y * w
            for (x in 0 until w) {
                var hit = !dilate
                val x0 = max(0, x - r)
                val x1 = min(w - 1, x + r)
                for (xx in x0..x1) {
                    if (src[off + xx] == dilate) { hit = dilate; break }
                }
                tmp[off + x] = hit
            }
        }
        for (x in 0 until w) {
            for (y in 0 until h) {
                var hit = !dilate
                val y0 = max(0, y - r)
                val y1 = min(h - 1, y + r)
                for (yy in y0..y1) {
                    if (tmp[yy * w + x] == dilate) { hit = dilate; break }
                }
                out[y * w + x] = hit
            }
        }
        return out
    }

    /**
     * Multi-criteria scoring strictly implementing PRD §4.A:
     *  - Edge support along all 4 sides
     *  - Corner angle consistency
     *  - Plausible area
     *  - Outward paper->desk contrast (rejects dark interior shadow contours!)
     *  - Cut-text penalty (text strokes sliced by candidate border)
     */
    private fun scoreCandidate(
        name: String,
        quad: List<Double>,
        w: Int,
        h: Int,
        rawLum: FloatArray,
        flatLum: FloatArray,
        chroma: FloatArray,
        rawGradX: FloatArray,
        rawGradY: FloatArray,
        flatGradX: FloatArray,
        flatGradY: FloatArray,
        borderStats: RegionStats
    ): BoundaryCandidate? {
        val area = polygonArea(quad)
        if (area < 0.16) return null

        // 1) Corner angle consistency (ideal near 90 deg; reject severe skew < 48 or > 132 deg).
        var angleScore = 1.0
        for (i in 0..3) {
            val prev = (i + 3) % 4
            val next = (i + 1) % 4
            val ux = (quad[prev * 2] - quad[i * 2]) * w
            val uy = (quad[prev * 2 + 1] - quad[i * 2 + 1]) * h
            val vx = (quad[next * 2] - quad[i * 2]) * w
            val vy = (quad[next * 2 + 1] - quad[i * 2 + 1]) * h
            val den = hypot(ux, uy) * hypot(vx, vy)
            if (den < 1e-6) return null
            val cosA = ((ux * vx + uy * vy) / den).coerceIn(-1.0, 1.0)
            val deg = Math.toDegrees(acos(cosA))
            if (deg < 48.0 || deg > 132.0) return null
            angleScore -= abs(deg - 90.0) / 140.0
        }
        angleScore = angleScore.coerceIn(0.0, 1.0)

        // Full-frame safe candidate gets a well-calibrated baseline score:
        // wins cleanly when the sheet fills the frame or when desk contrast is absent/ambiguous,
        // loses cleanly when a true page with crisp desk contrast exists.
        if (name == "full") {
            val deskVisible = borderStats.darkFraction > 0.55f && borderStats.medianLum < 0.25f
            val base = if (deskVisible) 0.44 else 0.72
            return BoundaryCandidate(
                corners = quad,
                score = base,
                areaFraction = 1.0,
                edgeSupport = 0.5,
                cutTextPenalty = 0.0,
                source = name
            )
        }

        // 2) Sample along all 4 sides: edge gradient support, inside-vs-outside contrast,
        //    and cut-text indicator.
        var totalSupport = 0.0
        var totalContrast = 0.0
        var darkInsideCount = 0
        var interiorSides = 0
        var cutTextTotal = 0.0
        val offsetPx = max(3.0, min(w, h) * 0.025)

        for (s in 0..3) {
            val ax = quad[s * 2] * (w - 1)
            val ay = quad[s * 2 + 1] * (h - 1)
            val bx = quad[((s + 1) % 4) * 2] * (w - 1)
            val by = quad[((s + 1) % 4) * 2 + 1] * (h - 1)
            val dx = bx - ax
            val dy = by - ay
            val len = hypot(dx, dy)
            if (len < 12.0) return null

            // Clockwise polygon in image coordinates (y down): inward normal is (-dy, dx)/len.
            val inNx = -dy / len
            val inNy = dx / len

            val samples = 24
            var sideHits = 0
            var sideValid = 0
            var inLumSum = 0.0
            var outLumSum = 0.0
            var inChrSum = 0.0
            var outChrSum = 0.0
            var cutEvents = 0
            var prevDip = false

            for (k in 2 until samples - 2) {
                val t = k.toDouble() / (samples - 1)
                val px = ax + dx * t
                val py = ay + dy * t
                // Skip samples sitting right on the image frame edge.
                if (px < 2.0 || px > w - 3.0 || py < 2.0 || py > h - 3.0) continue
                sideValid++

                val ix = (px + inNx * offsetPx).roundToInt().coerceIn(0, w - 1)
                val iy = (py + inNy * offsetPx).roundToInt().coerceIn(0, h - 1)
                val ox = (px - inNx * offsetPx).roundToInt().coerceIn(0, w - 1)
                val oy = (py - inNy * offsetPx).roundToInt().coerceIn(0, h - 1)

                val inIdx = iy * w + ix
                val outIdx = oy * w + ox
                inLumSum += max(rawLum[inIdx], flatLum[inIdx] * 0.9f)
                outLumSum += rawLum[outIdx]
                inChrSum += chroma[inIdx]
                outChrSum += chroma[outIdx]

                // Edge directional gradient along inward normal (brighter inside than outside!).
                val cx = px.roundToInt().coerceIn(1, w - 2)
                val cy = py.roundToInt().coerceIn(1, h - 2)
                val cIdx = cy * w + cx
                val projRaw = rawGradX[cIdx] * inNx + rawGradY[cIdx] * inNy
                val projFlat = flatGradX[cIdx] * inNx + flatGradY[cIdx] * inNy
                val lumJump = max(flatLum[inIdx] - flatLum[outIdx], rawLum[inIdx] - rawLum[outIdx])
                val chrJump = abs(chroma[outIdx] - chroma[inIdx])
                if (max(projRaw, projFlat) > 0.035 || lumJump > 0.08f || chrJump > 0.08f) {
                    sideHits++
                }

                // Cut-text check: rapid alternating dark dips along the candidate border (letters sliced in half).
                val borderDip = (flatLum[inIdx] - flatLum[cIdx]) > 0.16f && (rawLum[outIdx] > 0.30f)
                if (borderDip && !prevDip) cutEvents++
                prevDip = borderDip
            }

            if (sideValid >= 4) {
                interiorSides++
                val support = sideHits.toDouble() / sideValid.toDouble()
                totalSupport += support

                val inMean = inLumSum / sideValid
                val outMean = outLumSum / sideValid
                val chrDiff = abs(outChrSum - inChrSum) / sideValid
                // CRITICAL FOR A01: if the inside is DARKER than the outside on this side,
                // this quad is tracing a dark shadow rectangle on bright paper -> REJECT!
                if (outMean > inMean + 0.05 && chrDiff < 0.08) {
                    darkInsideCount++
                }
                val contrast = ((inMean - outMean).coerceAtLeast(0.0) * 2.2 + chrDiff * 2.0).coerceIn(0.0, 1.0)
                totalContrast += contrast
                cutTextTotal += (cutEvents.toDouble() / sideValid.toDouble()).coerceIn(0.0, 1.0)
            } else {
                // Edge coincides with image border (valid partial/full frame side).
                totalSupport += 0.65
                totalContrast += 0.45
            }
        }

        // Reject any contour whose interior is darker than its exterior on >= 2 sides (phone shadow!).
        if (darkInsideCount >= 2 || (interiorSides > 0 && darkInsideCount >= interiorSides)) {
            return null
        }

        val edgeSupport = (totalSupport / 4.0).coerceIn(0.0, 1.0)
        val borderContrast = (totalContrast / 4.0).coerceIn(0.0, 1.0)
        val cutPenalty = if (interiorSides > 0) (cutTextTotal / interiorSides).coerceIn(0.0, 1.0) else 0.0
        val areaScore = when {
            area < 0.25 -> 0.35
            area < 0.45 -> 0.72
            area <= 0.96 -> 1.0
            else -> 0.85
        }

        val score = (
            0.34 * edgeSupport +
                0.28 * borderContrast +
                0.20 * angleScore +
                0.18 * areaScore -
                0.40 * cutPenalty -
                0.25 * darkInsideCount
            ).coerceIn(0.0, 1.0)

        return BoundaryCandidate(
            corners = quad,
            score = score,
            areaFraction = area,
            edgeSupport = edgeSupport,
            cutTextPenalty = cutPenalty,
            source = name
        )
    }

    private fun hasShadowTouchingEdge(quad: List<Double>, field: BackgroundField, w: Int, h: Int): Boolean {
        val gw = field.gridW
        val gh = field.gridH
        var strongShadowEdgeHits = 0
        for (s in 0..3) {
            val ax = quad[s * 2]
            val ay = quad[s * 2 + 1]
            val bx = quad[((s + 1) % 4) * 2]
            val by = quad[((s + 1) % 4) * 2 + 1]
            var sideShadowVar = 0
            var prevDark = false
            for (k in 0..16) {
                val t = k / 16.0
                val gx = ((ax + (bx - ax) * t) * (gw - 1)).roundToInt().coerceIn(0, gw - 1)
                val gy = ((ay + (by - ay) * t) * (gh - 1)).roundToInt().coerceIn(0, gh - 1)
                val dark = field.shadowMap[gy * gw + gx] > 0.35f
                if (k > 0 && dark != prevDark) sideShadowVar++
                prevDark = dark
            }
            if (sideShadowVar >= 1) strongShadowEdgeHits++
        }
        return strongShadowEdgeHits >= 2
    }

    private fun snapEdgesToBorder(quad: List<Double>): List<Double> =
        quad.map { if (it < 0.02) 0.0 else if (it > 0.98) 1.0 else it }

    private fun expandQuadSafely(quad: List<Double>, margin: Double): List<Double> {
        val cx = (quad[0] + quad[2] + quad[4] + quad[6]) / 4.0
        val cy = (quad[1] + quad[3] + quad[5] + quad[7]) / 4.0
        return List(8) { idx ->
            val v = quad[idx]
            val c = if (idx % 2 == 0) cx else cy
            val dir = v - c
            val norm = abs(dir).coerceAtLeast(0.05)
            (v + (dir / norm) * margin).coerceIn(0.0, 1.0)
        }
    }

    internal fun isValidConvexQuad(points: List<Double>): Boolean {
        if (points.size != 8) return false
        for (i in 0 until 8 step 2) {
            val j = (i + 2) % 8
            val k = (i + 4) % 8
            val cross = (points[j] - points[i]) * (points[k + 1] - points[i + 1]) -
                (points[j + 1] - points[i + 1]) * (points[k] - points[i])
            if (cross < 0.002) return false
        }
        return true
    }

    internal fun polygonArea(q: List<Double>): Double {
        var sum = 0.0
        for (i in 0..3) {
            val j = (i + 1) % 4
            sum += q[i * 2] * q[j * 2 + 1] - q[j * 2] * q[i * 2 + 1]
        }
        return abs(sum) * 0.5
    }

    /** Rasterized IoU between two normalized [0..1] quads (used for candidate dedup & PRD §6 evaluation). */
    internal fun quadIoU(a: List<Double>, b: List<Double>, grid: Int = 64): Double {
        var inter = 0
        var union = 0
        for (y in 0 until grid) {
            val py = (y + 0.5) / grid
            for (x in 0 until grid) {
                val px = (x + 0.5) / grid
                val inA = pointInConvexQuad(px, py, a)
                val inB = pointInConvexQuad(px, py, b)
                if (inA && inB) inter++
                if (inA || inB) union++
            }
        }
        return if (union == 0) 0.0 else inter.toDouble() / union.toDouble()
    }

    private fun pointInConvexQuad(px: Double, py: Double, q: List<Double>): Boolean {
        for (i in 0..3) {
            val j = (i + 1) % 4
            val cross = (q[j * 2] - q[i * 2]) * (py - q[i * 2 + 1]) -
                (q[j * 2 + 1] - q[i * 2 + 1]) * (px - q[i * 2])
            if (cross < -1e-9) return false
        }
        return true
    }
}
