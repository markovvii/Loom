#!/usr/bin/env bash
set -euo pipefail
case "$2" in swift) flag=0 ;; rust) flag=1 ;; *) exit 2 ;; esac
case "$3" in original|fixed) ;; *) exit 2 ;; esac
test -x "$1"
test -n "$OUT_BASE"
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
document = Path(base + "-source.loom")
document.write_text('''state note = "x"
state log = ""
TextField("Note", text: $note).id("note").frame(width: 420, height: 240)
    .onRemove { log = log + "R"; note = log }
''', encoding="utf-8")
clip = """
import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk
print(repr(Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_text()))
"""

def x(*args):
    return sp.check_output(["xdotool", *args], text=True, timeout=35).strip()

def clipboard():
    return sp.check_output([sys.executable, "-Buc", clip], text=True, timeout=8).strip()

def shot(step):
    sp.run(["import", "-window", "root", base + "-" + step + ".png"], timeout=8, check=True)

def inspect(step, expected, selection=None):
    until = time.monotonic() + 4
    want = (expected, *(selection or (len(expected), len(expected))))
    time.sleep(.35)
    while True:
        if source.poll() is not None:
            raise RuntimeError(f"LoomDesktop exited with status {source.returncode}")
        rows = pattern.findall(log.read_text(encoding="utf-8", errors="replace"))
        if rows:
            session, text, anchor, caret, marked, undo = rows[-1]
            if (not int(session) or (int(session) >= 2**31) != (route == "rust")
                    or any(row[0] != session or row[4] != "none" for row in rows)):
                raise RuntimeError(f"{step}: unexpected route, changed session or composition")
            if (text, int(anchor), int(caret)) == want:
                print(step, "session", session, "text", repr(text), "selection", anchor, caret, "undo", undo)
                return
        if time.monotonic() >= until:
            shot("unexpected")
            raise RuntimeError(f"{step}: expected {want!r}, last record {rows[-1:]}")
        time.sleep(.05)

def check(window):
    print(route, version, "window", window, "TG_RUST_KEYS", os.environ["TG_RUST_KEYS"])
    x("windowmove", window, "70", "90", "windowfocus", window)
    time.sleep(.9)
    if x("getwindowfocus", "-f") != window or clipboard() != "None":
        raise RuntimeError("Expected the focused test window and an empty X11 clipboard")
    x("mousemove", "--window", window, "200", "120", "click", "1")
    inspect("click at end", "x")
    x("key", "Home")
    inspect("Home reached the start", "x", (0, 0))
    x("key", "BackSpace")
    inspect("Backspace at the start", "x", (0, 0))
    x("key", "End")
    inspect("Backspace at the start kept the nonempty field", "x")
    x("key", "BackSpace")
    inspect("ordinary deletion", "")
    shot("empty")
    copied = []
    for n, letter in enumerate(("a", "b"), 1):
        if n == 2:
            x("key", "BackSpace")
            inspect("ordinary deletion of the selection", "")
        x("key", "BackSpace")
        time.sleep(.35)
        x("key", "End")
        marker = "" if red else "R" * n
        inspect(f"empty Backspace {n}, then End", marker)
        shot(f"remove-{n}")
        x("key", letter)
        text = marker + letter
        inspect(f"type {letter}", text)
        x("key", "ctrl+a")
        inspect("select all", text, (0, len(text)))
        x("key", "ctrl+c")
        time.sleep(.35)
        actual = clipboard()
        print(f"Ctrl+C {n} CLIPBOARD", actual)
        copied.append(actual)
        Path(base + "-clipboard.txt").write_text("\n".join(copied) + "\n", encoding="utf-8")
        if actual != repr(text):
            raise RuntimeError(f"Expected {text!r} in CLIPBOARD, got {actual}")
    print("Both empty Backspaces lost in original Rust." if red else "Each empty Backspace ran onRemove once.")

with tempfile.TemporaryDirectory() as work, log.open("wb") as stream:
    os.environ["XDG_RUNTIME_DIR"] = work
    page = Path(work, "FieldRemove.loom")
    page.write_bytes(document.read_bytes())
    source = sp.Popen([program, page, "--size", "420x240", "--scale", "1", "--verbose"],
                      stdout=sp.DEVNULL, stderr=stream, stdin=sp.DEVNULL)
    try:
        check(x("search", "--sync", "--onlyvisible", "--name", "^FieldRemove$"))
    finally:
        print(log.read_text(encoding="utf-8", errors="replace")[-2600:])
        if source.poll() is None:
            source.terminate()
            try:
                source.wait(timeout=3)
            except sp.TimeoutExpired:
                source.kill()
                source.wait()
PY
