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
bin=../bench/target/release/sticky
for page in sticky plain grid double; do
 for path in scene flat; do
  for mode in stable sweep; do
   "$bin" "$page" "$path" 2500 "$mode" || echo "failed $page $path $mode"
  done
 done
done
"$bin" sticky scene 1600
for page in sticky grid; do
 for count in 0 400; do
  file=../logs/$page-$count
  heaptrack -o "$file" "$bin" "$page" scene "$count" >"$file.out" 2>&1 || { tail "$file.out"; continue; }
  tail -8 "$file.out"
  trace=$(ls "$file".{gz,zst} 2>/dev/null| head -1 || true)
  if [[ -z "$trace" ]]; then ls -al ../logs; continue; fi
  heaptrack_print -f "$trace" -n 150 -s 15 >"$file.txt" 2>&1 || { head "$file.txt"; continue; }
  grep -m 5 -B2 'held_headers' "$file.txt" || true
  if heaptrack_print --help 2>&1 | grep -q 'filter-bt-function'; then
   heaptrack_print -f "$trace" --filter-bt-function held_headers -n 20 -s 10 > "$file-held.txt" 2>&1 || true
   head -10 "$file-held.txt"
  fi
 done
done
for page in sticky grid; do
 file=../logs/$page-cpu
 valgrind --tool=callgrind --callgrind-out-file="$file.out" "$bin" "$page" scene 1600 >"$file-run.txt" 2>&1 || { tail "$file-run.txt"; continue; }
 callgrind_annotate --inclusive=yes --auto=no --threshold=100 "$file.out" > "$file.txt"
 head -24 "$file.txt"
 grep -E 'held_headers|header_host|pinned_views|:sticking|:has_headers' "$file.txt" |head -12 || true
done

