set -euo pipefail
if [[ ${FIELD_DISPLAY:-} != 1 ]]; then
  exec env FIELD_DISPLAY=1 xvfb-run -a -s '-screen 0 1280x720x24' dbus-run-session -- bash "$0" "$@"
fi
case "$2" in swift) flag=0 ;; rust) flag=1 ;; *) exit 2 ;; esac
case "$3" in alpha|none) ;; *) exit 2 ;; esac
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11 TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0
export TG_RUST_UI="$flag" TG_RUST_KEYS="$flag" TG_RUST_UI_PAGES="$flag"
tmp=$(mktemp -d)
export XDG_RUNTIME_DIR="$tmp"
cleanup() {
  cp "$tmp/log" "$OUT_BASE-verbose.log" || true
  tail -n 16 "$tmp/log" |cut -c1-220 || true
  cat "$tmp/result" || true
  xdotool search --onlyvisible --name . getwindowname %@ || true
  for pid in ${src_pid:-} ${dst_pid:-}; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$tmp"
}
trap cleanup EXIT
cat >"$tmp/FieldSource.loom" <<'LOOM'
state note = "alpha beta"
TextField("Note", text: $note).id("note").frame(width: 420, height: 240)
LOOM
/usr/bin/python3 -B -u - >"$tmp/result" <<'PY' &
import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk
w = Gtk.Window(title="FieldReceiver")
w.set_default_size(360, 240)
w.drag_dest_set(Gtk.DestDefaults.ALL, [], Gdk.DragAction.COPY)
w.drag_dest_add_text_targets()
def dropped(widget, context, x, y, data, info, time):
    print("xdnd", repr(data.get_text()))
w.connect("drag-data-received", dropped)
w.show_all()
Gtk.main()
PY
dst_pid=$!
"$1" "$tmp/FieldSource.loom" --size 420x240 --scale 1 --verbose >"$tmp/out" 2>"$tmp/log" &
src_pid=$!
dst=$(timeout 30 xdotool search --sync --onlyvisible --name '^FieldReceiver$')
src=$(timeout 40 xdotool search --sync --onlyvisible --name '^FieldSource$')
echo "Found $src and $dst"
xdotool getwindowgeometry "$src" getwindowgeometry "$dst"
xdotool windowmove "$src" 60 100 windowmove "$dst" 720 100 windowfocus "$src"
sleep 1
xdotool mousemove --window "$src" 18 120 click --repeat 2 --delay 100 1
sleep 1
import -window root "$OUT_BASE-pressed.png" || true
grep -F '"alpha beta" selection 0..5 ' "$tmp/log"
sleep 0.6
xdotool mousedown 1
for x in 20 24 110 390 445 560; do
  xdotool mousemove --window "$src" "$x" 120
  sleep .15
done
for x in 20 80 160; do
  xdotool mousemove --window "$dst" "$x" 120
  sleep .25
done
import -window root "$OUT_BASE-offered.png" || true
xdotool mouseup 1
sleep 1
kill -0 "$src_pid" "$dst_pid"
xdotool windowfocus "$src" mousemove --window "$src" 18 120 click 1 key ctrl+a
sleep .5
grep -F '"alpha beta" selection 0..10 ' "$tmp/log"
printf '%s received %s\n' "$2" "$(cat "$tmp/result")"
if [[ $3 == alpha ]]; then
  [[ $(cat "$tmp/result") == "xdnd 'alpha'" ]]
else
  [[ ! -s "$tmp/result" ]]
fi
