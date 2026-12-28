import os
import re
import subprocess
import sys
import time
from pathlib import Path

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib

exe, label, logfile = sys.argv[1:]
log = Path(logfile)
rust = label.endswith("-rust")
baseline = label == "before-rust"
target = "LoomDesktopTests.HostedAccessWindowTests/testNativePressAfterHostReadsAgain"
pair = r"First=\d+/0,Second=\d+/0"


def transcript():
    return log.read_text(errors="replace")


def wait(check, reason, seconds):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        for _ in range(32):
            if not GLib.MainContext.default().iteration(False):
                break
        try:
            found = check()
            if found:
                return found
        except GLib.Error:
            pass
        if proc.poll() is not None:
            break
        time.sleep(0.08)
    raise RuntimeError(reason)


def children(node):
    node.clear_cache()
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child:
            yield child


def buttons(node):
    for child in children(node):
        child.clear_cache()
        if child.get_role_name() == "push button" and child.get_name() in ("First", "Second"):
            yield child
        yield from buttons(child)


def press_second(phase):
    seen = []

    def scan():
        for app in children(Atspi.get_desktop(0)):
            if app.get_process_id() != proc.pid:
                continue
            nodes = list(buttons(app))
            names = [item.get_name() for item in nodes]
            if not seen or names != seen[-1]:
                print(label, phase, "AT-SPI buttons", names, flush=True)
            seen.append(names)
            if phase == "control" or not baseline:
                if sorted(names) != ["First", "Second"]:
                    return None
            for item in nodes:
                if item.get_name() == "Second":
                    action = item.get_action_iface()
                    if action:
                        for index in range(Atspi.Action.get_n_actions(action)):
                            if Atspi.Action.get_action_name(action, index) in ("click", "press"):
                                return action, index
        return None

    try:
        action, index = wait(scan, "Second has no accessible click", 13 if phase == "control" else 4)
    except RuntimeError:
        if phase == "refreshed" and baseline and len(seen) >= 5 and all(set(x) == {"First"} for x in seen[-5:]):
            return False
        raise
    if not Atspi.Action.do_action(action, index):
        raise RuntimeError("AT-SPI refused the action")
    print(label, phase, "AT-SPI invoked Second", flush=True)
    return True


def run():
    press_second("control")
    wait(lambda: "QA-WINDOW ready " in transcript(), "no second description through the host", 8)
    text = transcript()
    expected = str(rust).lower()
    initial = re.search(rf"QA-WINDOW press 1 second rust={expected} ({pair})", text)
    if not initial or "unexpected-route" in text:
        raise RuntimeError("invalid renderer or first action")
    keys = initial[1]
    if keys.split(",")[0].split("=")[1] == keys.split(",")[1].split("=")[1]:
        raise RuntimeError("the control already has duplicate targets")
    if any(f"QA-WINDOW forward {n} {keys}" not in text for n in (1, 2)):
        raise RuntimeError("both original targets must reach the host twice")
    ready = re.search(r"QA-WINDOW ready ([^\r\n]+)", text)[1]
    if not (re.fullmatch(r"First=\d+/0", ready) if baseline else ready == keys):
        raise RuntimeError("unexpected refreshed targets: " + ready)
    time.sleep(0.35)
    invoked = press_second("refreshed")
    status = proc.wait(timeout=29 if not invoked else 7)
    text = transcript()
    events = re.findall(r"QA-WINDOW press \d+ (\w+)", text)
    wanted = ["second", "first" if baseline else "second"] if invoked else ["second"]
    if status != int(baseline) or events != wanted or "unexpected-route" in text:
        raise RuntimeError(f"status={status}, events={events}, expected {wanted}")
    if baseline and "AT-SPI must invoke Second twice" not in text:
        raise RuntimeError("unrelated XCTest failure")
    if not baseline and "Executed 1 test, with 0 failures" not in text:
        raise RuntimeError("missing XCTest success")
    result = "wrong action" if baseline and invoked else "Second missing" if baseline else "correct action"
    print(label, result, events, flush=True)


bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
for prop, value in [("ScreenReaderEnabled", False), ("IsEnabled", True)]:
    bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                  GLib.Variant("(ssv)", ("org.a11y.Status", prop, GLib.Variant("b", value))), None, 0, 5000, None)
Atspi.init()
try:
    with log.open("wb") as stream:
        proc = subprocess.Popen([exe, target], stdout=stream, stderr=subprocess.STDOUT)
        try:
            run()
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
finally:
    Atspi.exit()
