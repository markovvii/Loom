#!/usr/bin/env bash
set -euo pipefail
export LOOM_RUST_LIBRARY="$PWD/rust/target/release" LOOM_PHYSICS_LIBRARY="$PWD/rust/target/release"
out="$RUNNER_TEMP/proof"
mkdir -p "$out" ListProbe
test "$(git rev-parse HEAD)" = "$SOURCE"
test "$GITHUB_REPOSITORY" = markovvii/Loom
swift --version; cargo --version
git apply --check --whitespace=error ../checks/windowed.patch
cp Tests/LoomTests/{List*,FixedMeasurer,TestSupport}.swift ListProbe/
# Isolate the existing list suites and time the real compiler, Core and bridge from this checkout.
cat >> Package.swift <<'SWIFT'
let coreTests: Set<String> = ["CLoomBridge", "LoomBridge", "LoomCore", "LoomPortableSIMD", "LoomSIMD", "LoomGame", "LoomGeometry", "LoomCoreAnimation", "LoomWireBytes", "LoomCompiler", "LoomTiledImport", "LoomAsepriteImport"]
package.products = []
package.targets = package.targets.filter { coreTests.contains($0.name) }
package.targets.append(.testTarget(name: "ListProbe", dependencies: ["LoomBridge", "LoomCore", "LoomCompiler", "LoomGeometry", "LoomGame"], path: "ListProbe", swiftSettings: engineSettings + [.define("LOOM_PORTABLE")], linkerSettings: rustLink))
SWIFT
swift package describe --type json > "$out/targets.json"
bash Scripts/build-rust.sh
bash Scripts/build-rust.sh --check
sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" > "$out/bridge.sha256"
head -1 "$out/bridge.sha256"
flags=(-c release --build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -enable-testing -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc)
for side in before after; do
  if [[ "$side" == after ]]; then
    git apply --whitespace=error ../checks/windowed.patch
    git diff --check
    git diff --stat -- Sources Tests
  fi
  cp Tests/LoomTests/ListTableTests.swift ListProbe/
  cat ../checks/Pulse.swift >> ListProbe/ListTableTests.swift
  if ! swift build --build-tests "${flags[@]}" > "$out/compile-$side.log" 2>&1; then
    grep -i 'error:' "$out/compile-$side.log" |cut -c1-276|head -18 || true
    tail -14 "$out/compile-$side.log" |cut -c1-242
    exit 1
  fi
  bin=$(swift build "${flags[@]}" --show-bin-path)
  exe="$(find "$bin" -maxdepth 1 -type f -name '*.xctest' |head -1)"
  test -x "$exe"
  cp "$exe" "$RUNNER_TEMP/$side.xctest"
  sha256sum "$RUNNER_TEMP/$side.xctest"
  sha256sum -c "$out/bridge.sha256"
  result=0
  timeout 480 "$exe" > "$out/tests-$side.log" 2>&1 || result=$?
  grep -Ei 'error:|failed|Executed .* tests|PULSE mode=one ' "$out/tests-$side.log"|cut -c1-245|tail -19 || true
  if test "$result" -ge 2; then tail -23 "$out/tests-$side.log"|cut -c1-194; exit "$result"; fi
  grep -F 'testHistoryPublicationPulse' "$out/tests-$side.log"|tail -1
  if [[ "$result" != 0 ]]; then echo "::warning::List tests need comparison, see both reports.";fi
done
# Alternate on a single runner. Failed assertions are treated as errors even for the timings.
for run in 1before 2after 3after 4before 5after 6before 7before 8after; do
  log="$out/$run.log"
  timeout 180 "$RUNNER_TEMP/${run:1}.xctest" ListProbe.ListTableTests/testHistoryPublicationPulse > "$log" 2>&1 || { tail -20 "$log"|cut -c1-203; exit 1; }
  grep -F "Executed 1 test, with 0 failures" "$log" |head -1
  grep '^PULSE mode=one ' "$log"
done
python3 -B - "$out" <<'PY'
import re,sys,statistics,json
from pathlib import Path
out=Path(sys.argv[1])
d={}
for p in sorted(out.glob("[0-9]*.log")):
 for line in p.read_text(errors="replace").splitlines():
    if not line.startswith("PULSE "):continue
    row=dict(v.split("=") for v in line.split()[1:])
    key=f'{row["mode"]}-{row["rows"]}'
    d.setdefault(key,{}).setdefault(p.stem[1:],[]).append(int(row["total_us"]))
for k,vs in d.items():
 a,b=(statistics.median(vs[x]) for x in ["before","after"])
 print(k,"total_us",a,b,round(100*(b-a)/a,1),"%")
(out/"timings.json").write_text(json.dumps(d,indent=2))
for side in ["before","after"]:
 text=(out/f"tests-{side}.log").read_text(errors="replace")
 assert "with 0 failures" in text and "error: " not in text and " failed" not in text, side
assert len(d)>=10
PY
