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
python3 -B "$root/checks/observe.py"
git diff --stat -- rust/runtime-proof
git diff --check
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
test_curve() {
  collect "curve-$1" cargo test --offline --locked --manifest-path rust/Cargo.toml -p loom-runtime --lib builtins::proof::motion_curves_answer_as_in_swift -- --exact
  grep -E 'motion_curves_answer_as_in_swift|left:|right:|test result:' "$RUNNER_TEMP/curve-$1.log" > "$report/curve-$1.txt"
}
test_curve before
run_replay before
git apply --index "$patch"
git diff --cached --check
git diff --cached --stat | tee "$report/changes.txt"
git diff --cached --exit-code -- rust/runtime-proof
"${session[@]}"
run_replay after
test_curve after
python3 -B - "$report" <<'PY'
from pathlib import Path
import sys, json, os
p = Path(sys.argv[1])
def items(filename):
    return [json.loads(l) for l in (p/filename).read_text().splitlines()]
a = items("before.jsonl")
b = items("after.jsonl")
assert len(a)==len(b) and len(a)>1600
assert all("error" not in entry for entry in a+b)
assert len({r['bundle'] for r in a})==len(a)
assert [r['bundle'] for r in a]==[r['bundle'] for r in b]
assert (p/"before-inputs.sha256").read_bytes()==(p/"after-inputs.sha256").read_bytes()
raw_changed = [x['page'] for x,y in zip(a,b) if x["raw"]!=y["raw"]]
missed = [x['page'] for x in a if x['steps']!=x['raw'][1]]
summary = dict(pages=len(a), compared_bytes=sum(r['raw'][0] for r in a), projections=sum(r['raw'][1] for r in a),
    steps=sum(r['steps'] for r in a), differences=raw_changed, reports_identical=(a==b), incomplete=missed,
    differs_from_swift_before=sum(not r['same'] for r in a), differs_from_swift_after=sum(not r['same'] for r in b))
summary_string=json.dumps(summary,indent=2)
print(summary_string)
(p/"observations.json").write_text(summary_string)
if os.getenv('GITHUB_STEP_SUMMARY'):
    with open(os.environ['GITHUB_STEP_SUMMARY'],'a') as f:
        print("### Before and after, layout, display and accessibility rows (includes pages already differing from Swift)\n\n```json\n"+summary_string+"\n```",file=f)
assert a==b and not raw_changed and summary["projections"]>130000 and not missed
PY
