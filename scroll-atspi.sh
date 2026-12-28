#!/usr/bin/env bash
set -euo pipefail
mode=$1
exe=$2
out=$3
case "$mode" in before|after) ;; *) exit 2 ;; esac
test -x "$exe"
mkdir -p "$out"
driver="$(cd "$(dirname "$0")" && pwd -P)/scroll-atspi.py"
export LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_KEYS=0
unset NO_AT_BRIDGE AT_SPI_BUS_ADDRESS WAYLAND_DISPLAY
errors=0
for route in swift rust; do
    label="$mode-$route"
    flag=0
    if [[ $route == rust ]]; then flag=1; fi
    export TG_RUST_UI="$flag" TG_RUST_UI_PAGES="$flag"
    export XDG_RUNTIME_DIR
    XDG_RUNTIME_DIR="$(mktemp -d)"
    if ! timeout -k 3s 45s xvfb-run -a -s '-screen 0 1024x768x24 -nolisten tcp' dbus-run-session -- bash -ec '
        openbox >/dev/null 2>&1 &
        wm=$!
        trap "kill $wm 2>/dev/null || true" EXIT
        /usr/bin/python3 -Bu "$@"
    ' bash "$driver" "$exe" "$label" "$out/scroll-window-$label.log" 2>&1 | tee "$out/scroll-atspi-$label.log"; then
        errors=$((errors+1))
    fi
    tail -28 "$out/scroll-window-$label.log" | cut -c1-300 || true
    rm -rf -- "$XDG_RUNTIME_DIR"
done
exit "$errors"
