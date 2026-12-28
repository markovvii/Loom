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
  echo "engine $ENGINE recorder $RECORDER_BASE artifact $ARTIFACT"
  echo "TZ=$TZ LC_ALL=$LC_ALL"
  uname -rm
  sw_vers
  python3 --version
  rustc -Vv
  cargo -V
  shasum -a 256 "$swift" "$patch" rust/runtime-proof/{corpus,replay}.py
} | tee "$report/versions.txt"
df -h .

build() {
  cargo build --offline --locked --release -j 4 --manifest-path rust/Cargo.toml -p loom-runtime --example proof-session
  cp -p "$rust" "$RUNNER_TEMP/$1"
}
build original
git apply --index "$patch"
git diff --cached --check
build changed
shasum -a 256 "$RUNNER_TEMP/original" "$RUNNER_TEMP/changed"
d="$RUNNER_TEMP/cases"
bench=(python3 -Bu rust/runtime-proof/bench.py --bundles "$d" --recorder "$swift")
"${bench[@]}"
cp "$d/samples.json" "$report/swift.json"
i=0
for exe in original changed changed original original changed changed original; do
  i=$((i+1))
  echo "Batch $i $exe"
  "${bench[@]}" --prepared --rust "$RUNNER_TEMP/$exe"
  cp "$d/rust-samples.json" "$report/$exe-$i.json"
done
python3 -B - "$report" <<'PY'
from pathlib import Path
import json, statistics, sys
d=Path(sys.argv[1])
for label in ['original','changed']:
 t={}
 for file in sorted(d.glob(label+'-*.json')):
  for k,v in json.loads(file.read_text()).items():
   assert len(v)==5
   t.setdefault(k,[]).extend(v)
 assert all(len(v)==20 for v in t.values())
 for k,v in t.items():
  print(label,k,'min/median/max',min(v),statistics.median(v),max(v))
PY
