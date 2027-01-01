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
touch rust/runtime/src/{display/{scene,list},layout/headers}.rs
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
  cmp ../before.dump ../after.dump
  echo "Exact $page $path " $(wc -lc < ../before.dump)
 done
done
taskset -cp $$ |tee ../logs/affinity.txt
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

for side in before after; do
 for count in 0 6000; do
   valgrind --tool=callgrind --callgrind-out-file="../$side-$count.callgrind" "../$side" sticky scene "$count" idle > "../logs/$side-$count-callgrind.txt" 2>&1
   grep -E '^summary:' "../$side-$count.callgrind"
   callgrind_annotate --inclusive=yes --auto=no --threshold=100 "../$side-$count.callgrind" |head -150 > "../logs/$side-$count-calls.txt" || true
   grep 'held_headers' "../logs/$side-$count-calls.txt" || true
 done
done
python3 -u ../qa/times.py

for page in sticky grid plain; do
  for side in before after; do
    for extra in 1 4; do
      call="../$side-$page-$extra.callgrind"
      valgrind --tool=callgrind --callgrind-out-file="$call" "../$side-cli/loomc" bench "../fixtures/$page.loom" --runs "$extra" --json --output "../logs/$side-$page-$extra-case.json" > "../logs/$side-$page-$extra-console.txt" 2>&1 || { tail -12 "../logs/$side-$page-$extra-console.txt"; exit 1; }
      echo "instruction count $side $page $extra"
      grep '^summary:' "$call"
      callgrind_annotate --inclusive=yes --auto=no --threshold=100 "$call" > "../logs/$side-$page-$extra-instructions.txt"
      grep -E 'held_headers|stacked_views|pinned_views_inline' "../logs/$side-$page-$extra-instructions.txt" |head -12 || true
    done
  done
done

