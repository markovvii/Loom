import collections
import os
import pathlib
import subprocess
import sys
import threading
import time

from PIL import Image

program, docs, out, kind = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3]), sys.argv[4]
modes = {"glass": {"LOOM_GLASS": "gpui"}, "ground": {"LOOM_GLASS": "gpui", "PROBE_GROUND": "1"}, "overlap": {"LOOM_GLASS": "gpui", "PROBE_GROUND": "1", "PROBE_STEP": "150"}}
modes |= {f"gpu-{name}": look | {"GPUI_RENDERER": "wgpu"} for name, look in modes.items()}


def shot(path):
    subprocess.run(["import", "-silent", "-window", "root", "-crop", "1080x680+0+0", "+repage", str(path)], check=False, timeout=60)
    image = Image.open(path).convert("RGB")
    return "BLACK" if max(high for _, high in image.getextrema()) == 0 else "drawn"


def run(mode, page, steps):
    folder = out / f"{kind.replace(chr(44), chr(43))}-{mode}-{page}-{steps[0][0]}"
    folder.mkdir(parents=True)
    env = os.environ | {"RUST_LOG": "warn", "PROBE_KINDS": kind, "PROBE_PAGE": page, "PROBE_DOCS": docs, "PROBE_SLOW": "14"} | modes[mode]
    heard, seen = [], []
    with open(folder / "program.log", "wb") as log:
        process = subprocess.Popen([program, "--verbose", "--size", "1080x680"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)
    threading.Thread(target=lambda: [heard.append((time.monotonic(), line.decode(errors="replace").strip())) for line in process.stdout], daemon=True).start()
    time.sleep(6)
    seen.append(("before", shot(folder / "before.png")))
    for command, seconds in steps:
        start = time.monotonic()
        process.stdin.write(f"{command}\n".encode())
        process.stdin.flush()
        while time.monotonic() - start < 30 and not any(at >= start and text == f"probe: {command}" for at, text in heard):
            time.sleep(0.02)
        start = time.monotonic()
        while (now := time.monotonic() - start) < seconds:
            seen.append((f"{command}-{int(now * 1000)}", shot(folder / f"{command}-{int(now * 1000):05}.png")))
            time.sleep(0.4)
        time.sleep(1)
        seen.append((f"{command}-end", shot(folder / f"{command}-end.png")))
    maps = pathlib.Path(f"/proc/{process.pid}/maps")
    drivers = sorted({line.split("/")[-1] for line in maps.read_text().splitlines() if "vulkan" in line or "gallium" in line}) if maps.exists() else []
    status = process.poll()
    process.kill()
    process.wait()
    lines = (folder / "program.log").read_text(errors="replace").splitlines()
    print(f"== {folder.name} exit {status} drivers {drivers}")
    print("   black:", [name for name, look in seen if look == "BLACK"])
    print("   drawn:", [name for name, look in seen if look == "drawn"])
    for line, count in collections.Counter(line.split("\t")[-1] for line in lines).most_common(12):
        print("  ", count, line[:300])
    print("  ", sorted({text for _, text in heard if "effects" in text}))
    if page == "plain":
        image = Image.open(folder / f"{steps[0][0]}-end.png").convert("RGB")
        print("   left  ", [image.getpixel((30 + d, 150))[1] for d in range(-20, 6)])
        print("   below ", [image.getpixel((130, 270 + d))[1] for d in range(-6, 20)])
        print("   corner", [image.getpixel((30 - d, 30 - d))[1] for d in range(-8, 14)])


for mode in sys.argv[5].split(","):
    run(mode, "colour", [("show", 1), ("tick", 1), ("leave", 9)])
    run(mode, "colour", [("grow", 11)])
    if "," not in kind:
        run(mode, "plain", [("show", 1)])
