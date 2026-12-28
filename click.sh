#!/usr/bin/env bash
set -euo pipefail
case "$2" in swift) flag=0 ;; rust) flag=1 ;; *) exit 2 ;; esac
case "$3" in original|fixed) ;; *) exit 2 ;; esac
test -x "$1"
: "${OUT_BASE:?set OUT_BASE to the artifact prefix}"
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11 TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0
export TG_RUST_UI="$flag" TG_RUST_KEYS="$flag" TG_RUST_UI_PAGES="$flag"
xvfb-run -a -s '-screen 0 960x540x24' dbus-run-session -- /usr/bin/python3 -Bu - "$@" <<'PY'
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile
import time

program, route, version = sys.argv[1:]
base = os.environ["OUT_BASE"]
red = route == "rust" and version == "original"
log = Path(base + "-verbose.log")
pattern = re.compile(r'LoomDesktop: field (\d+) "([^"]*)" selection (\d+)\.\.(\d+) marked (\S+) undo (\d+)')
clip = """
import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk
print(repr(Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_text()))
"""

def x(*args):
    return sp.check_output(["xdotool", *args], text=True, timeout=35).strip()

def inspect(step):
    time.sleep(.45)
    if source.poll() is not None:
        raise RuntimeError(f"LoomDesktop exited with status {source.returncode}")
    rows = pattern.findall(log.read_text(encoding="utf-8", errors="replace"))
    if not rows:
        raise RuntimeError(f"{step}: no field traces")
    session, text, anchor, caret, marked, undo = rows[-1]
    print(step, "records", len(rows), "session", session, repr(text), "selection", anchor, caret,
          "marked", marked, "undo", undo)
    if (int(session) >= 2**31) != (route == "rust") or marked != "none":
        raise RuntimeError(f"{step}: unexpected input route or composition")
    return session, text, int(anchor), int(caret)

def shot(step):
    sp.run(["import", "-window", "root", base + "-" + step + ".png"], timeout=8, check=True)

def check(window):
    print(route, version, "window", window)
    x("windowmove", window, "70", "90", "windowfocus", window)
    time.sleep(.9)
    if x("getwindowfocus", "-f") != window:
        raise RuntimeError("Source did not get X11 keyboard focus")
    initial = sp.check_output([sys.executable, "-Buc", clip], text=True, timeout=8).strip()
    print("initial CLIPBOARD", initial)
    if initial != "None":
        raise RuntimeError("Expected an empty private Xvfb clipboard")
    x("mousemove", "--window", window, "200", "120", "click", "1")
    clicked = inspect("click at end")
    shot("before")
    x("key", "z")
    typed = inspect("type z")
    shot("typed")
    time.sleep(.65)
    x("mousemove", "--window", window, "18", "120", "click", "--repeat", "2", "--delay", "100", "1")
    word = inspect("double-click alpha")
    shot("word")
    x("key", "ctrl+c")
    time.sleep(.35)
    copied = sp.check_output([sys.executable, "-Buc", clip], text=True, timeout=8).strip()
    print("Ctrl+C CLIPBOARD", copied)
    Path(base + "-clipboard.txt").write_text(copied + "\n", encoding="utf-8")
    time.sleep(.65)
    x("mousemove", "--window", window, "18", "120", "click", "1")
    again = inspect("single click in the selected word")
    x("key", "y")
    second = inspect("type y")
    shot("after")
    time.sleep(.65)
    x("click", "--repeat", "2", "--delay", "100", "1")
    reread = inspect("double-click the first word again")
    print("session sequence", [r[0] for r in (clicked, typed, word, again, second, reread)])
    if clicked[1:] != ("alpha beta", 10, 10) or word[2:] != (0, 5) or again[2:] != (1, 1):
        raise RuntimeError("The test did not click the intended caret positions and word")
    if red:
        if (any(r[1] != "alpha beta" for r in (typed, word, again, second, reread)) or
                reread[2:] != (0, 5) or len({clicked[0], word[0], again[0]}) != 3):
            raise RuntimeError("The predicted original focus loss was not observed")
        print("Observed original Rust focus loss. Both typed characters missing on the next press.")
    else:
        if typed[1:] != ("alpha betaz", 11, 11) or word[1] != "alpha betaz":
            raise RuntimeError("The first typed character did not persist")
        if second[1:] != ("aylpha betaz", 2, 2) or reread[1:] != ("aylpha betaz", 0, 6):
            raise RuntimeError("Typing after clicking the selection did not persist")
        if copied != "'alpha'":
            raise RuntimeError("Ctrl+C did not deliver the selected word to CLIPBOARD")
        print("Both edits persisted, and Ctrl+C delivered exactly alpha.")

with tempfile.TemporaryDirectory() as work, log.open("wb") as stream:
    os.environ["XDG_RUNTIME_DIR"] = work
    page = Path(work, "FieldSource.loom")
    page.write_text('state note = "alpha beta"\nTextField("Note", text: $note).id("note").frame(width: 420, height: 240)\n')
    source = sp.Popen([program, page, "--size", "420x240", "--scale", "1", "--verbose"],
                      stdout=sp.DEVNULL, stderr=stream, stdin=sp.DEVNULL)
    try:
        check(x("search", "--sync", "--onlyvisible", "--name", "^FieldSource$"))
    finally:
        print(log.read_text(encoding="utf-8", errors="replace")[-2400:])
        if source.poll() is None:
            source.terminate()
            try:
                source.wait(timeout=3)
            except sp.TimeoutExpired:
                source.kill()
                source.wait()
PY
