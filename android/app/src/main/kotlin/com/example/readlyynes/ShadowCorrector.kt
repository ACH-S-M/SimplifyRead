package com.example.readlyynes

import kotlin.math.*

/** Shadow reduction intensity matching PRD v2.2 §3.3 & §4.B. */
internal enum class ShadowMode(val code: Int) {
    OFF(0),
    AUTO(1),
    LIGHT(2),
    STRONG(3);

    companion object {
        fun fromCode(code: Int?): ShadowMode = entries.firstOrNull { it.code == code } ?: OFF
    }
}

internal enum class OutputKind {
    PDF_COLOR, // Image-only scans
    BOUNDARY,  // Internal page edge detection
    PDF_BW, OCR_PRINTED, HTR_BW
}

internal data class RiskBox(
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val reason: String
)

internal data class BackgroundField(
    val gridW: Int,
    val gridH: Int,
    val bgLinear: FloatArray,
    val shadowMap: FloatArray,
    val edgeMap: FloatArray,
    val protectMap: FloatArray,
    val targetWhite: Float,
    val reliable: Boolean,
    val shadowFraction: Float,
    val p10Ratio: Float
)

internal data class ShadowCorrectionResult(
    val field: BackgroundField,
    val appliedMode: ShadowMode,
    val fallbackApplied: Boolean,
    val riskRegions: List<RiskBox>
)

/**
 * Multi-scale local illumination estimator & linear-luminance shadow corrector.
 *
 * Implements PRD v2.2 §4.B:
 *  - Estimates local illumination B on a downscaled proxy excluding dark ink,
 *    high-chroma blocks (stamps, highlighters, logos), photos, and inverted dark headers.
 *  - Compares directional morphological closing with range-filtered background estimation
 *    to avoid halos/dark bands on sharp shadow boundaries.
 *  - Applies gain-clamped linear luminance correction:
 *      Y_out = clamp(Y * clamp(T / max(B, eps), 1, G), 0, 1)
 *    modulated by a continuous shadow map and color/header protection mask.
 *  - Upsamples B using edge-aware joint-bilateral interpolation guided by local
 *    bright-envelope luminance so sharp shadow steps stay crisp without ringing.
 */
internal object ShadowCorrector {
    private const val EPS = 0.03f
    private const val PROXY_MAX_SIDE = 384

    // Exact sRGB <-> linear luminance lookup tables.
    private val SRGB_TO_LIN = FloatArray(256) { i ->
        val c = i / 255f
        if (c <= 0.04045f) c / 12.92f else ((c + 0.055f) / 1.055f).toDouble().pow(2.4).toFloat()
    }

    private const val LIN_LUT_SIZE = 4096
    private val LIN_TO_SRGB = IntArray(LIN_LUT_SIZE + 1) { i ->
        val l = i.toFloat() / LIN_LUT_SIZE
        val s = if (l <= 0.0031308f) l * 12.92f else 1.055f * l.toDouble().pow(1.0 / 2.4).toFloat() - 0.055f
        (s * 255f).roundToInt().coerceIn(0, 255)
    }

    internal fun toLinear(channel: Int): Float = SRGB_TO_LIN[channel and 255]

    internal fun toSrgb(linear: Float): Int {
        val idx = (linear.coerceIn(0f, 1f) * LIN_LUT_SIZE).roundToInt()
        return LIN_TO_SRGB[idx]
    }

    internal fun linearLuminance(pixel: Int): Float {
        val r = SRGB_TO_LIN[(pixel ushr 16) and 255]
        val g = SRGB_TO_LIN[(pixel ushr 8) and 255]
        val b = SRGB_TO_LIN[pixel and 255]
        return 0.2126f * r + 0.7152f * g + 0.0722f * b
    }

    internal fun srgbChroma(pixel: Int): Float {
        val r = (pixel ushr 16) and 255
        val g = (pixel ushr 8) and 255
        val b = pixel and 255
        val hi = max(r, max(g, b))
        val lo = min(r, min(g, b))
        return (hi - lo) / 255f
    }

    internal fun srgbSaturation(pixel: Int): Float {
        val r = (pixel ushr 16) and 255
        val g = (pixel ushr 8) and 255
        val b = pixel and 255
        val hi = max(r, max(g, b))
        val lo = min(r, min(g, b))
        return if (hi <= 8) 0f else (hi - lo).toFloat() / hi.toFloat()
    }

