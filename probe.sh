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
for mode in stable sweep; do
  for i in {1..9}; do
    taskset -c "$(python3 -c 'import os;print(min(os.sched_getaffinity(0)))')" ../before grid scene 1800 "$mode"
  done > "../logs/$mode-wall.txt"
  tail -1 "../logs/$mode-wall.txt"
  for steps in 0 480; do
    dest="../logs/$mode-$steps"
    valgrind --tool=callgrind --branch-sim=yes --callgrind-out-file="../current.cg" ../before grid scene "$steps" "$mode" > "$dest.cglog.txt" 2>&1
    grep '^summary:' ../current.cg
    callgrind_annotate --inclusive=no --auto=no --threshold=99.99 ../current.cg > "$dest.flat.txt"
    callgrind_annotate --inclusive=no --auto=no --context=0 --threshold=99.99 ../current.cg "$PWD"/rust/runtime/src/display/scene.rs "$PWD"/rust/runtime/src/display/scene/keep.rs "$PWD"/rust/runtime/src/session/row_windows.rs "$PWD"/rust/runtime/src/display/list.rs > "$dest.lines.txt"
    grep -i -E 'user-annotated|Threshold|events |Annotation' "$dest.lines.txt" |head -15 || true
    if [ "$steps" != 0 ]; then
        callgrind_annotate --inclusive=no --auto=no --context=2 --threshold=99.99 --tree=both ../current.cg > "$dest.callers.txt"
        zstd -q -7 ../current.cg -o "$dest.zst"
    fi
    rm -f ../current.cg
  done
done
du -h ../logs
