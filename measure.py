from collections import defaultdict
import json
from math import ceil
import os
from pathlib import Path
from statistics import median
import subprocess
import sys

case = "LoomDesktopTests.DocumentMenuTests/testAControlWithTheFocusOpensTheMenuAtItsMiddleAndKeepsTheFocus"
labels = ("plain", "open", "growing", "settle", "held", "down1", "down2", "accept", "closed")
logs = Path("logs")
pairs = ("before", "after")
rows = defaultdict(list)
failed = []
records = []
for slot, side in enumerate(("before", "after", "after", "before", "after", "before", "before", "after")):
    root = Path(side) / "loom/Devkit/desktop"
    binary = (logs / (side + "-path.txt")).read_text().strip()
    bindir = (logs / (side + "-bindir.txt")).read_text().strip()
    command = [binary, case] if binary else ["swift","test","-c","release","--skip-build","--filter","^"+case+"$"]
    for dark in (slot % 2, 1 - slot % 2):
        theme = ("day", "night")[dark]
        key = f"{slot}-{side}-{theme}"
        run = subprocess.run(["timeout", "-k", "5", "90", *command], env=dict(os.environ, MENU_DARK=str(dark), LD_LIBRARY_PATH=os.environ["LD_LIBRARY_PATH"]+":"+bindir), cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        (logs / (key + ".log")).write_text(run.stdout)
        verdict = [line for line in run.stdout.splitlines() if line.startswith("Test Case '") and "' passed" in line]
        header = [line.split()[1:] for line in run.stdout.splitlines() if line.startswith("MENU_RUN ")]
        samples = [[int(v) for v in line.split()[1:]] for line in run.stdout.splitlines() if line.startswith("MENU_NS ")]
        if (run.returncode or len(verdict) != 1 or case.split("/")[1] not in verdict[0]
                or len(header) != 1 or header[0][:4] != [str(dark), "6", "24", "270"]
                or header[0][-1] != "30" or len(samples) != 24
                or any(len(row) != len(labels) or min(row) <= 0 for row in samples)):
            failed.append(key)
            print(f"{key} failed\n{run.stdout[:1100]}\n{run.stdout[-480:]}")
            continue
        records.append(dict(theme=theme, slot=slot, side=side, metadata=header[0], ns=samples))
        print(key, header[0], "median open ns", median(row[1] for row in samples))
        for row in samples:
            for label, ns in zip(labels, row):
                rows[theme, side, label].append(ns)
            rows[theme, side, "cycle"].append(sum(row[1:]))
(logs / "samples.json").write_text(json.dumps(dict(labels=labels, records=records), indent=2))
if failed:
    sys.exit(f"Invalid trials: {failed}")

def stats(times):
    assert len(times) == 96
    return (median(times), sorted(times)[ceil(0.95 * len(times)) - 1], max(times))

out = ["## Linux Release, headless GPUI keyboard menu", "",
       "Same machine and GPUI library, 4 trials per version and theme, 6 warm-up and 24 measured interactions each. Times in microseconds, including host and GPUI frame work up to the next step. Final image readback, PNG encoding and event validation are outside the timed interval.",
       "", "| Theme | Phase | Before median | After median | Before p95 | After p95 | Before max | After max |",
       "|---|---|---:|---:|---:|---:|---:|---:|"]
for theme in ("day", "night"):
    for label in (*labels, "cycle"):
        values = [stats(rows[theme, side, label]) for side in pairs]
        nums = " | ".join(f"{n / 1000:.2f}" for pair in zip(*values) for n in pair)
        out.append(f"| {theme} | {label} | {nums} |")
out += ["", "Cycle sums the eight menu frames, excluding the plain control frame. Times do not include display latency or physical scan-out."]
report = "\n".join(out) + "\n"
print(report)
(logs / "report.md").write_text(report)
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    summary.write(report)