    /**
     * Estimate illumination field B, continuous shadow map, shadow edge map,
     * and non-paper protection mask on a compact proxy grid.
     */
    fun estimateField(
        width: Int,
        height: Int,
        pixels: IntArray,
        cancelled: () -> Boolean = { false }
    ): BackgroundField {
        val longest = max(width, height).coerceAtLeast(1)
        val step = max(1, ceil(longest.toDouble() / PROXY_MAX_SIDE).toInt())
        val gw = max(1, (width + step - 1) / step)
        val gh = max(1, (height + step - 1) / step)
        val n = gw * gh

        val lum = FloatArray(n)
        val maxLum = FloatArray(n)
        val minLum = FloatArray(n)
        val chroma = FloatArray(n)
        val sat = FloatArray(n)
        val blownFrac = FloatArray(n)

        // Block-sample each proxy cell to capture local luminance, range, and colorfulness.
        for (gy in 0 until gh) {
            if ((gy and 15) == 0 && cancelled()) throw InterruptedException("cancelled")
            val y0 = gy * step
            val y1 = min(height, y0 + step)
            for (gx in 0 until gw) {
                val x0 = gx * step
                val x1 = min(width, x0 + step)
                var sumL = 0f
                var hiL = 0f
                var loL = 1f
                var sumC = 0f
                var sumS = 0f
                var blown = 0
                var count = 0
                var y = y0
                while (y < y1) {
                    val rowOff = y * width
                    var x = x0
                    while (x < x1) {
                        val p = pixels[rowOff + x]
                        val l = linearLuminance(p)
                        sumL += l
                        if (l > hiL) hiL = l
                        if (l < loL) loL = l
                        sumC += srgbChroma(p)
                        sumS += srgbSaturation(p)
                        val r = (p ushr 16) and 255
                        val g = (p ushr 8) and 255
                        val b = p and 255
                        if (r >= 253 && g >= 253 && b >= 253) blown++
                        count++
                        x += max(1, step / 2)
                    }
                    y += max(1, step / 2)
                }
                val idx = gy * gw + gx
                val inv = 1f / max(1, count)
                lum[idx] = sumL * inv
                maxLum[idx] = hiL
                minLum[idx] = loL
                chroma[idx] = sumC * inv
                sat[idx] = sumS * inv
                blownFrac[idx] = blown * inv
            }
        }

        // Scale 1 (stroke-bridging): directional 1D closings (H and V) on maxLum.
        // Taking max(closeH, closeV) bridges both horizontal and vertical thin strokes while
        // avoiding 2D square-structuring overshoot at axis-aligned phone shadow corners!
        val proxyLong = max(gw, gh)
        val rStroke = (proxyLong / 72).coerceIn(2, 6)
        val rMed = (proxyLong / 28).coerceIn(5, 14)

        val closeH = directionalClose(maxLum, gw, gh, rStroke, horizontal = true)
        val closeV = directionalClose(maxLum, gw, gh, rStroke, horizontal = false)
        val closeSmall = FloatArray(n) { i -> max(closeH[i], closeV[i]) }

        if (cancelled()) throw InterruptedException("cancelled")

        // Larger-scale closing for comparing morphological closing vs edge-preserving filter.
        val closeMedH = directionalClose(closeSmall, gw, gh, rMed, horizontal = true)
        val closeMedV = directionalClose(closeSmall, gw, gh, rMed, horizontal = false)
        val closeMed = FloatArray(n) { i -> min(closeMedH[i], closeMedV[i]) }

        // Detect non-paper regions:
        // 1) Colored stamps, highlighters, logos, colored table headers (elevated chroma/sat)
        // 2) Inverted dark headers (white text strokes flanked on BOTH opposite sides by dark fill!)
        //    Crucially, checking bi-directional dark flanks ensures monotonic sharp shadow edges
        //    are NEVER mistaken for dark headers!
        val protect = FloatArray(n)
        val headerSeeds = BooleanArray(n)
        val isBgSample = BooleanArray(n)
        val paperSamples = FloatArray(n)
        var paperCount = 0

        for (gy in 0 until gh) {
            val rowOff = gy * gw
            for (gx in 0 until gw) {
                val i = rowOff + gx
                val c = chroma[i]
                val s = sat[i]
                val l = lum[i]
                val cs = closeSmall[i]

                // Ink pixel test: noticeably darker than local stroke-closed paper.
                val isInk = (cs - l) > max(0.035f, cs * 0.14f)

                // Saturated color protection (stamps, highlighters, colored headers, logos).
                // Note: require chroma >= 0.085 alongside high sat so dark neutral shadows
                // (where tiny RGB rounding noise can raise sat) are NOT treated as colored!
                val colorProt = smoothStep(0.11f, 0.24f, c) * 0.90f +
                    (if (c >= 0.085f) smoothStep(0.28f, 0.50f, s) * 0.55f else 0f)

                // Bi-directional white-text-on-dark-header test:
                // Bright stroke (maxLum > 0.35) flanked on BOTH left & right OR top & bottom by dark fill (< 0.20).
                var whiteOnDark = false
                if (maxLum[i] > 0.35f) {
                    for (r in 1..3) {
                        val lL = lum[rowOff + max(0, gx - r)]
                        val lR = lum[rowOff + min(gw - 1, gx + r)]
                        val lU = lum[max(0, gy - r) * gw + gx]
                        val lD = lum[min(gh - 1, gy + r) * gw + gx]
                        if (max(lL, lR) < 0.20f || max(lU, lD) < 0.20f) {
                            whiteOnDark = true
                            break
                        }
                    }
                }
                if (whiteOnDark) {
                    headerSeeds[i] = true
                }

                val pVal = if (whiteOnDark) 1.0f else colorProt.coerceIn(0f, 1f)
                protect[i] = pVal

                val neutralPaper = !isInk && pVal < 0.25f && l > 0.015f
                isBgSample[i] = neutralPaper
                if (neutralPaper) {
                    paperSamples[paperCount++] = l
                }
            }
        }

        // Propagate dark-header protection from white-on-dark seeds & dark colored seeds across
        // contiguous dark header bars (capped to < 30% page area so shadows are never mis-flagged).
        propagateHeaderProtection(lum, chroma, protect, headerSeeds, isBgSample, gw, gh)

        // Dilate protection gently (radius 1) so borders of colored headers/stamps stay crisp.
        val protSmooth = boxBlur(protect, gw, gh, 1)
        for (i in 0 until n) {
            protect[i] = max(protect[i], protSmooth[i] * 0.85f).coerceIn(0f, 1f)
        }

        // Reliability & reference white T (92nd percentile of neutral paper background samples).
        val bgFraction = paperCount.toFloat() / n.toFloat()
        var targetWhite = 0.88f
        var reliable = false
        if (paperCount >= max(16, n / 12)) {
            val sorted = paperSamples.copyOf(paperCount)
            sorted.sort()
            val p92 = sorted[((paperCount - 1) * 0.92f).roundToInt()]
            val p10 = sorted[((paperCount - 1) * 0.10f).roundToInt()]
            // Target paper luminance in linear space (~0.86-0.94 corresponds to sRGB 238-248).
            targetWhite = max(p92, 0.72f).coerceIn(0.60f, 0.94f)
            reliable = bgFraction >= 0.12f && p92 >= 0.09f
            // Re-check if image is essentially all dark photo/black.
            if (p92 < 0.08f && p10 < 0.02f) reliable = false
        }

        if (cancelled()) throw InterruptedException("cancelled")

        // Range-weighted background filter on non-ink neutral pixels (edge-preserving!).
        // Prevents bright paper from bleeding across sharp shadow boundaries while smoothing noise.
        val bgFiltered = FloatArray(n)
        val bgWeight = FloatArray(n)
        val filterR = (proxyLong / 36).coerceIn(4, 10)
        val sigmaR = 0.085f
        val invTwoSigma2 = 1f / (2f * sigmaR * sigmaR)

        for (gy in 0 until gh) {
            if ((gy and 15) == 0 && cancelled()) throw InterruptedException("cancelled")
            val y0 = max(0, gy - filterR)
            val y1 = min(gh - 1, gy + filterR)
            for (gx in 0 until gw) {
                val idx = gy * gw + gx
                // Reference level: for neutral background pixels use their own luminance,
                // for ink pixels use stroke-closed paper luminance so we sample the matching side of any shadow edge!
                val refL = if (isBgSample[idx]) lum[idx] else closeSmall[idx]
                val x0 = max(0, gx - filterR)
                val x1 = min(gw - 1, gx + filterR)
                var wSum = 0f
                var vSum = 0f
                var y = y0
                while (y <= y1) {
                    val rowOff = y * gw
                    var x = x0
                    while (x <= x1) {
                        val j = rowOff + x
                        if (isBgSample[j]) {
                            val d = lum[j] - refL
                            val w = exp(-(d * d) * invTwoSigma2)
                            wSum += w
                            vSum += w * lum[j]
                        }
                        x += 2
                    }
                    y += 2
                }
                bgWeight[idx] = wSum
                bgFiltered[idx] = if (wSum > 0.15f) vSum / wSum else closeSmall[idx]
            }
        }

        // Blend filtered background and morphological closing conservatively:
        //  - Where range-filter has solid neutral-paper support (wSum >= 1.5), prefer bgFiltered
        //    (noise-free, zero overshoot on sharp shadow edges).
        //  - Inside dense text / protected headers, interpolate smoothly from reliable neighbors
        //    or conservative min(closeSmall, closeMed) so B never overshoots and never dips into dark headers.
        val bg = FloatArray(n)
        val coarseNeutral = interpolateNeutralBackground(bgFiltered, isBgSample, protect, gw, gh, rMed)
        for (i in 0 until n) {
            val alpha = (bgWeight[i] / 2.5f).coerceIn(0f, 1f)
            val est = if (protect[i] > 0.35f) {
                // Inside stamps/colored headers/logos, use the surrounding paper illumination
                // instead of the header's own dark color so colored blocks are NOT whitened (A06).
                val pBlend = ((protect[i] - 0.35f) / 0.40f).coerceIn(0f, 1f)
                val localEst = bgFiltered[i] * alpha + min(closeSmall[i], closeMed[i]) * (1f - alpha)
                localEst * (1f - pBlend) + max(localEst, coarseNeutral[i]) * pBlend
            } else {
                val closeEst = if (isBgSample[i]) min(closeSmall[i], max(lum[i], closeMed[i])) else closeSmall[i]
                bgFiltered[i] * alpha + closeEst * (1f - alpha)
            }
            bg[i] = est.coerceIn(0.01f, 1f)
        }

        // Compute continuous shadow map S(x,y) in [0, 1] and background gradient edgeMap.
        val shadowMap = FloatArray(n)
        val edgeMap = FloatArray(n)
        var shadowedPixels = 0
        val ratios = FloatArray(n)
        var ratioCount = 0

        for (gy in 0 until gh) {
            for (gx in 0 until gw) {
                val idx = gy * gw + gx
                val ratio = (bg[idx] / max(targetWhite, EPS)).coerceIn(0f, 1f)
                val sLevel = ((1f - ratio) / 0.78f).coerceIn(0f, 1f)
                shadowMap[idx] = sLevel
                if (protect[idx] < 0.35f) {
                    ratios[ratioCount++] = ratio
                    if (ratio < 0.80f) shadowedPixels++
                }
                val l = bg[gy * gw + max(0, gx - 1)]
                val r = bg[gy * gw + min(gw - 1, gx + 1)]
                val u = bg[max(0, gy - 1) * gw + gx]
                val d = bg[min(gh - 1, gy + 1) * gw + gx]
                edgeMap[idx] = hypot((r - l).toDouble(), (d - u).toDouble()).toFloat()
            }
        }

        // Gentle smoothing of shadowMap only across small transitions to prevent banding.
        val smoothShadow = edgeAwareSmooth(shadowMap, bg, gw, gh, 0.08f)
        for (i in 0 until n) shadowMap[i] = smoothShadow[i]

        val p10Ratio = if (ratioCount > 0) {
            val copy = ratios.copyOf(ratioCount)
            copy.sort()
            copy[((ratioCount - 1) * 0.10f).roundToInt()]
        } else 1f
        val shadowFraction = if (ratioCount > 0) shadowedPixels.toFloat() / ratioCount.toFloat() else 0f

        return BackgroundField(
            gridW = gw,
            gridH = gh,
            bgLinear = bg,
            shadowMap = shadowMap,
            edgeMap = edgeMap,
            protectMap = protect,
            targetWhite = targetWhite,
            reliable = reliable,
            shadowFraction = shadowFraction,
            p10Ratio = p10Ratio
        )
    }

