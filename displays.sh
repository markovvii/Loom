set -eu -o pipefail
mkdir -p logs
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK
if [[ $1 == x11 ]]; then
  export XDG_SESSION_TYPE=x11
  exec xvfb-run -a -s '-screen 0 1280x720x24 -nolisten tcp -noreset' python3 -u check/exercise.py "$@"
fi
test "$1" = wayland
export XDG_RUNTIME_DIR=$(mktemp -d)
export XDG_SESSION_TYPE=wayland WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 WLR_HEADLESS_OUTPUTS=1
printf 'xwayland disable\nseat seat0 fallback true\noutput * mode 1280x720\n' > "$XDG_RUNTIME_DIR/sway.conf"
sway --unsupported-gpu -c "$XDG_RUNTIME_DIR/sway.conf" > logs/sway.log 2>&1 &
compositor=$!
trap 'kill "$compositor" 2>/dev/null || true' EXIT
for i in {1..100}; do
  for socket in "$XDG_RUNTIME_DIR"/wayland-*; do
    if [[ -S "$socket" ]]; then export WAYLAND_DISPLAY="$(basename "$socket")"; break 2; fi
  done
  if ! kill -0 "$compositor" 2>/dev/null; then tail -42 logs/sway.log; exit 1;fi
  sleep .05
done
test -n "$WAYLAND_DISPLAY"
wayland-info > logs/wayland-info.log
grep -E 'wl_seat|data_control' logs/wayland-info.log
grep -q wl_seat logs/wayland-info.log
grep -q data_control_manager logs/wayland-info.log
python3 -u check/exercise.py "$@"
