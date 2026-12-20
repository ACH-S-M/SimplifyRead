package com.example.readlyynes

import kotlin.math.*

internal data class WordDetection(
    val text: String,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val block: Int = 0,
    val line: Int = 0,
    val needsReview: Boolean = false,
    val note: String? = null,
    val alternative: String? = null
)

/**
 * Reconciles OCR results against the working source & optional LIGHT-correction pass
 * (PRD v2.2 §4.C, §4.D, A03, A04, A07).
 *
 * Rules enforced:
 *  1. Reject hallucinated characters on blank shadowed paper/margins when the working source
 *     has no bi-directional ink stroke evidence inside the box (A03).
 *  2. NEVER discard words merely because they sit inside a shaded region (real shaded words
 *     have genuine bi-directional stroke valleys below local shaded background!).
 *  3. NEVER pick a version merely because it emits more characters.
 *  4. When Normal and Light disagree on text (especially digits/punctuation like 10.0.0.0/24),
 *     keep a single merged result per box and mark `needsReview = true` ("Perlu diperiksa").
 *  5. Never stack duplicate results for the same spatial area.
 */
internal object OcrQualityGuard {

    /**
     * Check whether a page warrants running the secondary LIGHT comparison pass.
     * Avoids extra latency on evenly-lit clean pages with zero shadow edges or risk regions.
     */
    fun shouldCompareWithLight(
        normalWords: List<WordDetection>,
        field: BackgroundField,
        riskRegions: List<RiskBox>,
        width: Int,
        height: Int
    ): Boolean {
        if (!field.reliable) return false
        if (riskRegions.isNotEmpty()) return true
        if (field.shadowFraction >= 0.08f) return true
        // Also compare if any detected word lies near a steep illumination edge.
        for (word in normalWords) {
            val gx = (((word.left + word.right) * 0.5f / width) * field.gridW).toInt().coerceIn(0, field.gridW - 1)
            val gy = (((word.top + word.bottom) * 0.5f / height) * field.gridH).toInt().coerceIn(0, field.gridH - 1)
            if (field.edgeMap[gy * field.gridW + gx] > 0.12f || field.shadowMap[gy * field.gridW + gx] > 0.25f) {
                return true
            }
        }
        return false
    }

    /**
     * Filter single-pass OCR results (e.g., mode OFF or bright evenly-lit page) using
     * source stroke verification for shadow-edge false positives and risk-region flagging.
     */
    fun filterSinglePass(
        words: List<WordDetection>,
        width: Int,
        height: Int,
        sourcePixels: IntArray,
        field: BackgroundField,
        riskRegions: List<RiskBox>
    ): List<WordDetection> {
        val out = mutableListOf<WordDetection>()
        for (w in words) {
            val ev = StrokeGuard.inspectBoxEvidence(width, height, sourcePixels, field, w.left, w.top, w.right, w.bottom)
            if (isFalseShadowArtifact(w, ev)) continue
            val inRisk = overlapsAnyRisk(w, riskRegions)
            val lowContrast = ev.shadowLevel > 0.35f && ev.meanStrokeContrast < 0.24f
            val review = w.needsReview || inRisk || lowContrast
            val note = when {
                inRisk -> "Area kurang jelas"
                lowContrast -> "Kontras rendah di bayangan"
                else -> w.note
            }
            out.add(w.copy(needsReview = review, note = note))
        }
        return deduplicate(out)
    }