    /** All candidates start from the same unfiltered pixels, including retries. */
    @JvmOverloads
    fun process(
        width: Int,
        height: Int,
        sourcePixels: IntArray,
        destPixels: IntArray,
        mode: ShadowMode,
        outputKind: OutputKind,
        precomputedField: BackgroundField? = null,
        cancelled: () -> Boolean = { false },
        locked: List<RiskBox> = emptyList()
    ): ShadowCorrectionResult {
        val src = if (sourcePixels === destPixels) sourcePixels.clone() else sourcePixels
        val field = precomputedField ?: estimateField(width, height, src, cancelled)
        val risks = StrokeGuard.detectSourceRiskRegions(width, height, src, field, cancelled)
        val applied = if (field.reliable) mode else ShadowMode.OFF
        if (outputKind == OutputKind.PDF_BW || outputKind == OutputKind.OCR_PRINTED ||
            outputKind == OutputKind.HTR_BW
        ) {
            // One source-derived mask for preview, PDF and every recognition pass.
            // Restoring original RGB pixels after this step would break the binary invariant.
            val threshold = when (applied) {
                ShadowMode.OFF -> 15
                ShadowMode.LIGHT -> 13
                ShadowMode.AUTO -> if (field.shadowFraction > 0.08f) 17 else 15
                ShadowMode.STRONG -> 20
            }
            val restored = PaperContrast(width, height).binarize(src, destPixels, threshold, locked, cancelled)
            return ShadowCorrectionResult(field, applied, restored.isNotEmpty(), mergeRiskBoxes(risks + restored))
        }
        val params = paramsFor(applied, field)
        val unchanged = applied == ShadowMode.OFF || params.strength <= 0.02f
        if (unchanged) {
            renderUnchanged(width, height, src, destPixels, outputKind, cancelled)
        } else {
            applyPass(width, height, src, destPixels, field, params, outputKind, cancelled)
        }
        StrokeGuard.restore(width, height, src, destPixels, locked, cancelled)
        val loss = if (unchanged && outputKind == OutputKind.PDF_COLOR)
            emptyList() else StrokeGuard.damagedLines(width, height, src, destPixels, cancelled)
        var restore = loss
        if (loss.isNotEmpty() && (applied == ShadowMode.AUTO || applied == ShadowMode.STRONG)) {
            val light = paramsFor(ShadowMode.LIGHT, field)
            for (band in loss) {
                applyPass(width, height, src, destPixels, field, light, outputKind, cancelled, band.top, band.bottom)
            }
            StrokeGuard.restore(width, height, src, destPixels, locked, cancelled)
            restore = StrokeGuard.damagedLines(width, height, src, destPixels, cancelled)
        }
        StrokeGuard.restore(width, height, src, destPixels, restore, cancelled)
        return ShadowCorrectionResult(field, applied, loss.isNotEmpty(), mergeRiskBoxes(risks + loss + restore))
    }

