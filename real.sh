#!/usr/bin/env bash
set -euo pipefail
case "$2" in swift) flag=0 ;; rust) flag=1 ;; *) exit 2 ;; esac
case "$3" in alpha|none|blur|escape) ;; *) exit 2 ;; esac
test -x "$1"
: "${OUT_BASE:?set OUT_BASE to the artifact prefix}"
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11 TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0
export TG_RUST_UI="$flag" TG_RUST_KEYS="$flag" TG_RUST_UI_PAGES="$flag"
xvfb-run -a -s '-screen 0 1280x720x24' dbus-run-session -- /usr/bin/python3 -Bu - "$@" <<'PY'
import ctypes as c
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile
import time

program, route, expected = sys.argv[1:]
base = os.environ["OUT_BASE"]
log = Path(base + "-verbose.log")
receiver = Path(base + "-receiver.log")
timeline = Path(base + "-steps.log")
receiver_code = """
import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk
w = Gtk.Window(title="FieldReceiver")
w.set_default_size(360, 240)
w.drag_dest_set(Gtk.DestDefaults.ALL, [], Gdk.DragAction.COPY)
w.drag_dest_add_text_targets()
def motion(widget, context, x, y, timestamp):
    print("motion", x, y)
    return False
def dropped(widget, context, x, y, data, info, timestamp):
    print("xdnd", repr(data.get_text()))
w.connect("drag-motion", motion)
w.connect("drag-data-received", dropped)
w.show_all()
Gtk.main()
"""
fields = re.compile(r'LoomDesktop: field (\d+) "([^"]*)" selection (\d+)\.\.(\d+) marked (\S+) undo (\d+)')
x11 = c.CDLL("libX11.so.6")
x11.XOpenDisplay.restype = c.c_void_p
x11.XInternAtom.restype = x11.XGetSelectionOwner.restype = c.c_ulong
display = c.c_void_p(x11.XOpenDisplay(None))
if not display:
    raise RuntimeError("Cannot connect to the isolated Xvfb display")
atom = c.c_ulong(x11.XInternAtom(display, b"XdndSelection", 0))

def x(*args):
    return sp.check_output(["xdotool", *map(str, args)], text=True, timeout=30).strip()

def window(title):
    return int(x("search", "--sync", "--onlyvisible", "--name", "^" + title + "$"))

def shot(step):
    sp.run(["import", "-window", "root", base + "-" + step + ".png"], timeout=8, check=True)

def inspect(step, held):
    if source.poll() is not None or target.poll() is not None:
        raise RuntimeError(f"Exited: source={source.returncode} receiver={target.returncode}")
    root, child, mask = c.c_ulong(), c.c_ulong(), c.c_uint()
    rx, ry, sx, sy = [c.c_int() for _ in range(4)]
    if not x11.XQueryPointer(display, c.c_ulong(src), *map(c.byref, (root, child, rx, ry, sx, sy, mask))):
        raise RuntimeError("XQueryPointer failed")
    owner = x11.XGetSelectionOwner(display, atom)
    rows = fields.findall(log.read_text(encoding="utf-8", errors="replace"))
    if not rows:
        raise RuntimeError("No field was published")
    session, text, anchor, caret, marked, undo = rows[-1]
    button = bool(mask.value & 256)
    line = (f"{step:12} root=({rx.value},{ry.value}) local=({sx.value},{sy.value}) button1={button} "
            f"XdndSelection={owner} session={session} {text!r} {anchor}..{caret} marked={marked} undo={undo}")
    print(line)
    print(line, file=steps, flush=True)
    if button != held or (int(session) >= 2**31) != (route == "rust"):
        raise RuntimeError(f"{step}: unexpected pointer state or field route")
    if text != "alpha beta" or marked != "none" or undo != "0":
        raise RuntimeError(f"{step}: the source changed")
    return owner, (session, int(anchor), int(caret))

