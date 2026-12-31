import os
import pathlib
import subprocess
import sys
import threading
import time

from PIL import Image

program, docs, out = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
ALL = "now,menu,round,blur,page,tight,wide,veil"
CASES = [
    ("glass", ALL, "colour", {"LOOM_GLASS": "gpui"}),
    ("glass-plain", ALL, "plain", {"LOOM_GLASS": "gpui"}),
    ("software", ALL, "colour", {}),
    ("software-plain", ALL, "plain", {}),
    ("liquid", "now,glass", "colour", {"LOOM_GLASS": "gpui"}),
]


def shot(path):
    subprocess.run(["import", "-silent", "-window", "root", str(path)], check=False, timeout=60)


def run(name, kinds, page, extra):
    folder = out / name
    folder.mkdir(parents=True)
    env = os.environ | {"PROBE_KINDS": kinds, "PROBE_PAGE": page, "PROBE_DOCS": docs} | extra
    heard = []
    with open(folder / "program.log", "wb") as log:
        process = subprocess.Popen([program, "--verbose", "--size", "1080x680"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)

    def read():
        for line in process.stdout:
            heard.append((time.monotonic(), line.decode(errors="replace").strip()))

    threading.Thread(target=read, daemon=True).start()

    def tell(command, wait=60):
        start = time.monotonic()
        process.stdin.write(f"{command}\n".encode())
        process.stdin.flush()
        while time.monotonic() - start < wait and process.poll() is None:
            if any(at >= start and text == f"probe: {command}" for at, text in heard):
                return time.monotonic()
            time.sleep(0.02)
        print(name, "no answer to", command)
        return time.monotonic()

    def series(word, start, seconds):
        while (now := time.monotonic() - start) < seconds and process.poll() is None:
            shot(folder / f"{word}-{int(now * 1000):05}.png")

    time.sleep(8)
    shot(folder / "before.png")
    try:
        start = tell("grow")
        series("grow", start, 16)
        time.sleep(3)
        shot(folder / "rest.png")
        if not page == "plain":
            tell("tick")
            time.sleep(2)
            shot(folder / "tick.png")
        start = tell("leave")
        series("leave", start, 10)
        time.sleep(1)
        shot(folder / "after.png")
    except BrokenPipeError:
        print(name, "the program ended")
    print(name, "exit", process.poll())
    for _, text in heard:
        print("  ", text)
    process.kill()
    process.wait()
    print((folder / "program.log").read_text(errors="replace")[-3000:])
    rest = folder / "rest.png"
    if page == "plain" and rest.exists():
        image = Image.open(rest).convert("RGB")
        for index, kind in enumerate(kinds.split(",")):
            x, y = 30 + index % 4 * 265, 30 + index // 4 * 330
            row = [image.getpixel((x + d, y + 120))[1] for d in range(-20, 6)]
            down = [image.getpixel((x + 100, y + 240 + d))[1] for d in range(-6, 20)]
            corner = [image.getpixel((x - d, y - d))[1] for d in range(-8, 14)]
            print(f"{kind:6} left {row}\n       below {down}\n       corner {corner}")


for case in CASES:
    if len(sys.argv) < 5 or case[0] in sys.argv[4].split(","):
        run(*case)
