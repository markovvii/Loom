set -euo pipefail
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
mode=$1
args=(count_page_paints_under_the_window_frame -- --nocapture --test-threads=1)
if test "$mode" = all; then args=(-- --test-threads=1); fi
log="$RUNNER_TEMP/frame-$mode.log"
df -h .
if ! cargo test --locked --release --features capture --lib "${args[@]}" > "$log" 2>&1; then
  grep -aiE '^error|^failed|panicked at|frame-probe|not found|^ *--> ' "$log" |cut -c1-250 |tail -32 || true
  tail -28 "$log" |cut -c1-235
  exit 1
fi
grep -aE 'frame-probe|test result:|Finished ' "$log"
if test "$mode" != all; then
  grep -q '1 passed; 0 failed' "$log"
fi
df -h .
