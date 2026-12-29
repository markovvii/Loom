#!/bin/bash
set -euo pipefail
out="$RUNNER_TEMP/opacity-release"
mkdir "$out"
cd "$out"
printf 'pair\tlabel\ttrace\tframes\twall_ns\tcpu_ns\tcreated\tupdated\trevisions\tvisible\tstart\tdim\tlow\n' > "$out/times.tsv"
# Rotate the six workloads identically in a pair. Reverse the order of the binaries
# in the second rotation so every workload occupies every slot in both orders.
for ((pair=0; pair<12; ++pair)); do
  order="before after"
  if (( pair % 2 != pair / 6 )); then order="after before"; fi
  for mode in $order; do
    echo "$pair $mode"
    "$(cat "$RUNNER_TEMP/$mode.path")" "$mode" "$pair" | tee "$RUNNER_TEMP/current.log"
    grep '^QA-TIME' "$RUNNER_TEMP/current.log" | cut -f2- >> "$out/times.tsv"
  done
done
python3 - "$out/times.tsv" <<'PY' | tee "$out/summary.txt"
from collections import defaultdict
import csv
from statistics import median, quantiles
import sys

groups = defaultdict(dict)
with open(sys.argv[1]) as f:
    for row in csv.DictReader(f, delimiter='\t'):
        name, key = row["trace"], (int(row["pair"]), row["label"])
        assert key not in groups[name], (name, key)
        groups[name][key] = row

expected = {"scrollRect": (0, 0), "scrollNative": (0, 1),
            "scrollProduct": (16, .25), "changeOwn": (16, .5),
            "changeParentOne": (1, .5), "changeParentAll": (16, .5)}
assert groups.keys() == expected.keys(), groups.keys()
pairs = range(12)
failed = []
print("Median us per submitted step. Relative changes are paired, IQR in brackets.")
print("Trace              clock    before     after       paired diff [Q1, Q3]  AB/BA (%)")
for name, data in groups.items():
    assert len(data) == 2 * len(pairs)
    for (pair, mode), r in data.items():
        assert int(r["frames"]) == 240 and int(r["cpu_ns"]) > 0 and int(r["wall_ns"]) > 0, r
        low = expected[name] if mode == "after" else (0, 0 if name == "scrollRect" else 1)
        high = low[1] if name.startswith("scroll") else 1
        if (int(r["dim"]), float(r["low"])) != low or float(r["start"]) != high:
            failed.append(r)
    for clock in ("wall", "cpu"):
        def values(label):
            rows = [data[i, label] for i in pairs]
            return [int(r[clock + "_ns"]) / int(r["frames"]) / 1000 for r in rows]
        old, new = values("before"), values("after")
        d = [100 * (y / x - 1) for x, y in zip(old, new)]
        q1, q2, q3 = quantiles(d, n=4, method="inclusive")
        ab = median(d[i] for i in pairs if i % 2 == i // 6)
        ba = median(d[i] for i in pairs if i % 2 != i // 6)
        print(f"{name:18} {clock:4} {median(old):9.2f} {median(new):9.2f}  "
              f"{q2:+6.2f}% [{q1:+6.2f}, {q3:+6.2f}] {ab:+6.2f}/{ba:+6.2f}")
    for mode in ("before", "after"):
        counts = {tuple(r[k] for k in ("created","updated","revisions","visible","start","dim","low"))
                  for (_, label), r in data.items() if label == mode}
        print("  ", mode, "made, updated, Rust revisions, visible, start alpha, dimmed, low alpha", sorted(counts))
if failed:
    raise SystemExit(f"Unexpected visible alpha in {len(failed)} samples. First: {failed[0]}")
PY
