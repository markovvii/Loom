set -euo pipefail
export CARGO_TERM_COLOR=never CARGO_INCREMENTAL=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_PROFILE_DEV_DEBUG=0
export QA_CASES="$RUNNER_TEMP/group-documents"
mkdir -p "$QA_CASES" logs bench/src
cd src
test "$(git rev-parse HEAD)" = "$BASE"
test "$(git rev-parse HEAD^{tree})" = 149765f6c785852f872f97abbea253aef795d768
echo 'ec1ddb3261523650e786f50e15f5fd4f8bc06eb3ede298c0aa9ffcf063173067  ../qa/inline.patch' | sha256sum --check
cp ../qa/main.rs ../bench/src/main.rs
cat > ../bench/Cargo.toml <<'TOML'
[package]
name = "group-edges"
version = "0.1.0"
edition = "2024"
[dependencies]
loom-compiler = { path = "../src/rust/compiler" }
TOML
rustc -V
cargo run --manifest-path ../bench/Cargo.toml --offline -q
git diff --exit-code
test_file=rust/runtime/src/display/scene/keep_tests.rs
rc=0
for side in before after; do
  if [[ "$side" == after ]]; then
    git apply --index --whitespace=error ../qa/inline.patch
    test "$(git write-tree)" = "$AFTER_TREE"
  fi
  echo "$side tree $(git write-tree)"
  cp "$test_file" "$RUNNER_TEMP/$side.rs"
  cat ../qa/edge.rs >> "$test_file"
  test "$(git diff --name-only)" = "$test_file"
  log="../logs/$side.log"
  if ! cargo test --locked --offline --manifest-path rust/Cargo.toml -p loom-runtime --lib qa28_group_edges -- --nocapture --test-threads=1 > "$log" 2>&1; then
    rc=1
    tail -48 "$log" | cut -c1-400
  fi
  grep -E 'RESULT |test result:' "$log" || true
  cp "$RUNNER_TEMP/$side.rs" "$test_file"
  git diff --exit-code
done
exit "$rc"
