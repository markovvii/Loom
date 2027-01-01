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
git apply --index --whitespace=error ../qa/inline.patch
test "$(git write-tree)" = "$AFTER_TREE"
touch rust/runtime/src/{display/{scene,list},layout/headers}.rs
cargo build --manifest-path ../bench/Cargo.toml --release --offline
cp ../bench/target/release/sticky ../after
! cmp --silent ../before ../after
for page in sticky plain double shared raised separate grid mixed toggles; do
 for path in scene flat; do
  for side in before after; do
   TRACE_FILE=../$side.dump "../$side" "$page" "$path" 360 sweep > "../logs/$side-$page-$path.txt"
  done
  cmp ../before.dump ../after.dump
  echo "Exact $page $path " $(wc -lc < ../before.dump)
 done
done
taskset -cp $$ |tee ../logs/affinity.txt
python3 -u ../qa/times.py
for side in before after;do
 for page in sticky grid raised; do
  for count in 0 400; do
   file=../logs/$side-$page-$count
   heaptrack -o "$file" "../$side" "$page" scene "$count" >"$file.out" 2>&1
   trace=$(ls "$file".{gz,zst} 2>/dev/null| head -1 || true)
   test -n "$trace"
   heaptrack_print -f "$trace" --filter-bt-function held_headers -n 10 -s 7 > "$file-held.txt" 2>&1
   echo "$file"
   grep -E '^([0-9]+ calls to allocation|calls to allocation functions: |peak heap memory)' "$file-held.txt" || true
  done
 done
done

