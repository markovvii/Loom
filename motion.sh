#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/measure"
mkdir -p "$out"
p=rust/bridge/src/page/interaction.rs
for stage in before after; do
  if test "$stage" = before; then
    git apply ../checks/bound-tests.patch
  else
    git apply -R ../checks/bound-tests.patch
    git diff --exit-code HEAD
    git apply ../checks/portable-drag.patch
    git diff --check
    git diff |bash scripts/unsafe-diff.sh -
  fi
  cp "$p" "$out/base"
  python3 -B - "$p" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
s=p.read_text()
a="    fn press_word(id: u64) {"
assert s.count(a)==1
p.write_text(s.replace(a,Path('../checks/Motion.rs').read_text()+a))
PY
  (
    cd rust
    cargo test --release --no-run --locked --offline --lib -p loom-bridge --message-format=json-render-diagnostics | python3 -B -c 'import json,sys,shutil
b=[item["executable"] for item in map(json.loads,sys.stdin) if item.get("executable")]
assert len(b)==1, b
shutil.copy2(b[0],sys.argv[1])' "$out/$stage"
  )
  cp "$out/base" "$p"
done
for pair in {1..13};do
  order="before after"
  if ((pair%2==0)); then order="after before";fi
  for stage in $order;do
    TIMING_LABEL="$stage" "$out/$stage" drag_dispatch_time --nocapture --test-threads=1 > "$out/$stage-$pair.log" 2>&1 || { tail -15 "$out/$stage-$pair.log"; exit 1; }
    test "$(grep -c XDND-NS "$out/$stage-$pair.log")" = 3
    grep XDND-NS "$out/$stage-$pair.log"
  done
done
python3 -B - "$out" <<'PY'
import statistics, sys
from pathlib import Path
def data(stage,pair):
    d={}
    for s in (Path(sys.argv[1])/f'{stage}-{pair}.log').read_text().splitlines():
        if 'XDND-NS ' not in s: continue
        what,name,ns,proof=s.split('XDND-NS ')[1].split()
        assert what==stage
        d[name]=(int(ns),int(proof))
    return d
for name in ['hover','drag','long']:
    times=[]
    for i in range(1,14):
        (b,bp),(a,ap)=[data(k,i)[name] for k in ('before','after')]
        assert ap==bp
        times.append((b,a))
    print("DISPATCH",name,"medians", [statistics.median(v) for v in zip(*times)],"paired ns",statistics.median(a-b for b,a in times),"faster",sum(a<b for b,a in times))
PY
cd rust
cargo test --locked --offline -p loom-bridge --release --lib page::interaction::tests:: |tail -7
cargo test --locked --offline -p loom-runtime --release --lib -- controls::typing controls::text_drag |tail -7
