package com.example.readlyynes

import kotlin.math.roundToInt

fun main() {
    check(LineDetector(120,60).detect { _,row -> row.fill(-1) }.isEmpty())
    for (slope in listOf(-.07, 0.0, .07)) {
        val boxes = LineDetector(600,180).detect { y,row ->
            row.fill(-1)
            for (x in 20..565) {
                val v = y - ((x-300)*slope).roundToInt()
                if (x%14 < 8 && (v in 36..48 || v in 72..84)) row[x] = 0
            }
            if (y == 138) row.fill(0)
        }
        check(boxes.size == 2)
        check(boxes[0].top < boxes[1].top && boxes[1].bottom < 138)
        check(boxes.all { it.left <= 22 && it.right >= 565 })
    }
    println("OK: blank, horizontal rule, two lines and both tilt directions")
}