    private data class ModeParams(
        val maxGainG: Float,
        val strength: Float,
        val contrastLift: Float,
        val noiseFloor: Float
    )

    private fun paramsFor(mode: ShadowMode, field: BackgroundField): ModeParams {
        // Calibrated in true linear luminance space [0, 1] where a 3-stop phone shadow
        // (sRGB 244 -> 82) is ~10x linear drop (0.90 -> 0.084).
        return when (mode) {
            ShadowMode.OFF -> ModeParams(1f, 0f, 0f, 0f)
            ShadowMode.LIGHT -> ModeParams(
                maxGainG = 6.5f,
                strength = 0.72f,
                contrastLift = 0.04f,
                noiseFloor = 0.025f
            )
            ShadowMode.AUTO -> {
                // Smoothly scale strength based on detected shadow coverage & depth.
                val depth = (1f - field.p10Ratio).coerceIn(0f, 1f)
                val need = max(
                    smoothStep(0.03f, 0.14f, field.shadowFraction),
                    smoothStep(0.14f, 0.34f, depth)
                )
                ModeParams(
                    maxGainG = 3.5f + 8.5f * need,
                    strength = 0.95f * need,
                    contrastLift = 0.08f * need,
                    noiseFloor = 0.030f
                )
            }
            ShadowMode.STRONG -> ModeParams(
                maxGainG = 14.0f,
                strength = 1.0f,
                contrastLift = 0.14f,
                noiseFloor = 0.035f
            )
        }
    }

