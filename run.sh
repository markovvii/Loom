#!/bin/bash
set -euo pipefail

root=$(pwd -P)
engine="$root/engine"
app="$root/app"
patch="$root/checks/change.patch"
data="$RUNNER_TEMP/recorder"
report="$RUNNER_TEMP/report"
proof="$root/out/proof/all"
manifest="$proof/results.jsonl"
cache="$proof/projection"
mkdir "$data" "$report"
test "$(git -C "$engine" rev-parse HEAD)" = "$ENGINE"
test "$(git -C "$app" rev-parse HEAD)" = "$CLIENT"
test ! -e "$proof"
test -s "$patch"
cd "$engine"
git apply --check --index "$patch"
tar -xzf "$RUNNER_TEMP/archive/chart-tools.tar.gz" -C "$data"
test "$(cat "$data/base")" = "$RECORDER_BASE"
swift="$data/loom-runtime-record"
test -x "$swift"
unset LOOM_PROOF_PROFILE LOOM_PROOF_STRINGS LOOM_PROOF_CLUSTERS
export TZ=UTC LC_ALL=C PYTHONUTF8=1 DYLD_LIBRARY_PATH="$data"
export LOOM_PROOF_LOCALE_HOST="$swift" CARGO_TARGET_DIR="$RUNNER_TEMP/rust"
rust="$CARGO_TARGET_DIR/release/examples/proof-session"
compare="$CARGO_TARGET_DIR/release/loom-runtime-proof"
{
  echo "engine $ENGINE client $CLIENT recorder $RECORDER_BASE artifact $ARTIFACT"
  echo "TZ=$TZ LC_ALL=$LC_ALL"
  uname -rm
  sw_vers
  python3 --version
  rustc -Vv
  cargo -V
  shasum -a 256 "$swift" "$patch" rust/runtime-proof/{corpus,replay}.py
} | tee "$report/versions.txt"
df -h .

python3 -B - "$app" <<'PY'
from pathlib import Path
import re, subprocess, sys
app = Path(sys.argv[1])
files = subprocess.check_output(["git", "-C", app, "ls-files", "-z"]).decode().split("\0")
needed = [p for p in files if p == "Telegram-Mac/en.lproj/Localizable.strings"
          or p.startswith("packages/LoomTelegram/Sources/LoomTelegram/Resources/")
          or re.match(r"^packages/[^/]+/Sources/(?:[^/]+/)?Loom/", p)]
missing = [p for p in needed if not (app / p).is_file()]
if missing or len(needed) != 2459:
    raise SystemExit(f"Unexpected sparse checkout: {len(needed)} indexed, {len(missing)} missing {missing[:5]}")
PY

collect() {
  local name=$1 status=0 started=$SECONDS
  shift
  echo "Starting $name"
  "$@" > "$RUNNER_TEMP/$name.log" 2>&1 || status=$?
  printf '%s\t%d\t%d\n' "$name" "$status" "$((SECONDS-started))" | tee -a "$report/status.tsv"
  tail -n 12 "$RUNNER_TEMP/$name.log" | cut -c1-350 | tee "$report/$name-tail.txt"
}

run_replay() {
  local label=$1
  rm -f "$cache/results.jsonl"
  shasum -a 256 "$rust" > "$report/$label-binary.sha256"
  collect "$label" python3 -Bu rust/runtime-proof/replay.py --prepared --manifest "$manifest" \
      --swift "$swift" --locale-host "$swift" --rust "$rust"
  test -s "$cache/results.jsonl"
  cp "$cache/results.jsonl" "$report/$label.jsonl"
  python3 -B - "$proof" > "$report/$label-inputs.sha256" <<'PY'
from hashlib import sha256
from pathlib import Path
import sys
base = Path(sys.argv[1])
h = sha256()
for path in sorted(base.rglob("*")):
    if not path.is_file() or path == base / "projection/results.jsonl":
        continue
    h.update(str(path.relative_to(base)).encode() + b"\0")
    h.update(path.stat().st_size.to_bytes(8, "little"))
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
print(h.hexdigest())
PY
}

