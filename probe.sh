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
loom-compiler = { path = "../src/rust/compiler" }
TOML
exec > >(tee ../logs/summary.txt) 2>&1
uname -srmo
lscpu |grep -E 'Model name|^Architecture|^CPU\('
rustc -Vv

cargo run --manifest-path ../bench/Cargo.toml --offline -q > ../logs/grouped-tiles.txt
cp ../logs/grouped-tiles.txt rust/runtime/tests/fixtures
cat ../qa/edge.rs >> rust/runtime/src/display/scene/keep_tests.rs
for side in before after;do
 if [[ $side == after ]];then git apply --whitespace=error ../qa/inline.patch;fi
 cargo test --locked --offline --manifest-path rust/Cargo.toml -p loom-runtime --lib the_edges_of_a_grid -- --nocapture > ../logs/$side.log 2>&1 || { tail -40 ../logs/$side.log;exit 1; }
 grep -E 'grid 1 |test result:' ../logs/$side.log
done