    private fun renderUnchanged(
        width: Int,
        height: Int,
        src: IntArray,
        dst: IntArray,
        kind: OutputKind,
        cancelled: () -> Boolean
    ) {
        val total = width * height
        when (kind) {
            OutputKind.PDF_COLOR -> {
                if (src !== dst) src.copyInto(dst, 0, 0, total)
            }
            OutputKind.BOUNDARY -> {
                for (i in 0 until total) {
                    if ((i and 65535) == 0 && cancelled()) throw InterruptedException("cancelled")
                    val p = src[i]
                    val gray = (77 * ((p ushr 16) and 255) + 150 * ((p ushr 8) and 255) + 29 * (p and 255)) ushr 8
                    dst[i] = -0x1000000 or (gray * 0x010101)
                }
            }
            else -> error("Binary output must use PaperContrast")
        }
    }

    private fun applyPass(
        width: Int,
        height: Int,
        src: IntArray,
        dst: IntArray,
        field: BackgroundField,
        params: ModeParams,
        kind: OutputKind,
        cancelled: () -> Boolean,
        firstRow: Int = 0,
        endRow: Int = height
    ) {
        val gw = field.gridW
        val gh = field.gridH
        val bg = field.bgLinear
        val smap = field.shadowMap
        val pmap = field.protectMap
        val targetT = field.targetWhite
        val maxG = params.maxGainG
        val baseStrength = params.strength
        val step = max(1, ceil(max(width, height).toDouble() / PROXY_MAX_SIDE).toInt())

        // Precompute bi-directional bright-envelope guide per pixel:
        //   yGuide = max(yLin, max(min(leftMax, rightMax), min(upMax, downMax)))
        // Why:
        //  - Inside a thin ink stroke (vertical, horizontal, or diagonal), BOTH opposite flanks
        //    see local paper -> yGuide = local paper -> ink stays crisp!
        //  - 1 px inside a sharp shadow edge (at ANY angle 0..90 deg), one flank is still dark
        //    -> min(flankA, flankB) = dark -> ZERO dark halo/fringe along sharp shadow boundaries!
        val rowLum = FloatArray(width)
        val rowGuide = FloatArray(width)
        val sigmaGuide = 0.09f
        val invTwoSigma2 = 1f / (2f * sigmaGuide * sigmaGuide)
        val gr = 4

        for (y in firstRow until endRow) {
            if ((y and 31) == 0 && cancelled()) throw InterruptedException("cancelled")
            val rowOff = y * width
            for (x in 0 until width) {
                rowLum[x] = linearLuminance(src[rowOff + x])
            }
            val yUp1 = max(0, y - 2) * width
            val yUp2 = max(0, y - gr) * width
            val yDn1 = min(height - 1, y + 2) * width
            val yDn2 = min(height - 1, y + gr) * width
            for (x in 0 until width) {
                val c = rowLum[x]
                val lMax = max(rowLum[max(0, x - 2)], rowLum[max(0, x - gr)])
                val rMax = max(rowLum[min(width - 1, x + 2)], rowLum[min(width - 1, x + gr)])
                val uMax = max(linearLuminance(src[yUp1 + x]), linearLuminance(src[yUp2 + x]))
                val dMax = max(linearLuminance(src[yDn1 + x]), linearLuminance(src[yDn2 + x]))
                rowGuide[x] = max(c, max(min(lMax, rMax), min(uMax, dMax)))
            }

            // Proxy Y coordinates & fractional weight.
            val fy = (y.toFloat() / step - 0.5f).coerceIn(0f, (gh - 1).toFloat())
            val gy0 = floor(fy).toInt().coerceIn(0, gh - 1)
            val gy1 = min(gh - 1, gy0 + 1)
            val wy1 = fy - gy0
            val wy0 = 1f - wy1
            val row0 = gy0 * gw
            val row1 = gy1 * gw

            for (x in 0 until width) {
                val p = src[rowOff + x]
                val yLin = rowLum[x]
                val yGuide = rowGuide[x]

                val fx = (x.toFloat() / step - 0.5f).coerceIn(0f, (gw - 1).toFloat())
                val gx0 = floor(fx).toInt().coerceIn(0, gw - 1)
                val gx1 = min(gw - 1, gx0 + 1)
                val wx1 = fx - gx0
                val wx0 = 1f - wx1

                val i00 = row0 + gx0
                val i10 = row0 + gx1
                val i01 = row1 + gx0
                val i11 = row1 + gx1

                val b00 = bg[i00]
                val b10 = bg[i10]
                val b01 = bg[i01]
                val b11 = bg[i11]

                // Joint-bilateral upsampling of B(x,y) to keep sharp shadow edges crisp (zero halo).
                val d00 = yGuide - b00
                val d10 = yGuide - b10
                val d01 = yGuide - b01
                val d11 = yGuide - b11

                val jb00 = (wx0 * wy0) * exp(-(d00 * d00) * invTwoSigma2)
                val jb10 = (wx1 * wy0) * exp(-(d10 * d10) * invTwoSigma2)
                val jb01 = (wx0 * wy1) * exp(-(d01 * d01) * invTwoSigma2)
                val jb11 = (wx1 * wy1) * exp(-(d11 * d11) * invTwoSigma2)
                val jbSum = jb00 + jb10 + jb01 + jb11

                val bFull: Float
                val sFull: Float
                val protFull: Float
                if (jbSum > 1e-4f) {
                    val inv = 1f / jbSum
                    bFull = (jb00 * b00 + jb10 * b10 + jb01 * b01 + jb11 * b11) * inv
                    sFull = (jb00 * smap[i00] + jb10 * smap[i10] + jb01 * smap[i01] + jb11 * smap[i11]) * inv
                    protFull = (jb00 * pmap[i00] + jb10 * pmap[i10] + jb01 * pmap[i01] + jb11 * pmap[i11]) * inv
                } else {
                    bFull = wx0 * wy0 * b00 + wx1 * wy0 * b10 + wx0 * wy1 * b01 + wx1 * wy1 * b11
                    sFull = wx0 * wy0 * smap[i00] + wx1 * wy0 * smap[i10] + wx0 * wy1 * smap[i01] + wx1 * wy1 * smap[i11]
                    protFull = wx0 * wy0 * pmap[i00] + wx1 * wy0 * pmap[i10] + wx0 * wy1 * pmap[i01] + wx1 * wy1 * pmap[i11]
                }

                // Exact PRD §4.B core formula:
                //   Y_hasil = clamp(Y * clamp(T / max(B, eps), 1, G), 0, 1)
                val rawGain = (targetT / max(bFull, EPS)).coerceIn(1f, maxG)

                // Modulate gain smoothly by shadow map (continuous) & color/header protection.
                // Protected regions (stamps, logos, dark headers, highlighters) still receive
                // gentle ambient illumination recovery (up to ~1.45x) without bleaching!
                val shadowMod = 0.20f + 0.80f * smoothStep(0.02f, 0.28f, sFull)
                val gainScale = baseStrength * shadowMod
                val fullGain = 1f + (rawGain - 1f) * gainScale
                val protectedGain = min(fullGain, 1.35f)
                val effGain = fullGain * (1f - protFull) + protectedGain * protFull

                var yOut = (yLin * effGain).coerceIn(0f, 1f)

                // Soft paper cleanup for neutral near-paper pixels (reduces amplified sensor noise
                // in deep shade WITHOUT erasing thin pencil strokes!).
                // A pixel whose reflectance R = yLin / max(bFull, EPS) is very close to 1.0 (within noiseFloor)
                // is smoothed gently toward target paper brightness, while ink (R < 0.88) keeps full contrast!
                if (protFull < 0.35f && baseStrength > 0.1f) {
                    val refl = yLin / max(bFull, EPS)
                    val paperProb = smoothStep(1f - params.noiseFloor * 2.2f, 1f - params.noiseFloor * 0.4f, refl)
                    val cleanTarget = max(yOut, targetT)
                    // Only gently pull paper noise up; never touch ink reflectance below ~0.92.
                    yOut = yOut + (cleanTarget - yOut) * paperProb * (0.45f * baseStrength) * (1f - protFull)

                    // Subtle ink deepening for crisp readability on OCR/BW/strong modes without clipping thin strokes.
                    if (params.contrastLift > 0f && refl < 0.82f) {
                        val inkWeight = smoothStep(0.82f, 0.35f, refl) * (1f - protFull)
                        val lift = params.contrastLift * 0.75f
                        yOut = (yOut * (1f - lift * inkWeight)).coerceIn(0f, 1f)
                    }
                }

                dst[rowOff + x] = when (kind) {
                    OutputKind.PDF_COLOR -> applyLuminancePreservingColor(p, yLin, yOut, effGain)
                    OutputKind.BOUNDARY -> {
                        val g = toSrgb(yOut)
                        -0x1000000 or (g * 0x010101)
                    }
                    else -> error("Binary output must use PaperContrast")
                }
            }
        }
    }

