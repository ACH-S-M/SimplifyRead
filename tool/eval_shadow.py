"""Evaluate PRD v2.2 anti-shadow targets & release gate from local UTF-8 JSON Lines.

Usage:
    python tool/eval_shadow.py <dataset.jsonl>

Each JSONL line represents one paired evaluation record with:
  - page_id: str
  - kind: "printed" | "handwriting_loose" | "handwriting_cursive" | "mixed" | "blank"
  - condition: "even" | "soft_shadow" | "hard_edge" | "border_shadow" | "heavy_dark"
  - mode: "off" | "auto" | "light" | "strong"
  - readable: bool (determined BEFORE viewing predictions)
  - reference: str (empty string for blank pages)
  - raw: str (OCR/HTR output before manual correction)
  - crop_iou: float | null (optional polygon IoU against reference quad; null if manual required)
  - crop_auto: bool (optional, whether auto crop accepted without manual override)
  - empty_shadow_areas: int (optional count of annotated shadowed blank regions)
  - empty_shadow_false_areas: int (optional count of shadowed blank regions containing >=1 char)
  - thin_strokes_total: int (optional)
  - thin_strokes_visible: int (optional, zoom 200% dual-reviewer verdict)
  - preview_ms: float (optional, 1280px preview time)
  - full_ms: float (optional, full-resolution correction time)
  - ocr_ms: float (optional)
  - htr_ms: float (optional)
  - ram_mb: float (optional)
  - retake_prompted: bool (optional)
"""

from collections import defaultdict
import json
import math
import statistics
import sys


def levenshtein(reference: str, observed: str) -> int:
    row = list(range(len(observed) + 1))
    for i, expected in enumerate(reference, 1):
        prev, row = row, [i]
        for j, actual in enumerate(observed, 1):
            row.append(min(prev[j] + 1, row[-1] + 1, prev[j - 1] + (expected != actual)))
    return row[-1]


def norm_text(text: str) -> str:
    # PRD §6: Normalize spaces consistently while preserving digits and punctuation.
    return " ".join(text.split())


def percentile(values, pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, math.ceil(pct * len(ordered)) - 1))
    return ordered[idx]


def compute_cer(rows):
    edits = 0
    chars = 0
    for r in rows:
        ref = norm_text(r.get("reference", ""))
        obs = norm_text(r.get("raw", ""))
        if not ref:
            continue
        edits += levenshtein(ref, obs)
        chars += len(ref)
    return (edits / chars) if chars else None


