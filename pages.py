"""Generate three initial-screen inputs for Loom's stock runtime-proof recorder."""
import argparse
import base64
import gzip
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys

STATS = Path("packages/StatisticsUI/Sources/StatisticsUI/Loom")
GRAPH = "viewsBySourceGraph"
SOURCE = f"chart:{GRAPH}#1"
DAYS = [1704067200 + day * 86400 for day in range(8)]
SERIES = [
    dict(id="y0", name="Channels", color="#2D96E8", values=[12, 31, 16, 5, 25, 16, 28, 8]),
    dict(id="y1", name="Search", color="#E5913D", values=[18, 8, 24, 15, 6, 9, 7, 22]),
]


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def inputs(app, out):
    import corpus

    telegram = out / "telegram"
    corpus.telegram(app, telegram)
    # Isolate the default screen from the app's unrelated zoom tests and scenarios.
    probe = telegram / "preview"
    probe.mkdir()
    for name in ("channel.statistics.loom", "statistics.overview.loom"):
        shutil.copyfile(app / STATS / name, probe / name)
    original = json.loads((app / STATS / "channel.statistics.mock.json").read_text())
    graph = dict(id=GRAPH, source=SOURCE, state="chart", kind="bars", series=SERIES,
                 x=DAYS, currency="", rate=1.0, zoomable=False, zoomed=False)
    charts = {key: dict(id=key, state="empty") for key in
              ("growthGraph", "followersGraph", "muteGraph", "topHoursGraph")}
    charts[GRAPH] = graph
    state = dict(peerId=original["state"]["peerId"],
                 data=dict(ready=True, loading=False, overview={}, charts=charts, posts=[]))
    source = probe / "channel.statistics.loom"
    write_json(source.with_suffix(".mock.json"),
               dict(width=original["width"], height=original["height"], state=state))
    yield source, SOURCE + ":range"

    for kind in ("bars", "stackedBars"):
        source = out / f"{kind}.loom"
        source.write_text(
            'state days = []\nstate columns = []\n'
            f'ChartPreview(type: .{kind}, x: days, series: columns, range: [0.25, 0.75])'
            '.frame(width: 336, height: 48).id("preview")\n', encoding="utf-8")
        write_json(source.with_suffix(".mock.json"),
                   dict(width=336, height=48, state=dict(days=DAYS, columns=SERIES)))
        yield source, "preview"


def check_projection(steps, element):
    # Read the recorder's first event and Swift display list. Never edit either stream.
    def token(text):
        return "s" + base64.b64encode(text.encode()).decode()

    with gzip.open(steps, "rb") as stream:
        for _ in range(2):
            size, = struct.unpack("<I", stream.read(4))
            packet = stream.read(size)
    rows = [line.split("\t", 3) for line in packet.decode().splitlines()]
    path, = [p for _, p, key, v in rows if key == "id" and v == token(element)]
    attrs = {key: v for _, p, key, v in rows if p == path}
    display, = [v for k, v in attrs.items() if k.startswith("display.")
                and v.startswith("[" + token("chartPreview") + ",")]
    if not all(token(item["id"]) in attrs["paint.series"] for item in SERIES):
        raise ValueError(f"{element} did not receive both series")
    rect = re.findall(r"d([0-9a-f]{16})", display.split(",[", 1)[1])[:4]
    return [struct.unpack(">d", bytes.fromhex(bits))[0] for bits in rect]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("app", "engine", "out", "swift"):
        parser.add_argument("--" + name, type=Path, required=name != "swift")
    args = parser.parse_args()
    proof = args.engine.resolve() / "rust/runtime-proof"
    sys.path.insert(0, str(proof))
    out = args.out.resolve()
    out.mkdir(parents=True)
    cases = list(inputs(args.app.resolve(), out))
    if args.swift is None:
        print(*(str(source) for source, _ in cases), sep="\n")
        return

    swift = args.swift.resolve(strict=True)
    os.environ.update(TZ="UTC", LC_ALL="C", SWIFT_DETERMINISTIC_HASHING="1")
    os.environ.pop("LOOM_PROOF_PROFILE", None)
    manifest = out / "results.jsonl"
    with manifest.open("x") as stream:
        for i, (source, _) in enumerate(cases):
            bundle = out / "bundles" / str(i)
            env = os.environ.copy()
            if out / "telegram" in source.parents:
                env["LOOM_PROOF_PROFILE"] = str(out / "telegram/profile")
            subprocess.run([swift, "prepare", source, bundle], check=True, env=env)
            row = dict(page=str(source), bundle=str(bundle), recorded=True)
            print(json.dumps(row), file=stream)
    subprocess.run([sys.executable, "-B", proof / "replay.py", "--manifest", manifest,
                    "--swift", swift, "--prepare-only"], check=True)
    rects = {}
    for i, (source, element) in enumerate(cases):
        frame = check_projection(out / "projection" / str(i) / "steps.gz", element)
        rects[source.name] = frame
        write_json(out / "rects.json", rects)
        print(source.name, element, "Swift initial display frame", frame)


if __name__ == "__main__":
    main()