    private fun applyLuminancePreservingColor(pixel: Int, yLin: Float, yOut: Float, fallbackGain: Float): Int {
        val rLin = SRGB_TO_LIN[(pixel ushr 16) and 255]
        val gLin = SRGB_TO_LIN[(pixel ushr 8) and 255]
        val bLin = SRGB_TO_LIN[pixel and 255]
        val ratio = if (yLin > 1e-4f) yOut / yLin else fallbackGain
        val rNew = rLin * ratio
        val gNew = gLin * ratio
        val bNew = bLin * ratio
        // Soft highlight desaturation only when a channel exceeds 1.0 to avoid hue shifts on bright paper.
        val peak = max(rNew, max(gNew, bNew))
        val rFinal: Float
        val gFinal: Float
        val bFinal: Float
        if (peak > 1f) {
            val excess = ((peak - 1f) / peak).coerceIn(0f, 1f)
            val scale = 1f / peak
            rFinal = (rNew * scale) * (1f - excess) + yOut * excess
            gFinal = (gNew * scale) * (1f - excess) + yOut * excess
            bFinal = (bNew * scale) * (1f - excess) + yOut * excess
        } else {
            rFinal = rNew
            gFinal = gNew
            bFinal = bNew
        }
        val r = toSrgb(rFinal)
        val g = toSrgb(gFinal)
        val b = toSrgb(bFinal)
        return -0x1000000 or (r shl 16) or (g shl 8) or b
    }