def drive():
    print("source", src, "target", dst, "route", route, "want", expected)
    x("windowmove", src, 60, 100, "windowmove", dst, 720, 100, "windowfocus", src)
    time.sleep(1)
    if x("getwindowfocus", "-f") != str(src):
        raise RuntimeError("The X11 source window did not get focus")
    x("mousemove", "--window", src, 18, 120, "click", "--repeat", 2, "--delay", 100, 1)
    time.sleep(.8)
    owner, selected = inspect("selected", False)
    shot("pressed")
    if owner or selected[1:] != (0, 5):
        raise RuntimeError("Expected alpha selected with no Xdnd owner")
    time.sleep(.65)
    x("mousedown", 1)
    time.sleep(.15)
    owner, pressed = inspect("pressed", True)
    if owner:
        raise RuntimeError("A press started an external drag before the threshold")
    for pos in (20, 21, 28, 110, 310, 390):
        x("mousemove", "--window", src, pos, 120)
        time.sleep(.14)
        owner, lifted = inspect("inside", True)
        if owner:
            raise RuntimeError("Xdnd started inside the source")
    shot("lifted")
    if expected == "escape":
        x("key", "Escape")
        time.sleep(.2)
        inspect("escape", True)
    owners = set()
    for win, pos in [(src, 445), (src, 560), (dst, 20), (dst, 80), (dst, 160), (dst, 200)]:
        x("mousemove", "--window", win, pos, 120)
        time.sleep(.25)
        owner, outside = inspect("gap" if win == src else "target", True)
        if owner:
            owners.add(owner)
    shot("offered")
    x("mouseup", 1)
    time.sleep(1)
    _, released = inspect("released", False)
    shot("released")
    events = receiver.read_text(encoding="utf-8", errors="replace").splitlines()
    payloads = [s for s in events if s.startswith("xdnd ")]
    print("GTK", events)
    x("windowfocus", src, "mousemove", "--window", src, 18, 120, "click", 1)
    time.sleep(.25)
    x("key", "ctrl+a")
    time.sleep(.5)
    _, final = inspect("select all", False)
    if expected == "blur":
        if route != "rust" or pressed[0] == selected[0] or pressed[1:] != (1, 1) or owners or payloads:
            raise RuntimeError("Expected the original focus loss before lift")
        print("Original Rust lost focus on press. This is not a valid external drag control.")
        return
    if any(v != selected for v in (pressed, lifted, outside, released)):
        raise RuntimeError("Lost selection or field session before completion. See the pointer trace.")
    if final[1:] != (0, 10):
        raise RuntimeError("Could not select the unchanged source text after the drop")
    if expected == "alpha":
        if owners != {src} or payloads != ["xdnd 'alpha'"]:
            raise RuntimeError(f"Expected the source to own Xdnd and GTK to receive alpha once, got {owners} {payloads}")
    elif owners or payloads or any(s.startswith("motion ") for s in events):
        raise RuntimeError(f"Unexpected external drag for {expected}: {owners} {events}")
    print(route, "received", payloads[0] if payloads else "none", "source intact")

with tempfile.TemporaryDirectory() as work, log.open("wb") as stream, receiver.open("wb") as gtk, timeline.open("w") as steps:
    os.environ["XDG_RUNTIME_DIR"] = work
    page = Path(work, "FieldSource.loom")
    page.write_text('state note = "alpha beta"\nTextField("Note", text: $note).id("note").frame(width: 420, height: 240)\n')
    target = sp.Popen([sys.executable, "-Buc", receiver_code], stdout=gtk, stderr=sp.STDOUT, stdin=sp.DEVNULL)
    source = sp.Popen([program, page, "--size", "420x240", "--scale", "1", "--verbose"],
                      stdout=sp.DEVNULL, stderr=stream, stdin=sp.DEVNULL)
    try:
        dst, src = window("FieldReceiver"), window("FieldSource")
        drive()
    finally:
        print(log.read_text(encoding="utf-8", errors="replace")[-1900:])
        print(receiver.read_text(encoding="utf-8", errors="replace")[-550:])
        for proc in (source, target):
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except sp.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        x11.XCloseDisplay(display)
PY