def evaluate(records):
    by_mode = defaultdict(list)
    for rec in records:
        by_mode[rec["mode"]].append(rec)

    def summarize_mode(mode_name: str):
        rows = by_mode.get(mode_name, [])
        if not rows:
            return None

        readable_rows = [r for r in rows if r.get("readable", True) and r.get("condition") != "heavy_dark"]
        heavy_dark = [r for r in rows if r.get("condition") == "heavy_dark"]

        # Crop IoU & auto coverage
        crop_candidates = [r for r in readable_rows if r.get("crop_iou") is not None]
        auto_crops = [r for r in crop_candidates if r.get("crop_auto", True)]
        iou_pass = sum(1 for r in auto_crops if r["crop_iou"] >= 0.95)
        iou_rate = (iou_pass / len(auto_crops)) if auto_crops else None
        auto_cov = (len(auto_crops) / len(crop_candidates)) if crop_candidates else None

        # False characters on blank pages & blank shadowed regions
        blanks = [r for r in readable_rows if r.get("kind") == "blank"]
        blank_false_chars = sum(len(norm_text(r.get("raw", ""))) for r in blanks)
        empty_areas = sum(r.get("empty_shadow_areas", 0) for r in readable_rows)
        empty_area_fails = sum(r.get("empty_shadow_false_areas", 0) for r in readable_rows)
        empty_area_rate = (empty_area_fails / empty_areas) if empty_areas else None

        # Printed CER (even vs shadowed)
        printed_even = [r for r in readable_rows if r.get("kind") == "printed" and r.get("condition") == "even"]
        printed_shadow = [
            r for r in readable_rows
            if r.get("kind") == "printed" and r.get("condition") in ("soft_shadow", "hard_edge", "border_shadow")
        ]

        # HTR CER separated by loose vs cursive
        htr_loose_even = [r for r in readable_rows if r.get("kind") == "handwriting_loose" and r.get("condition") == "even"]
        htr_loose_shadow = [
            r for r in readable_rows
            if r.get("kind") == "handwriting_loose" and r.get("condition") in ("soft_shadow", "hard_edge", "border_shadow")
        ]
        htr_cur_even = [r for r in readable_rows if r.get("kind") == "handwriting_cursive" and r.get("condition") == "even"]
        htr_cur_shadow = [
            r for r in readable_rows
            if r.get("kind") == "handwriting_cursive" and r.get("condition") in ("soft_shadow", "hard_edge", "border_shadow")
        ]

        # Thin stroke retention
        thin_tot = sum(r.get("thin_strokes_total", 0) for r in readable_rows)
        thin_vis = sum(r.get("thin_strokes_visible", 0) for r in readable_rows)
        thin_rate = (thin_vis / thin_tot) if thin_tot else None

        # Latency & memory
        preview_ms = [r["preview_ms"] for r in rows if r.get("preview_ms") is not None]
        full_ms = [r["full_ms"] for r in rows if r.get("full_ms") is not None]
        ocr_ms = [r["ocr_ms"] for r in rows if r.get("ocr_ms") is not None]
        htr_ms = [r["htr_ms"] for r in rows if r.get("htr_ms") is not None]
        ram_mb = [r["ram_mb"] for r in rows if r.get("ram_mb") is not None]

        return {
            "count": len(rows),
            "iou_rate": iou_rate,
            "auto_coverage": auto_cov,
            "blank_pages": len(blanks),
            "blank_false_chars": blank_false_chars,
            "empty_shadow_areas": empty_areas,
            "empty_shadow_false_areas": empty_area_fails,
            "empty_shadow_false_rate": empty_area_rate,
            "printed_even_cer": compute_cer(printed_even),
            "printed_shadow_cer": compute_cer(printed_shadow),
            "htr_loose_even_cer": compute_cer(htr_loose_even),
            "htr_loose_shadow_cer": compute_cer(htr_loose_shadow),
            "htr_cursive_even_cer": compute_cer(htr_cur_even),
            "htr_cursive_shadow_cer": compute_cer(htr_cur_shadow),
            "thin_retention": thin_rate,
            "preview_p95_ms": percentile(preview_ms, 0.95) if preview_ms else None,
            "full_p95_ms": percentile(full_ms, 0.95) if full_ms else None,
            "ocr_median_ms": statistics.median(ocr_ms) if ocr_ms else None,
            "htr_median_ms": statistics.median(htr_ms) if htr_ms else None,
            "ram_max_mb": max(ram_mb) if ram_mb else None,
            "heavy_dark_count": len(heavy_dark),
            "heavy_dark_retakes": sum(1 for r in heavy_dark if r.get("retake_prompted")),
            "total_retakes": sum(1 for r in rows if r.get("retake_prompted")),
        }

    off = summarize_mode("off")
    auto = summarize_mode("auto")

    for name, s in [("off", off), ("auto", auto)]:
        if not s:
            continue
        print(f"=== Mode: {name} (n={s['count']}) ===")
        if s["iou_rate"] is not None:
            print(f"  Crop IoU >= 0.95 : {s['iou_rate']:.2%} (coverage={s['auto_coverage']:.2%})")
        print(f"  Blank false chars: {s['blank_false_chars']} (pages={s['blank_pages']})")
        if s["empty_shadow_areas"]:
            print(
                f"  Empty shadow area: {s['empty_shadow_false_areas']}/{s['empty_shadow_areas']} "
                f"({s['empty_shadow_false_rate']:.2%})"
            )
        if s["printed_even_cer"] is not None or s["printed_shadow_cer"] is not None:
            print(f"  Printed CER      : even={_fmt(s['printed_even_cer'])}, shadow={_fmt(s['printed_shadow_cer'])}")
        if s["htr_loose_even_cer"] is not None or s["htr_loose_shadow_cer"] is not None:
            print(f"  HTR loose CER    : even={_fmt(s['htr_loose_even_cer'])}, shadow={_fmt(s['htr_loose_shadow_cer'])}")
        if s["htr_cursive_even_cer"] is not None or s["htr_cursive_shadow_cer"] is not None:
            print(f"  HTR cursive CER  : even={_fmt(s['htr_cursive_even_cer'])}, shadow={_fmt(s['htr_cursive_shadow_cer'])}")
        if s["thin_retention"] is not None:
            print(f"  Thin detail >=200%: {s['thin_retention']:.2%}")
        if s["preview_p95_ms"] is not None:
            print(
                f"  Timing / RAM     : preview_p95={s['preview_p95_ms']:.0f}ms, "
                f"full_p95={_fmt_num(s['full_p95_ms'])}ms, ocr_med={_fmt_num(s['ocr_median_ms'])}ms, "
                f"htr_med={_fmt_num(s['htr_median_ms'])}ms, ram_max={_fmt_num(s['ram_max_mb'])}MB"
            )
        print(f"  Heavy dark / retakes: heavy_dark={s['heavy_dark_count']} (retake={s['heavy_dark_retakes']}), total_retakes={s['total_retakes']}")

    # Release gate check (PRD §6 Keputusan rilis)
    failures = []
    if not off or not auto:
        failures.append("Both 'off' and 'auto' paired results are required for release gate.")
    else:
        if auto["iou_rate"] is not None and auto["iou_rate"] < 0.95:
            failures.append(f"Crop IoU rate {auto['iou_rate']:.2%} < 95%")
        if auto["auto_coverage"] is not None and auto["auto_coverage"] < 0.85:
            failures.append(f"Auto crop coverage {auto['auto_coverage']:.2%} < 85%")
        if auto["blank_false_chars"] > 0:
            failures.append(f"Blank pages emitted {auto['blank_false_chars']} false chars (must be 0)")
        if auto["empty_shadow_false_rate"] is not None and auto["empty_shadow_false_rate"] > 0.01:
            failures.append(f"Shadowed blank area false rate {auto['empty_shadow_false_rate']:.2%} > 1%")
        if auto["printed_even_cer"] is not None and auto["printed_shadow_cer"] is not None:
            if (auto["printed_shadow_cer"] - auto["printed_even_cer"]) > 0.03:
                failures.append("Printed shadowed CER > 3pp above paired bright photo")
        if auto["htr_loose_even_cer"] is not None and auto["htr_loose_shadow_cer"] is not None:
            if (auto["htr_loose_shadow_cer"] - auto["htr_loose_even_cer"]) > 0.05:
                failures.append("HTR loose shadowed CER > 5pp above paired bright photo")
        if auto["htr_cursive_even_cer"] is not None and auto["htr_cursive_shadow_cer"] is not None:
            if (auto["htr_cursive_shadow_cer"] - auto["htr_cursive_even_cer"]) > 0.05:
                failures.append("HTR cursive shadowed CER > 5pp above paired bright photo")
        if off["printed_even_cer"] is not None and auto["printed_even_cer"] is not None:
            if (auto["printed_even_cer"] - off["printed_even_cer"]) > 0.01:
                failures.append("Bright photo CER regression AUTO vs OFF > 1pp")
        if auto["thin_retention"] is not None and auto["thin_retention"] < 0.98:
            failures.append(f"Thin detail retention {auto['thin_retention']:.2%} < 98%")
        if auto["preview_p95_ms"] is not None and auto["preview_p95_ms"] > 1000.0:
            failures.append(f"Preview p95 {auto['preview_p95_ms']:.0f}ms > 1000ms")

        improved_cer = (
            off["printed_shadow_cer"] is not None
            and auto["printed_shadow_cer"] is not None
            and auto["printed_shadow_cer"] < off["printed_shadow_cer"]
        )
        improved_false = (
            auto["blank_false_chars"] < off["blank_false_chars"]
            or (
                off["empty_shadow_false_areas"] > 0
                and auto["empty_shadow_false_areas"] < off["empty_shadow_false_areas"]
            )
        )
        if not (improved_cer or improved_false):
            failures.append("AUTO did not improve shadowed CER or reduce false chars vs OFF")

    print("\n=== Release Gate Verdict (PRD §6) ===")
    if not failures:
        print("PASS: Safe to enable ShadowMode.auto as default.")
        return 0
    print("HOLD_MANUAL_DEFAULT: Keep ShadowMode.off as default. Reasons:")
    for f in failures:
        print(f"  - {f}")
    return 1


def _fmt(val):
    return "n/a" if val is None else f"{val:.2%}"


def _fmt_num(val):
    return "n/a" if val is None else f"{val:.1f}"


def main():
    if len(sys.argv) < 2:
        print("Usage: python tool/eval_shadow.py <dataset.jsonl>")
        sys.exit(2)
    with open(sys.argv[1], encoding="utf-8-sig") as fh:
        records = [json.loads(line) for line in fh if line.strip()]
    sys.exit(evaluate(records))


if __name__ == "__main__":
    main()
