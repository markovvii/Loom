set -euo pipefail
failed=0
run_suite() {
  local name="$1" code=0
  shift
  local outfile="../logs/$side-$name.txt"
  echo "$side $name"
  cargo test --manifest-path rust/Cargo.toml --locked "$@" -- --test-threads=2 > "$outfile" 2>&1 || code=$?
  grep -E '^error|^test |^running |failed|panicked' "$outfile" | tail -28 | cut -c1-245 || true
  if [[ $code != 0 ]] || ! grep -Eq '^test result: ok\. [1-9][0-9]* passed; 0 failed; 0 ignored' "$outfile"; then
      tail -18 "$outfile" | cut -c1-250
      failed=1
  fi
}
for side in before after; do
    if [[ $side == after ]]; then
        bash ../checks/tree.sh after
        if [[ $MODE == stage ]]; then
            test "$(git diff --cached --name-only)" = rust/render/tests/picture_layer.rs
            git diff --cached --exit-code -- '*.swift'
        fi
        if [[ "$TREE" == "$AFTER" ]]; then break; fi
    fi
    run_suite picture -p loom-render --test picture_layer
    run_suite coverage -p loom-render --lib picture_layer::
    if [[ "$MODE" != stage ]]; then
        run_suite bridge -p loom-bridge --lib picture_layer::
        run_suite masks -p loom-render --test scene_masks
    fi
    if [[ "$RUNNER_OS" == Linux ]]; then
        python3 -B tools/lint-bridges --ci 2>&1 | tee "../logs/$side-lint.log" || failed=1
        if [[ $side == after || "$TREE" == "$AFTER" ]]; then
            python3 -B tools/test_lint_bridges.py 2>&1 | tee ../logs/test-lint.log || failed=1
        fi
    fi
done
if [[ $MODE == stage ]]; then
    for side in before after; do
        sed -n 's/^test \([A-Za-z0-9_]*\) \.\.\. ok.*/\1/p' "../logs/$side-picture.txt" | LC_ALL=C sort > "../logs/$side.names"
    done
    LC_ALL=C comm -13 ../logs/before.names ../logs/after.names | tee ../logs/new.names
    LC_ALL=C comm -23 ../logs/before.names ../logs/after.names > ../logs/lost.names
    test -s ../logs/new.names && test ! -s ../logs/lost.names || failed=1
    test "$(wc -l < ../logs/before.names)" -ge 6 || failed=1
fi
exit "$failed"