    /**
     * Reconcile Normal-correction and Light-correction word lists (PRD §4.D).
     */
    fun reconcile(
        normalWords: List<WordDetection>,
        lightWords: List<WordDetection>,
        width: Int,
        height: Int,
        sourcePixels: IntArray,
        field: BackgroundField,
        riskRegions: List<RiskBox>
    ): List<WordDetection> {
        val matchedLight = BooleanArray(lightWords.size)
        val merged = mutableListOf<WordDetection>()

        for (nw in normalWords) {
            val ev = StrokeGuard.inspectBoxEvidence(width, height, sourcePixels, field, nw.left, nw.top, nw.right, nw.bottom)
            var bestIdx = -1
            var bestIoU = 0.0
            for (j in lightWords.indices) {
                if (matchedLight[j]) continue
                val iou = boxIoU(nw, lightWords[j])
                if (iou > bestIoU) {
                    bestIoU = iou
                    bestIdx = j
                }
            }

            val inRisk = overlapsAnyRisk(nw, riskRegions)

            if (bestIdx >= 0 && bestIoU >= 0.30) {
                matchedLight[bestIdx] = true
                val lw = lightWords[bestIdx]

                // Even if both passes saw something along a sharp shadow edge, drop if there are zero real strokes!
                if (isFalseShadowArtifact(nw, ev) && isFalseShadowArtifact(lw, ev)) continue

                val nNorm = nw.text.trim()
                val lNorm = lw.text.trim()

                if (nNorm == lNorm) {
                    // Stable agreement across both versions!
                    val flag = inRisk || (ev.shadowEdgeStrength > 0.20f && ev.meanStrokeContrast < 0.22f)
                    merged.add(
                        nw.copy(
                            needsReview = nw.needsReview || flag,
                            note = if (inRisk) "Area kurang jelas" else nw.note
                        )
                    )
                } else {
                    // Conflict between Normal and Light (e.g. "10.0.0.0/24" vs "10000/24", A04):
                    // Do NOT blindly choose the longer string!
                    // Choose the more plausible candidate for the local shadow regime and ALWAYS flag "Perlu diperiksa".
                    val pickLight = shouldPreferLightOnConflict(nNorm, lNorm, ev)
                    val chosen = if (pickLight) lw else nw
                    val alt = if (pickLight) nNorm else lNorm
                    merged.add(
                        chosen.copy(
                            block = nw.block,
                            line = nw.line,
                            needsReview = true,
                            alternative = alt,
                            note = "Periksa teks (alternatif: $alt)"
                        )
                    )
                }
            } else {
                // Detected ONLY in Normal pass.
                if (isFalseShadowArtifact(nw, ev)) continue
                // Real stroke recovered from deep shadow that Light missed: keep it, but mark for review if marginal.
                val strongStroke = ev.valleyCount >= 5 && ev.strokeFraction >= 0.015f
                if (!strongStroke && ev.shadowEdgeStrength > 0.12f) continue
                val review = inRisk || ev.shadowEdgeStrength > 0.14f || !strongStroke || isSymbolOnly(nw.text)
                merged.add(
                    nw.copy(
                        needsReview = nw.needsReview || review,
                        note = when {
                            inRisk -> "Area kurang jelas"
                            review -> "Periksa hasil di area bayangan"
                            else -> nw.note
                        }
                    )
                )
            }
        }

        // Check words detected ONLY in Light pass (Normal may have over-cleaned thin strokes!).
        for (j in lightWords.indices) {
            if (matchedLight[j]) continue
            val lw = lightWords[j]
            val ev = StrokeGuard.inspectBoxEvidence(width, height, sourcePixels, field, lw.left, lw.top, lw.right, lw.bottom)
            if (isFalseShadowArtifact(lw, ev)) continue
            // Only recover if working source truly has clear ink strokes here (not noise)
            // AND it doesn't duplicate an already kept word.
            if (ev.valleyCount >= 4 && ev.strokeFraction >= 0.012f &&
                merged.none { boxIoU(it, lw) >= 0.30 }
            ) {
                merged.add(
                    lw.copy(
                        needsReview = true,
                        note = "Dipulihkan dari koreksi ringan"
                    )
                )
            }
        }

        return deduplicate(merged)
    }

    /**
     * Decide whether a detection is a false artifact caused by a shadow edge on blank paper (A03).
     * Never discards a word merely because it is in shadow — only rejects when physical
     * bi-directional stroke evidence on the working source is absent!
     */
    internal fun isFalseShadowArtifact(word: WordDetection, ev: StrokeGuard.BoxEvidence): Boolean {
        val text = word.text.trim()
        if (text.isEmpty()) return true

        // Real text (even thin pencil or tiny punctuation in deep shade) produces bi-directional
        // dark stroke valleys on the working source. A sharp shadow step on blank paper produces ~0 valleys!
        if (ev.valleyCount <= 1 && ev.strokeFraction < 0.004f) {
            return true
        }

        // Single-bar / noise-glyph hallucinations along a steep shadow edge (e.g., "|", "I", "l", "/", "-", "_", ".").
        if (ev.shadowEdgeStrength > 0.10f && isShadowLineGlyph(text) && ev.strokeFraction < 0.018f) {
            return true
        }

        // Very weak stroke fraction right on a strong shadow edge -> shadow boundary artifact.
        if (ev.shadowEdgeStrength > 0.16f && ev.valleyCount < 4 && ev.strokeFraction < 0.010f) {
            return true
        }

        return false
    }

