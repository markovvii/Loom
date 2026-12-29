#!/bin/bash
set -euo pipefail
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop" XDG_SESSION_TYPE=x11
export TG_RUST_ONLY=1 TG_RUST_UI_PAGES=1 LOOM_BENCH=1
unset WAYLAND_DISPLAY
proof="$RUNNER_TEMP/proof"
mkdir -p "$proof/runs"
openbox >"$proof/openbox.log" 2>&1 &
wm=$!
trap 'kill "$wm" 2>/dev/null || true' EXIT
sleep 1
cat /proc/cpuinfo|grep 'model name'|sort|uniq -c > "$proof/system"
test "$(cut -d' ' -f1 "$proof/before.sha256"|sed -n 1p)" != "$(cut -d' ' -f1 "$proof/after.sha256"|sed -n 1p)"
for side in before after; do
  (cd "$RUNNER_TEMP/$side" && sha256sum --check "$proof/$side.sha256")
  grep -F "$RUNNER_TEMP/$side/libloom_gpui.so" "$proof/$side.ldd"
  ! grep -F 'not found' "$proof/$side.ldd" || exit 1
done
for scene in still-spinner voice-playback chatlist-animated-rows; do
  for i in {1..5}; do
    for side in before after; do
      base="$proof/runs/$scene-$i-$side"
      cd "$RUNNER_TEMP/$side"
      if ! LD_LIBRARY_PATH="$PWD" timeout -k 6s 120s ./LoomDesktop --bench "$scene" --frames 240 --json "$base.json" > "$base.log" 2>&1; then
          tail -32 "$base.log"; echo "Could not benchmark $scene-$i-$side" >&2; exit 1
      fi
      python3 -B - "$base.json" "$scene" <<'PY'
import os,json,sys
m=json.load(open(sys.argv[1]))
assert m['scenario']==sys.argv[2] and m['frames']==240 and len(m['frameMs'])==240
assert 0 <= m['painted'] and m['processMs']>0 and m['wallMs']>0 and m['peakMegabytes']>0
if sys.argv[2] != 'still-spinner':
    assert m['painted']>0
print(os.path.basename(sys.argv[1]),m['painted'],*[round(m[k],2) for k in ('processMs','wallMs','peakMegabytes')])
PY
    done
  done
done
