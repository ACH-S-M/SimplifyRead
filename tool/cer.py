"""Calculate aggregate raw character error rate from local UTF-8 JSON Lines."""
from collections import defaultdict
import json
from statistics import median
import sys


def distance(reference, observed):
    row = list(range(len(observed) + 1))
    for i, expected in enumerate(reference, 1):
        previous, row = row, [i]
        for j, actual in enumerate(observed, 1):
            row.append(min(previous[j] + 1, row[-1] + 1,
                           previous[j-1] + (expected != actual)))
    return row[-1]


groups = defaultdict(list)
with open(sys.argv[1], encoding="utf-8-sig") as source:
    for line in source:
        sample = json.loads(line)
        reference = " ".join(sample["reference"].split())
        observed = " ".join(sample["raw"].split())
        if not reference:
            raise ValueError("Transkrip acuan kosong")
        key = (sample["engine"], sample["language"], sample["condition"])
        groups[key].append((distance(reference, observed), len(reference), sample["ms"]))
for key, rows in sorted(groups.items()):
    edits, length, times = zip(*rows)
    print(*key, f"n={len(rows)} CER={sum(edits)/sum(length):.2%} median={median(times)} ms")