cargo build --offline --locked --release -j 4 --manifest-path rust/Cargo.toml -p loom-runtime-proof --bin loom-runtime-proof
session=(cargo build --offline --locked --release -j 4 --manifest-path rust/Cargo.toml -p loom-runtime --example proof-session)
"${session[@]}"
collect corpus python3 -Bu rust/runtime-proof/corpus.py all --telegram "$app" --swift "$swift" --compare "$compare"
test -s "$manifest"
cp "$manifest" "$report/corpus.jsonl"
collect prepare python3 -Bu rust/runtime-proof/replay.py --prepare-only --manifest "$manifest" \
    --swift "$swift" --locale-host "$swift" --rust "$rust"
test -s "$cache/prepared.jsonl"
cp "$cache/prepared.jsonl" "$report/prepare.jsonl"
df -h .
run_replay before
git apply --index "$patch"
git diff --cached --check
git diff --cached --stat | tee "$report/changes.txt"
git diff --cached --exit-code -- rust/runtime-proof
"${session[@]}"
run_replay after
collect tests cargo test --offline --locked --no-fail-fast -j 4 --manifest-path rust/Cargo.toml -p loom-runtime
grep -E '^(test result:|error:|failures:|    [^ ]+::)' "$RUNNER_TEMP/tests.log" > "$report/tests.txt" || true
df -h .

python3 -B - "$report" "$proof" <<'PY'
from collections import Counter
import json, os, sys
from pathlib import Path

report, proof = map(Path, sys.argv[1:])
def load(name):
    return [json.loads(line) for line in (report / (name + ".jsonl")).read_bytes().splitlines()]

status = {k: {"exit": int(code), "seconds": int(seconds)}
          for k, code, seconds in (row.split() for row in (report / "status.tsv").read_text().splitlines())}
corpus, prepared, before, after = map(load, ("corpus","prepare","before","after"))
recorded = [r for r in corpus if r["recorded"]]
generated = len(list((proof / "generated").glob("gallery/*/page.loom"))) + len(list((proof / "generated").glob("fuzz-*.loom")))
client = sum(Path(r["page"]).is_relative_to(proof / "telegram") for r in corpus)
keys = lambda rows: [(r["page"], r["bundle"]) for r in rows]
covered = (len(corpus) == 573 + 1107 + generated and client == 1107 and generated > 0
           and len(set(keys(corpus))) == len(corpus) and len(recorded) > 0
           and all(keys(rows) == keys(recorded) for rows in (prepared, before, after)))
inputs_equal = (report / "before-inputs.sha256").read_bytes() == (report / "after-inputs.sha256").read_bytes()
identical = (report / "before.jsonl").read_bytes() == (report / "after.jsonl").read_bytes()
def counts(rows):
    return dict(pages=len(rows), same=sum(r["same"] for r in rows), errors=sum("error" in r for r in rows),
                issues=sum("issue" in r for r in rows),
                **{k: sum(r.get(k, 0) for r in rows) for k in ("steps","state","frame","display","access")})

base, changed = ({r["bundle"]: r for r in rows} for rows in (before,after))
categories = Counter()
with (report / "delta.jsonl").open("w") as out:
    for key in sorted(base.keys() | changed.keys()):
        old, new = base.get(key), changed.get(key)
        if old == new:
            continue
        category = ("coverage" if not old or not new else "new_failure" if old["same"] and not new["same"]
                    else "resolved" if not old["same"] and new["same"] else "changed")
        categories[category] += 1
        print(json.dumps(dict(category=category, before=old, after=new)), file=out)
summary = dict(commands=status, corpus=dict(total=len(corpus), telegram=client, generated=generated, recorded=len(recorded),
               same=sum(r["same"] for r in corpus), errors=sum("error" in r for r in corpus),
               assertions=sum(len(r.get("assertions", [])) for r in corpus)),
               preparation_errors=sum("error" in r for r in prepared), coverage_complete=covered,
               before=counts(before), after=counts(after), inputs_equal=inputs_equal,
               replay_jsonl_byte_identical=identical, changes=dict(categories))
passed = (covered and inputs_equal and identical and not categories and not summary["preparation_errors"]
          and len(status)==5 and all(v["exit"] == 0 for v in status.values())
          and len(corpus)==len(recorded)==summary["corpus"]["same"]==summary["before"]["same"]==summary["after"]["same"]
          and not summary["corpus"]["assertions"])
summary["strict_pass"] = passed
text = json.dumps(summary, indent=2)
(report / "summary.json").write_text(text + "\n")
print(text)
if os.getenv("GITHUB_STEP_SUMMARY"):
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print("### Full corpus replay\n\n```json\n" + text + "\n```", file=out)
sys.exit(0 if passed else 1)
PY
