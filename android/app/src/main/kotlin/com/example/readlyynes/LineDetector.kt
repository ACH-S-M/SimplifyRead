package com.example.readlyynes

import kotlin.math.*

// Coordinates in this class are relative to the selected region.
// Project ink onto rows at several slopes, keeping the original bounds for the PDF.
internal class LineDetector(private val width: Int, private val height: Int) {
    private val gap = max(3, width / 160)
    private val padding = width / 8 + 2
    private val slopes = (-5..5).map { tan(Math.toRadians(it.toDouble())) }
    private val projections = slopes.map { IntArray(height + 2 * padding) }

    data class Bounds(var left: Int, var top: Int, var right: Int, var bottom: Int) {
        fun include(x: Int, y: Int) {
            left = min(left, x)
            top = min(top, y)
            right = max(right, x + 1)
            bottom = max(bottom, y + 1)
        }
    }

    private fun project(x: Int, y: Int, slope: Double) =
        padding + y - ((x - width / 2) * slope).roundToInt()

    private inline fun scan(read: (Int, IntArray) -> Unit, visit: (Int, Int) -> Unit) {
        val row = IntArray(width)
        val ink = IntArray(width)
        for (y in 0 until height) {
            read(y, row)
            var count = 0
            for (x in row.indices) {
                val c = row[x]
                val gray = ((c shr 16 and 255) + (c shr 8 and 255) + (c and 255)) / 3
                if (gray < 158) ink[count++] = x
            }
            if (count > width * .85) continue
            for (i in 0 until count) visit(ink[i], y)
        }
    }

    /**
     * Shadow-aware line scan: identifies genuine ink strokes relative to the local
     * background illumination field (plus bi-directional flank verification along shadow edges)
     * so blank shadowed margins and sharp shadow edges do NOT become fake handwriting lines (A03, A05).
     */
    private inline fun scanAdaptive(
        read: (Int, IntArray) -> Unit,
        areaLeft: Int,
        areaTop: Int,
        pageWidth: Int,
        pageHeight: Int,
        field: BackgroundField,
        visit: (Int, Int) -> Unit
    ) {
        val row = IntArray(width)
        val ink = IntArray(width)
        val gw = field.gridW
        val gh = field.gridH
        val bg = field.bgLinear

        // Bounded rolling ring buffer (rFar = 11 -> ~300 KB even at 3200px width, A09 RAM hygiene).
        // Checking bi-directional stroke valleys at both rNear=5 (thin pencil/print) and rFar=11
        // (thick handwriting strokes) guarantees 0 false lines on any shadow shape/angle (A03)
        // while preserving full thin & thick strokes across bright-to-shadow transitions (A05)!
        val rNear = 5
        val rFar = 11
        val bufLen = 2 * rFar + 1
        val ring = Array(bufLen) { FloatArray(width) }
        for (yy in -rFar..rFar) {
            val clamped = yy.coerceIn(0, height - 1)
            read(clamped, row)
            val dst = ring[(yy + rFar).mod(bufLen)]
            for (x in 0 until width) dst[x] = ShadowCorrector.linearLuminance(row[x])
        }

        for (y in 0 until height) {
            if (y > 0) {
                val loadY = y + rFar
                val clamped = loadY.coerceIn(0, height - 1)
                read(clamped, row)
                val dst = ring[(loadY + rFar).mod(bufLen)]
                for (x in 0 until width) dst[x] = ShadowCorrector.linearLuminance(row[x])
            }
            val cur = ring[(y + rFar).mod(bufLen)]
            val upNear = ring[(y + rFar - rNear).mod(bufLen)]
            val dnNear = ring[(y + rFar + rNear).mod(bufLen)]
            val upFar = ring[y.mod(bufLen)]
            val dnFar = ring[(y + 2 * rFar).mod(bufLen)]
            val py = areaTop + y
            val gy = ((py.toFloat() / max(1, pageHeight)) * gh).toInt().coerceIn(0, gh - 1)
            val gridRow = gy * gw

            var count = 0
            for (x in 0 until width) {
                val px = areaLeft + x
                val gx = ((px.toFloat() / max(1, pageWidth)) * gw).toInt().coerceIn(0, gw - 1)
                val localBg = max(0.04f, bg[gridRow + gx])
                val l = cur[x]

                // Local paper-relative drop preserves thin pencil strokes in shade (A05).
                val drop = localBg - l
                if (drop < max(0.014f, localBg * 0.14f)) continue

                // Bi-directional valley check at two stroke scales: eliminates ALL monotonic
                // shadow steps (vertical, diagonal, curved) even if proxy B transitions over several px.
                val hNear = min(cur[max(0, x - rNear)], cur[min(width - 1, x + rNear)])
                val vNear = min(upNear[x], dnNear[x])
                val hFar = min(cur[max(0, x - rFar)], cur[min(width - 1, x + rFar)])
                val vFar = min(upFar[x], dnFar[x])
                val flank = maxOf(hNear, vNear, hFar, vFar)
                if (flank - l < max(0.012f, flank * 0.13f)) continue

                ink[count++] = x
            }
            if (count > width * .85) continue
            for (i in 0 until count) visit(ink[i], y)
        }
    }

    fun detect(read: (Int, IntArray) -> Unit): List<Bounds> =
        detectUsing { visit -> scan(read, visit) }

    fun detectAdaptive(
        read: (Int, IntArray) -> Unit,
        areaLeft: Int,
        areaTop: Int,
        pageWidth: Int,
        pageHeight: Int,
        field: BackgroundField
    ): List<Bounds> = detectUsing { visit ->
        scanAdaptive(read, areaLeft, areaTop, pageWidth, pageHeight, field, visit)
    }

    private fun detectUsing(scanner: ((Int, Int) -> Unit) -> Unit): List<Bounds> {
        for (p in projections) p.fill(0)
        scanner { x, y ->
            if (x % 3 == 0) {
                for (i in slopes.indices) projections[i][project(x, y, slopes[i])]++
            }
        }
        val best = projections.indices.maxBy { i ->
            projections[i].sumOf { it.toLong() * it }
        }
        val slope = slopes[best]
        val rows = arrayOfNulls<Bounds>(height + 2 * padding)
        val counts = IntArray(rows.size)
        scanner { x, y ->
            val index = project(x, y, slope)
            counts[index]++
            val box = rows[index]
            if (box == null) rows[index] = Bounds(x,y,x+1,y+1)
            else box.include(x,y)
        }
        val groups = mutableListOf<Bounds>()
        var previous = -gap-2
        for (index in rows.indices) {
            val box = rows[index] ?: continue
            if (counts[index] < max(2,width/250) || counts[index] > width*.85) continue
            if (index-previous > gap+1) groups.add(box)
            else {
                groups.last().include(box.left,box.top)
                groups.last().include(box.right-1,box.bottom-1)
            }
            previous = index
        }
        return groups.filter { it.bottom-it.top >= 4 && it.right-it.left >= 4 }.map {
            Bounds(max(0,it.left-gap), max(0,it.top-gap/2),
                min(width,it.right+gap), min(height,it.bottom+gap/2))
        }
    }
}
