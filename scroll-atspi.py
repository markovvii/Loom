import os
import subprocess
import sys
import time
from pathlib import Path

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib

exe, case, logfile = sys.argv[1:]
log = Path(logfile)
ack = Path(os.environ["XDG_RUNTIME_DIR"]) / "scroll.read"
target = "LoomDesktopTests.ScrollValueWindowTests/testATSPIMovesTheVisibleScrollBar"


def children(node):
    node.clear_cache()
    for i in range(node.get_child_count()):
        item = node.get_child_at_index(i)
        if item:
            yield item


def scrollbars(root):
    for item in children(root):
        item.clear_cache()
        if item.get_role() == Atspi.Role.SCROLL_BAR and item.get_name() == "History":
            yield item
        yield from scrollbars(item)


def read(proc, expected, marker, seconds):
    deadline = time.monotonic() + seconds
    last = None
    while proc.poll() is None and time.monotonic() < deadline:
        for _ in range(32):
            if not GLib.MainContext.default().iteration(False):
                break
        try:
            bars = [bar for app in children(Atspi.get_desktop(0))
                    if app.get_process_id() == proc.pid for bar in scrollbars(app)]
            if len(bars) == 1:
                value = bars[0].get_value_iface()
                if not value:
                    raise RuntimeError("History has no AT-SPI Value interface")
                state = (Atspi.Value.get_minimum_value(value), Atspi.Value.get_current_value(value),
                         Atspi.Value.get_maximum_value(value))
                if state != last:
                    print(case, "AT-SPI History [minimum, current, maximum]", state, flush=True)
                last = state
                if state == (0, expected, 100) and marker in log.read_text(errors="replace"):
                    return value
            else:
                last = f"{len(bars)} matching scroll bars"
        except GLib.Error as error:
            last = str(error)
        time.sleep(0.08)
    raise RuntimeError(f"History did not reach {expected} with {marker}, last AT-SPI result {last}")


def run(proc):
    value = read(proc, 0, "QA-SCROLL ready ", 16)
    print(case, "AT-SPI SetCurrentValue(50)", flush=True)
    if Atspi.Value.set_current_value(value, 50.0) is False:
        raise RuntimeError("AT-SPI rejected the value")
    read(proc, 50, "QA-SCROLL settled ", 10)
    ack.touch(exist_ok=False)
    status = proc.wait(timeout=6)
    if status or "Executed 1 test, with 0 failures" not in log.read_text(errors="replace"):
        raise RuntimeError(f"window assertions failed, exit={status}")
    print(case, "AT-SPI readback and host offset verified", flush=True)


bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
for prop, setting in [("ScreenReaderEnabled", False), ("IsEnabled", True)]:
    bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                  GLib.Variant("(ssv)", ("org.a11y.Status", prop, GLib.Variant("b", setting))), None, 0, 5000, None)
Atspi.init()
try:
    with log.open("wb") as stream:
        env = dict(os.environ, LOOM_SCROLL_CASE=case, LOOM_SCROLL_ACK=str(ack))
        proc = subprocess.Popen([exe, target], env=env, stdout=stream, stderr=subprocess.STDOUT)
        try:
            run(proc)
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