    private fun directionalClose(
        src: FloatArray,
        w: Int,
        h: Int,
        radius: Int,
        horizontal: Boolean
    ): FloatArray {
        val out = src.copyOf()
        val length = if (horizontal) w else h
        val pos = IntArray(length)
        val vals = FloatArray(length)
        val temp = FloatArray(length)
        for (maximum in listOf(true, false)) {
            if (horizontal) {
                for (y in 0 until h) {
                    sweep1D(out, y * w, 1, w, radius, maximum, pos, vals, temp)
                }
            } else {
                for (x in 0 until w) {
                    sweep1D(out, x, w, h, radius, maximum, pos, vals, temp)
                }
            }
        }
        return out
    }

    private fun sweep1D(
        buf: FloatArray,
        start: Int,
        stride: Int,
        length: Int,
        radius: Int,
        maximum: Boolean,
        pos: IntArray,
        vals: FloatArray,
        temp: FloatArray
    ) {
        var head = 0
        var tail = 0
        var next = 0
        for (i in 0 until length) {
            while (head < tail && pos[head] < i - radius) head++
            while (next < length && next <= i + radius) {
                val v = buf[start + next * stride]
                val key = if (maximum) v else -v
                while (head < tail && vals[tail - 1] <= key) tail--
                pos[tail] = next
                vals[tail] = key
                tail++
                next++
            }
            temp[i] = if (maximum) vals[head] else -vals[head]
        }
        for (i in 0 until length) {
            buf[start + i * stride] = temp[i]
        }
    }

    private fun boxBlur(src: FloatArray, w: Int, h: Int, r: Int): FloatArray {
        val tmp = FloatArray(w * h)
        val out = FloatArray(w * h)
        for (y in 0 until h) {
            val off = y * w
            for (x in 0 until w) {
                val x0 = max(0, x - r)
                val x1 = min(w - 1, x + r)
                var s = 0f
                for (xx in x0..x1) s += src[off + xx]
                tmp[off + x] = s / (x1 - x0 + 1)
            }
        }
        for (x in 0 until w) {
            for (y in 0 until h) {
                val y0 = max(0, y - r)
                val y1 = min(h - 1, y + r)
                var s = 0f
                for (yy in y0..y1) s += tmp[yy * w + x]
                out[y * w + x] = s / (y1 - y0 + 1)
            }
        }
        return out
    }

