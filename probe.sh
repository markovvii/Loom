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
  for i in {1..11}; do
    taskset -c "$(python3 -c 'import os;print(min(os.sched_getaffinity(0)))')" ../before grid scene 1800 "$mode"
  done > "../logs/$mode-wall.txt"
  tail -1 "../logs/$mode-wall.txt"
done
python3 -B ../qa/add.py
sed -i '/for i in 0..steps+warm {/a\        eprintln!("FRAME {}",i);' ../bench/src/main.rs
cargo build --manifest-path ../bench/Cargo.toml --release --offline
for mode in stable sweep; do
  ../bench/target/release/sticky grid scene 256 "$mode" > "../logs/$mode-state.txt" 2> "../visits.txt"
  python3 -B ../qa/count.py <../visits.txt > "../logs/$mode-visits.txt"
  head -30 "../logs/$mode-visits.txt"
done
