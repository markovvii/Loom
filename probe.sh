set -euo pipefail
export CARGO_TERM_COLOR=never
export CARGO_INCREMENTAL=0
export CARGO_PROFILE_RELEASE_DEBUG=1
cd src
test "$(git rev-parse HEAD)" = "$BASE"
mkdir -p ../bench/src ../logs
cp ../qa/main.rs ../bench/src/main.rs
cat > ../bench/Cargo.toml <<'TOML'
[package]
name = "sticky"
version = "0.1.0"
edition = "2024"
[dependencies]
loom-runtime = { path = "../src/rust/runtime" }
loom-compiler = { path = "../src/rust/compiler" }
TOML
exec > >(tee ../logs/summary.txt) 2>&1
uname -srmo
lscpu |grep -E 'Model name|^Architecture|^CPU\('
rustc -Vv
cargo build --manifest-path ../bench/Cargo.toml --release --offline
git diff --exit-code
mkdir -p ../before-cli ../after-cli
cargo build -p loom-cli --locked --offline --release --manifest-path rust/Cargo.toml --bin loomc
cp rust/target/release/loomc ../before-cli/loomc
cp ../bench/target/release/sticky ../before
git apply --index --whitespace=error ../qa/inline.patch
test "$(git write-tree)" = "$AFTER_TREE"
touch rust/runtime/src/display/scene/keep.rs
cargo build --manifest-path ../bench/Cargo.toml --release --offline
cargo build -p loom-cli --locked --offline --release --manifest-path rust/Cargo.toml --bin loomc
cp rust/target/release/loomc ../after-cli/loomc
cp ../bench/target/release/sticky ../after
! cmp --silent ../before ../after
for page in sticky plain double shared raised separate grid mixed toggles; do
 for path in scene flat; do
  for side in before after; do
   TRACE_FILE=../$side.dump "../$side" "$page" "$path" 360 sweep > "../logs/$side-$page-$path.txt"
  done
  if ! cmp ../before.dump ../after.dump;then
python3 -B - ../before.dump ../after.dump <<'PYDIFF'
from pathlib import Path
import sys
a,b=[open(p,"rb") for p in sys.argv[1:]]
for n,(x,y) in enumerate(zip(a,b)):
 if x!=y:
  i=next((i for i,(l,r) in enumerate(zip(x,y)) if l!=r),min(len(x),len(y)))
  print("difference",n,i,x[max(0,i-140):i+164],y[max(0,i-140):i+164])
  break
PYDIFF
touch ../mismatch
fi
  [ -e ../mismatch ] || echo "Exact $page $path " $(wc -lc < ../before.dump)
 done
done
for mode in stable; do
 for side in before after; do
  TRACE_FILE=../$side.dump "../$side" grid scene 192 "$mode" > "../logs/$side-grid-scene-$mode.txt"
 done
 if ! cmp ../before.dump ../after.dump;then
python3 -B - ../before.dump ../after.dump <<'PYDIFF'
from pathlib import Path
import sys
a,b=[open(p,"rb") for p in sys.argv[1:]]
for n,(x,y) in enumerate(zip(a,b)):
 if x!=y:
  i=next((i for i,(l,r) in enumerate(zip(x,y)) if l!=r),min(len(x),len(y)))
  print("difference",n,i,x[max(0,i-140):i+164],y[max(0,i-140):i+164])
  break
PYDIFF
touch ../mismatch
fi
 [ -e ../mismatch ] || echo "Exact grid scene $mode" $(wc -lc < ../before.dump)
done
taskset -cp $$ |tee ../logs/affinity.txt
for side in before after;do
 for page in grid sticky plain; do
  for mode in stable sweep; do
   for count in 0 480; do
    file=../logs/$side-$page-$mode-$count
    heaptrack -o ../heap "../$side" "$page" scene "$count" "$mode" >"$file.out" 2>&1
    trace=$(find .. -maxdepth 1 \( -name 'heap*.gz' -o -name 'heap*.zst' \) | head -1)
    test -n "$trace"
    heaptrack_print -f "$trace" -n 10 -s 14 > "$file-heap.txt" 2>&1
    if [[ "$count" = 480 ]];then
      valgrind --tool=massif --peak-inaccuracy=0.0 --time-unit=B --max-snapshots=120 --stacks=no --threshold=2.0 --massif-out-file="$file-massif.txt" "../$side" "$page" scene "$count" "$mode" > "$file-massif-log.txt" 2>&1
      awk -F= '/^mem_heap_B=/{if ($2>m) m=$2}END {print "peak heap bytes", m; if(!m)exit 7}' "$file-massif.txt"
    fi
    echo "$file"
    grep -E '^(calls to allocation functions: |peak heap memory|temporary memory allocations: )' "$file-heap.txt"
    rm -f -- "$trace"
    if [[ "$page" = grid ]]; then
     valgrind --tool=callgrind --callgrind-out-file="../current.cg" "../$side" grid scene "$count" "$mode" > "$file-cglog.txt" 2>&1
     grep '^summary:' ../current.cg
     callgrind_annotate --inclusive=no --auto=no --threshold=99.99 ../current.cg > "$file-cu.txt"
     callgrind_annotate --inclusive=yes --auto=no --threshold=99.99 ../current.cg > "$file-ci.txt"
     rm -f ../current.cg
    fi
   done
  done
 done
done
export WINDOW_STEPS=1
for mode in stable sweep shifted walk; do
 for path in scene flat; do
   for side in before after; do
    TRACE_FILE=../$side.dump "../$side" grid "$path" 388 "$mode" > "../logs/$side-grid-$path-$mode.txt"
    head -5 "../logs/$side-grid-$path-$mode.txt"
   done
   cmp ../before.dump ../after.dump
   echo "Exact grid $path $mode" $(wc -lc < ../before.dump)
 done
done
taskset -cp "$BASHPID" |tee ../logs/affinity.txt
export WINDOW_STEPS=1
python3 -u ../qa/pairs.py
python3 -u ../qa/times.py

for page in grid sticky plain; do
 for side in before after; do
  for runs in 1 8; do
   file=../logs/$side-$page-$runs-alone
   heaptrack -o "$file" "../$side-cli/loomc" bench "../fixtures/$page.loom" --runs "$runs" --json --output "../logs/$side-$page-$runs-alone.json" >"$file.out" 2>&1
   trace=$(ls "$file".{gz,zst} 2>/dev/null| head -1 || true)
   test -n "$trace"
   heaptrack_print -f "$trace" -n 8 -s 4 > "$file.txt" 2>&1
   echo "$file"
   grep -E '^([0-9]+ calls to allocation|calls to allocation functions: |peak heap memory|peak RSS|total memory leaked)' "$file.txt" || true
   rm -f -- "$trace"
  done
 done
done


test ! -e ../mismatch
