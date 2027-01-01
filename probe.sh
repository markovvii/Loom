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
cp ../bench/target/release/sticky ../before
git apply --index --whitespace=error ../qa/inline.patch
test "$(git write-tree)" = "$AFTER_TREE"
touch rust/runtime/src/display/scene/keep.rs
cargo build --manifest-path ../bench/Cargo.toml --release --offline
cp ../bench/target/release/sticky ../after
! cmp --silent ../before ../after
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
