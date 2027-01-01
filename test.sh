set -euo pipefail
name=$1
system=$2
root=$GITHUB_WORKSPACE
logs=$root/logs
cd "$root/source"
mkdir -p "$logs"
export CARGO_TERM_COLOR=never
export LOOM_RENDER_OUT="$RUNNER_TEMP/frames/$name"
mkdir -p "$LOOM_RENDER_OUT"
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
test "$(git write-tree)" = "$TREE"
run() {
    local step="$1" code=0
    shift
    echo "$name / $step"
    "$@" > "$logs/$name-$step.log" 2>&1 || code=$?
    grep -E '^error|^test result:|^test .+ FAILED|^ *Finished|^Build complete|^Test Suite .+(passed|failed)|^ *Executed' "$logs/$name-$step.log" |tail -14 || true
    if [[ $code != 0 ]]; then
        grep -m8 -E ': error:|^error' "$logs/$name-$step.log" |cut -c1-195 || true
        tail -20 "$logs/$name-$step.log" |cut -c1-174
    fi
    return "$code"
}
unset LOOM_PORTABLE
test "$system" = mac
name="runner"
run library bash Scripts/build-rust.sh || exit 1
bash Scripts/build-rust.sh --check
function build_probe() {
  local name="$1" 
  git write-tree |tee "$logs/$name.tree"
  python3 - <<'PY'
from pathlib import Path
src=Path('Tests/LoomUITests')
s=(src/"TextMorphTests.swift").read_text().split("    func testAChangedText")[0]
assert 'private func view(' in s and 'private func pixels(' in s
h=(src/"TestSupport.swift").read_text()
support=h[h.index("func loomView(_ source:"):h.index("func make(_ source:", h.index("func loomView(_ source:"))]
(src/"QARelease.swift").write_text("import CryptoKit\nimport LoomApp\nimport LoomBridge\nimport QuartzCore\n"+s+"\n"+Path("../qa/TextStreamRouteProbeTests.swift").read_text()+"\n"+support)
pkg=Path('Package.swift')
pkg.write_text(pkg.read_text()+'''
package.targets.removeAll { $0.type == .test && $0.name != "LoomUITests" }
let probe = package.targets.first { $0.name == "LoomUITests" }!
probe.sources = ["QARelease.swift"]
''')
PY
  shasum -a 256 Tests/LoomUITests/QARelease.swift | tee "$logs/$name.probe"
  run build swift build --build-tests -c release -Xswiftc -enable-testing --jobs 3 || exit 1
  local bin
  bin=$(swift build --show-bin-path -c release)
  ls -ld "$bin"/*.xctest
  mkdir -p "$RUNNER_TEMP/$name"
  ditto "$bin/LoomPackageTests.xctest" "$RUNNER_TEMP/$name/LoomPackageTests.xctest"
  git restore --worktree -- Package.swift
  python3 -c 'from pathlib import Path; Path("Tests/LoomUITests/QARelease.swift").unlink()'
  git diff --exit-code
}
build_probe before
git apply --index ../qa/morph.patch
git diff --cached --check
test "$(git write-tree)" = "$AFTER"
run rebuild bash Scripts/build-rust.sh || exit 1
build_probe after
cmp "$logs/before.probe" "$logs/after.probe"
for i in 0 1 2 3 4 5 6 7; do
  case $((i % 4)) in 0|3) name=before ;; *) name=after ;; esac
  run "$i" xcrun xctest "$RUNNER_TEMP/$name/LoomPackageTests.xctest"
  grep '^SIGNATURE' "$logs/$name-$i.log" | tee "$logs/$i.sig"
  test "$(wc -l < "$logs/$i.sig" | tr -d ' ')" = 3
  cmp "$logs/0.sig" "$logs/$i.sig"
  grep '^DURATION' "$logs/$name-$i.log" | awk -v id="$i" -v name="$name" '{ print name,id,$0 }' >> "$logs/nanoseconds.tsv"
done
python3 - "$logs/nanoseconds.tsv" <<'PY'
import sys,statistics as st,collections
m=collections.defaultdict(list);checksums=collections.defaultdict(set)
for l in open(sys.argv[1]):
 side,idx,key,name,mode,i,n,check,duration=l.split()
 if not int(i):continue
 m[(side,name,mode)].append(int(duration)/int(n)/1e3)
 checksums[name,mode].add(int(check))
for (n,mode),c in checksums.items():
 a,b=(m[(sgn,n,mode)] for sgn in ['before','after'])
 assert len(c)==1 and len(a)==len(b)==24
 print(n,mode,c,round(st.median(a),3),round(st.median(b),3),round((1-st.median(b)/st.median(a))*100,2))
PY
df -h .