    // Compare with unfiltered OCR. A missing or split token must remain visible
    // to the reviewer without overlaying two versions of the same area.
    fun compareReference(
        words: List<WordDetection>, reference: List<WordDetection>, width: Int, height: Int,
        source: IntArray, field: BackgroundField
    ): List<WordDetection> {
        val clean = filterSinglePass(reference, width, height, source, field, emptyList())
        val used = BooleanArray(clean.size)
        val result = words.map { word ->
            val matches = clean.indices.filter { boxIoU(word, clean[it]) >= 0.15 }
            for (j in matches) used[j] = true
            val alt = matches.joinToString(" ") { clean[it].text }.trim()
            when {
                alt == word.text.trim() -> word
                alt.isEmpty() -> word.copy(needsReview = true, note = "Tidak terdeteksi pada sumber")
                else -> word.copy(needsReview = true, alternative = alt, note = "Teks pada sumber berbeda")
            }
        }.toMutableList()
        for ((i, word) in clean.withIndex()) {
            if (!used[i] && result.none { boxIoU(it, word) > 0.0 }) {
                result.add(word.copy(needsReview = true, note = "Hanya terbaca pada sumber"))
            }
        }
        return deduplicate(result)
    }

    private fun isShadowLineGlyph(text: String): Boolean {
        if (text.length > 2) return false
        return text.all { it in setOf('|', 'l', 'I', '!', '/', '\\', '-', '_', '.', ',', '\'', '"', ':', ';', '1') }
    }

    private fun isSymbolOnly(text: String): Boolean =
        text.trim().all { !it.isLetterOrDigit() }

    /**
     * When Normal and Light conflict, pick without blindly favoring the longer string (PRD §4.D):
     *  - In bright / mild shadow (shadowLevel < 0.30), Light preserves original strokes better
     *    with less noise amplification.
     *  - In deeper shadow (shadowLevel >= 0.30), Normal has better illumination balance, unless
     *    Normal collapsed into pure garbage symbols while Light kept alphanumeric + punctuation.
     */
    private fun shouldPreferLightOnConflict(normalText: String, lightText: String, ev: StrokeGuard.BoxEvidence): Boolean {
        val normalAlphaNum = normalText.count { it.isLetterOrDigit() }
        val lightAlphaNum = lightText.count { it.isLetterOrDigit() }
        if (normalAlphaNum == 0 && lightAlphaNum > 0) return true
        if (lightAlphaNum == 0 && normalAlphaNum > 0) return false
        // In low/mild shadow, Light has minimal processing distortion.
        if (ev.shadowLevel < 0.28f) return true
        // In deep shadow, prefer Normal unless Normal dropped internal punctuation (. / , :) that Light preserved
        // on numeric tokens like IP/subnet "10.0.0.0/24".
        val hasDigits = normalText.any { it.isDigit() } && lightText.any { it.isDigit() }
        if (hasDigits) {
            val normDigits = normalText.filter { it.isDigit() }
            val lightDigits = lightText.filter { it.isDigit() }
            val normPunct = normalText.count { it in setOf('.', '/', ',', '-', ':') }
            val lightPunct = lightText.count { it in setOf('.', '/', ',', '-', ':') }
            if (normDigits == lightDigits && lightPunct > normPunct) return true
        }
        return false
    }

    private fun overlapsAnyRisk(w: WordDetection, risks: List<RiskBox>): Boolean =
        risks.any { r -> w.left < r.right && w.right > r.left && w.top < r.bottom && w.bottom > r.top }

    /** Ensure strictly one detection per spatial area (PRD §4.C: never stack multiple pass outputs). */
    private fun deduplicate(items: List<WordDetection>): List<WordDetection> {
        val kept = mutableListOf<WordDetection>()
        for (item in items) {
            val dup = kept.indexOfFirst { boxIoU(it, item) >= 0.55 }
            if (dup < 0) {
                kept.add(item)
            } else if (kept[dup].needsReview && !item.needsReview) {
                kept[dup] = item
            }
        }
        return kept
    }

    internal fun boxIoU(a: WordDetection, b: WordDetection): Double {
        val ix0 = max(a.left, b.left)
        val iy0 = max(a.top, b.top)
        val ix1 = min(a.right, b.right)
        val iy1 = min(a.bottom, b.bottom)
        val iw = max(0, ix1 - ix0)
        val ih = max(0, iy1 - iy0)
        val inter = iw.toDouble() * ih.toDouble()
        if (inter <= 0.0) return 0.0
        val areaA = max(1, a.right - a.left).toDouble() * max(1, a.bottom - a.top).toDouble()
        val areaB = max(1, b.right - b.left).toDouble() * max(1, b.bottom - b.top).toDouble()
        return inter / (areaA + areaB - inter)
    }
}
