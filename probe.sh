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
cp ../bench/target/release/sticky ../before
for route in scene flat; do
 for mode in stable sweep; do
  for i in {1..9}; do
   taskset -c "$(python3 -c 'import os;print(min(os.sched_getaffinity(0)))')" ../before grid "$route" 1800 "$mode"
  done > "../logs/$route-$mode-wall.txt"
  tail -1 "../logs/$route-$mode-wall.txt"
  for steps in 0 480; do
   name="$route-$mode-$steps"
   dest="../logs/$name"
   heaptrack -o "../heap" ../before grid "$route" "$steps" "$mode" > "$dest.heaplog.txt" 2>&1
   trace=$(find .. -maxdepth 1 \( -name 'heap*.gz' -o -name 'heap*.zst' \) | head -1)
   test -n "$trace"
   heaptrack_print -f "$trace" -n 25 -s 8 > "$dest.heap.txt" 2>&1
   grep -E '^([0-9]+ calls to allocation|calls to allocation functions: |peak heap memory|peak RSS|total memory leaked)' "$dest.heap.txt" |tail -5 || true
   rm -f -- "$trace"
   valgrind --tool=callgrind --callgrind-out-file="../current.cg" ../before grid "$route" "$steps" "$mode" > "$dest.cglog.txt" 2>&1
   echo "$name"
   grep '^summary:' ../current.cg
   for inclusive in yes no; do
    callgrind_annotate --inclusive="$inclusive" --auto=no --threshold=99.99 ../current.cg > "$dest.$inclusive.txt"
   done
   if [[ "$steps" != 0 ]];then
    callgrind_annotate --inclusive=yes --auto=no --threshold=90 --tree=both ../current.cg > "$dest.calls.txt"
   fi
   rm -f ../current.cg
  done
 done
done
mkdir -p ../before-cli
cargo build -p loom-cli --locked --offline --release --manifest-path rust/Cargo.toml --bin loomc
cp rust/target/release/loomc ../before-cli/loomc
python3 -u ../qa/base.py
