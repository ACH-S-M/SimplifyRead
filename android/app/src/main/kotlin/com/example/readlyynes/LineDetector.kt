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

    fun detect(read: (Int, IntArray) -> Unit): List<Bounds> {
        scan(read) { x, y ->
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
        scan(read) { x, y ->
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