    /**
     * Propagate header/banner protection from white-on-dark text seeds (and dark colored blocks)
     * across contiguous dark header pixels (capped to < 30% page area per component so shadows
     * are never mistaken for headers).
     */
    private fun propagateHeaderProtection(
        lum: FloatArray,
        chroma: FloatArray,
        protect: FloatArray,
        headerSeeds: BooleanArray,
        isBgSample: BooleanArray,
        w: Int,
        h: Int
    ) {
        val total = w * h
        val maxComp = (total * 0.30f).toInt()
        val visited = BooleanArray(total)
        val queue = IntArray(total)
        val dx = intArrayOf(-1, 1, 0, 0)
        val dy = intArrayOf(0, 0, -1, 1)

        val seeds = ArrayList<Int>()
        for (y in 0 until h) {
            for (x in 0 until w) {
                val idx = y * w + x
                if (headerSeeds[idx]) {
                    for (d in 0..3) {
                        val nx = x + dx[d]
                        val ny = y + dy[d]
                        if (nx in 0 until w && ny in 0 until h) {
                            val ni = ny * w + nx
                            if (lum[ni] < 0.22f) seeds.add(ni)
                        }
                    }
                } else if (protect[idx] >= 0.55f && lum[idx] < 0.22f) {
                    seeds.add(idx)
                }
            }
        }

        for (start in seeds) {
            if (visited[start]) continue
            var head = 0
            var tail = 0
            visited[start] = true
            queue[tail++] = start
            val seedL = lum[start]
            var overflow = false
            var chromaSum = 0f
            var minX = w; var maxX = 0; var minY = h; var maxY = 0
            while (head < tail) {
                val idx = queue[head++]
                val x = idx % w
                val y = idx / w
                if (x < minX) minX = x
                if (x > maxX) maxX = x
                if (y < minY) minY = y
                if (y > maxY) maxY = y
                chromaSum += chroma[idx]
                for (d in 0..3) {
                    val nx = x + dx[d]
                    val ny = y + dy[d]
                    if (nx !in 0 until w || ny !in 0 until h) continue
                    val ni = ny * w + nx
                    if (visited[ni]) continue
                    if (lum[ni] < 0.22f && abs(lum[ni] - seedL) < 0.08f) {
                        visited[ni] = true
                        queue[tail++] = ni
                        if (tail > maxComp) {
                            overflow = true
                            break
                        }
                    }
                }
                if (overflow) break
            }
            val meanChroma = chromaSum / max(1, tail)
            // Count white-on-dark letter seeds STRICTLY INSIDE the dark component's bounding box
            // so exterior paper/text touching a pitch-black occlusion (A07) is never counted!
            var interiorWhiteSeeds = 0
            if (!overflow && meanChroma < 0.085f && maxX - minX >= 4 && maxY - minY >= 4) {
                for (yy in (minY + 2)..(maxY - 2)) {
                    val rowOff = yy * w
                    for (xx in (minX + 2)..(maxX - 2)) {
                        if (headerSeeds[rowOff + xx]) interiorWhiteSeeds++
                    }
                }
            }
            val isGenuineHeader = !overflow && (meanChroma >= 0.085f || interiorWhiteSeeds >= 6)
            if (isGenuineHeader) {
                for (k in 0 until tail) {
                    val idx = queue[k]
                    protect[idx] = max(protect[idx], 0.90f)
                    isBgSample[idx] = false
                }
            }
        }
    }

    /** Coarse interpolation of illumination from neutral paper samples for protected blocks. */
    private fun interpolateNeutralBackground(
        bgFiltered: FloatArray,
        isBgSample: BooleanArray,
        protect: FloatArray,
        w: Int,
        h: Int,
        radius: Int
    ): FloatArray {
        val r = max(8, radius * 2)
        val out = bgFiltered.copyOf()
        for (y in 0 until h) {
            for (x in 0 until w) {
                val idx = y * w + x
                if (protect[idx] <= 0.35f) continue
                val y0 = max(0, y - r)
                val y1 = min(h - 1, y + r)
                val x0 = max(0, x - r)
                val x1 = min(w - 1, x + r)
                var sum = 0f
                var cnt = 0
                var yy = y0
                while (yy <= y1) {
                    val off = yy * w
                    var xx = x0
                    while (xx <= x1) {
                        val j = off + xx
                        if (isBgSample[j] && protect[j] < 0.2f) {
                            sum += bgFiltered[j]
                            cnt++
                        }
                        xx += 3
                    }
                    yy += 3
                }
                if (cnt > 0) out[idx] = sum / cnt
            }
        }
        return out
    }

    private fun edgeAwareSmooth(
        src: FloatArray,
        guide: FloatArray,
        w: Int,
        h: Int,
        sigma: Float
    ): FloatArray {
        val out = FloatArray(w * h)
        val inv = 1f / (2f * sigma * sigma)
        for (y in 0 until h) {
            val y0 = max(0, y - 2)
            val y1 = min(h - 1, y + 2)
            for (x in 0 until w) {
                val idx = y * w + x
                val g0 = guide[idx]
                val x0 = max(0, x - 2)
                val x1 = min(w - 1, x + 2)
                var ws = 0f
                var vs = 0f
                for (yy in y0..y1) {
                    val off = yy * w
                    for (xx in x0..x1) {
                        val j = off + xx
                        val d = guide[j] - g0
                        val wt = exp(-(d * d) * inv)
                        ws += wt
                        vs += wt * src[j]
                    }
                }
                out[idx] = if (ws > 0f) vs / ws else src[idx]
            }
        }
        return out
    }

    private fun smoothStep(edge0: Float, edge1: Float, x: Float): Float {
        val t = ((x - edge0) / max(1e-5f, edge1 - edge0)).coerceIn(0f, 1f)
        return t * t * (3f - 2f * t)
    }

    internal fun mergeRiskBoxes(boxes: List<RiskBox>): List<RiskBox> {
        if (boxes.size <= 1) return boxes
        val result = mutableListOf<RiskBox>()
        for (box in boxes) {
            val existing = result.indexOfFirst { r ->
                r.left <= box.right + 12 && r.right >= box.left - 12 &&
                    r.top <= box.bottom + 12 && r.bottom >= box.top - 12 &&
                    r.reason == box.reason
            }
            if (existing >= 0) {
                val e = result[existing]
                result[existing] = RiskBox(
                    min(e.left, box.left),
                    min(e.top, box.top),
                    max(e.right, box.right),
                    max(e.bottom, box.bottom),
                    e.reason
                )
            } else {
                result.add(box)
            }
        }
        return result
    }
}
