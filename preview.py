"""Time complete warm LPX1 checkpoints from a retained Loom GPUI window.

Each checkpoint in the same window and presenter replays a recorded state/clock event,
draws, reads pixels back and writes RGBA to stdout. Durations include these steps.
There is no isolated GPU timer. Startup, the first four checkpoints of each workload,
Swift projection, image verification and shutdown are outside the timed blocks.
"""
import base64
import collections
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import re
import statistics
import struct
import subprocess as sp
import sys
import tempfile
import threading
import time

SIZES = ((2, 8), (2, 31), (4, 365), (6, 1000))
HEIGHT = 48
WARM = 4
SAMPLES = 12
ROUNDS = 4
MODES = ("steady", "range", "changed")
RENDERERS = ("mapped", "after")
PATCHES = {
    "enable.patch": "1f8afcbd0f903c453333c89d6ed811149023c37c4432c24f61f1281848a48e34",
    "grid.patch": "caa65f167e1588d3263dfdf4c117ee2940df64cdc6e4529bdb7cb27c7260280e",
    "bars.patch": "d31b1fae65f84c4db82730e5f1117fb86d9f308e000bfa82b25b1c64cac9f74e",
}
# Independent prior observation, 336 x 48 standalone preview on the same Linux build.
PRIOR = {
    ("mapped", 1): "4fedd072295f64e6e7538f01903feedb1f67c269a14345cdc9996984361c318e",
    ("mapped", 2): "8e6494505d8ef25d181e9738ba94a52c0d8fbec23caa44c685826dff6a5d46fe",
    ("after", 1): "8b57d2e9b625c7b37fd1a166e47aa79b6a9bebe95d34d06e6caf15b219329338",
    ("after", 2): "4a4baecced0a598cdb79e00033eb021242af2115bd08ea3a069ccac6cecd897f",
}
COLORS = ("#2D96E8", "#E5913D", "#49A457", "#D85046", "#8664CA", "#239CA4")
NAMES = ("Channels", "Search", "Groups", "Links", "Other", "Direct")
ORIGINAL = ([12,31,16,5,25,16,28,8], [18,8,24,15,6,9,7,22])
BLOCK = WARM + SAMPLES
SOURCE = '''state days = []
state columns = []
state lower = 0.25
ChartPreview(type: .bars, x: days, series: columns, range: [lower, 0.75]).frame(width: WIDTH, height: 48).id("preview")
'''


def digest(path):
    out = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024*1024), b""):
            out.update(chunk)
    return out.hexdigest()


def write(path, data):
    path.write_text(json.dumps(data, indent=2, allow_nan=False) + "\n")


def columns(count, n, seed):
    rng = random.Random(20261228 + seed)
    return [dict(id="y" + str(k), name=NAMES[k], color=COLORS[k],
                 values=ORIGINAL[k] if n == 8 and seed == 0 else [5 + rng.getrandbits(5) for _ in range(n)])
            for k in range(count)]


def fixture(count, n, width):
    original = columns(count, n, 0)
    actions = [dict(advance=1000.0/60)] * BLOCK
    actions += [{"set":{"lower":0.25 + 0.01 * step}} for step in range(1, BLOCK+1)]
    actions += [{"set":{"columns":columns(count, n, step)}} for step in range(1, BLOCK+1)]
    actions += [{"set":{"columns":original, "lower":0.25}}]
    return dict(width=width, height=HEIGHT, actions=actions,
                state=dict(days=[1704067200+i*86400 for i in range(n)], columns=original))


def packet(stream):
    length, = struct.unpack("<I", stream.read(4))
    if length > 256 << 20: raise ValueError("oversized projection")
    value = stream.read(length)
    if len(value) != length: raise ValueError("incomplete projection")
    return value


def validate_sequence(hashes, series=False):
    if len(set(hashes[:1+BLOCK])) != 1:
        raise ValueError("unchanged chart unexpectedly changed")
    if len(set(hashes[BLOCK:2*BLOCK+1])) != (1 if series else BLOCK + 1):
        raise ValueError("range movement differs from expectation")
    if len(set(hashes[2*BLOCK:3*BLOCK+1])) != BLOCK + 1:
        raise ValueError("changed series did not yield distinct charts")
    if any(h != hashes[0] for h in hashes[3*BLOCK+1:]):
        raise ValueError("original chart did not return after restoring the input")


def check_projection(events, count, width, total):
    token = lambda name: "s" + base64.b64encode(name.encode()).decode()
    series = []
    with events.open("rb") as stream:
        for step in range(total):
            packet(stream)
            rows = [line.split("\t", 3) for line in packet(stream).decode().splitlines()]
            path, = [p for _, p, key, v in rows if key == "id" and v == token("preview")]
            attrs = {key:v for _, p, key, v in rows if p == path}
            display, = [v for k,v in attrs.items() if k.startswith("display.")
                        and v.startswith("[" + token("chartPreview") + ",")]
            bits = re.findall(r"d([0-9a-f]{16})", display.split(",[",1)[1])[:4]
            rect = [struct.unpack(">d", bytes.fromhex(x))[0] for x in bits]
            if rect != [0,0,width,HEIGHT]: raise ValueError(("preview bounds", step, rect))
            data = attrs["paint.series"]
            if not all(token("y" + str(k)) in data for k in range(count)):
                raise ValueError("Swift projection dropped a series")
            series.append(hashlib.sha256(data.encode()).hexdigest())
        if stream.read(1): raise ValueError("unexpected projection tail")
    validate_sequence(series,True)


def prepare(swift, tmp, count, n, width):
    source, bundle = tmp / "bars.loom", tmp / "bundle"
    source.write_text(SOURCE.replace("WIDTH",str(width)))
    source.with_suffix(".mock.json").write_text(json.dumps(fixture(count,n,width)))
    sp.run([swift, "prepare", source, bundle], check=True, timeout=180)
    total = int((bundle / "steps").read_text())
    plan = json.loads((bundle / "script.json").read_text())["scripts"]
    if len(plan) != 1 or total != 3 * BLOCK + 5 or total != 1 + len(plan[0]["steps"]):
        raise ValueError(("unexpected checkpoint count", total))
    hosts, events = tmp / "hosts", tmp / "events"
    hosts.touch()
    with events.open("wb") as stream:
        sp.run([swift, "project", bundle, hosts], stdout=stream, check=True, timeout=240)
    check_projection(events,count,width,total)
    return bundle, hosts, events, total


def capture(binary, params, width, scale):
    bundle, hosts, events, total = params
    w, h = width * scale, HEIGHT * scale
    headers = [struct.pack("<4sIIII", b"LPX1", i, scale, w, h) for i in range(total)]
    pictures = [bytearray(w*h*4) for _ in headers]
    times = [0] * total
    # Feed the exact Swift projection through a regular file. Read synchronously, with
    # allocations and every expensive pixel check outside the timed blocks.
    with events.open("rb") as source, tempfile.TemporaryFile() as errors:
        start = time.perf_counter_ns()
        with sp.Popen([binary,bundle,hosts,str(scale)], stdin=source, stdout=sp.PIPE, stderr=errors) as p:
            expiration = threading.Timer(180, p.kill)
            expiration.start()
            try:
                for i, header in enumerate(headers):
                    if p.stdout.read(20) != header:
                        raise ValueError(f"{binary.name} invalid LPX1 header at frame {i}")
                    if p.stdout.readinto(pictures[i]) != len(pictures[i]):
                        raise ValueError(f"{binary.name} incomplete RGBA at frame {i}")
                    times[i] = time.perf_counter_ns()
                if p.stdout.read(1) or p.wait() != 0:
                    raise ValueError(f"invalid capture exit or extra output from {binary.name}")
                finish = time.perf_counter_ns()
                errors.seek(0)
                table = [line.split() for line in errors.read().decode(errors="replace").splitlines() if line.startswith("retained ")]
                if len(table) != total or [int(row[1]) for row in table] != list(range(total)):
                    raise ValueError("missing retained-window timing")
                saved = [dict(built_ms=int(row[2])/1e6, total_ms=int(row[3])/1e6, forced=row[4]=="true") for row in table]
            except Exception:
                if p.poll() is None: p.kill()
                p.wait()
                errors.seek(0)
                print(errors.read(1200).decode(errors="replace"), file=sys.stderr)
                raise
            finally:
                expiration.cancel()
    hashes = [hashlib.sha256(frame).hexdigest() for frame in pictures]
    validate_sequence(hashes)
    # A border or a uniform fallback by itself must not qualify as a rendered series.
    rgb = pictures[0]
    vivid = sum(max(rgb[i:i+3]) - min(rgb[i:i+3]) > 50
                for y in range(h//5, 4*h//5, 2)
                for i in range((y*w+w//3)*4, (y*w+2*w//3)*4, 8))
    if vivid < 8: raise ValueError("no colored bars inside selection")
    record = dict(version=binary.name, first_ms=(times[0]-start)/1e6, process_ms=(finish-start)/1e6,
                  first_sha256=hashes[0], frames_sha256=hashlib.sha256("".join(hashes).encode()).hexdigest(),
                  colored_samples=vivid, distinct_frames=len(set(hashes)), frames=total, timings={})
    for j, mode in enumerate(MODES):
        a = j * BLOCK + WARM
        b = a + SAMPLES
        data = [(times[k] - times[k-1])/1e6 for k in range(a+1,b+1)]
        record["timings"][mode] = dict(ms_frame=(times[b]-times[a])/1e6/SAMPLES,
                                      median_ms=statistics.median(data), frame_intervals_ms=data,
                                      forced=sum(d['forced'] for d in saved[a+1:b+1]),
                                      build_ms=statistics.median(d['built_ms'] for d in saved[a+1:b+1]),
                                      readback_ms=statistics.median(d['total_ms']-d['built_ms'] for d in saved[a+1:b+1]))
    return record


def summarize(rows, mode):
    def values(version):
        return [r["timings"][mode]["ms_frame"] for r in rows if r["version"] == version]
    left, right = map(values, RENDERERS)
    if len(left) != len(right) or len(left) != ROUNDS: raise ValueError("incomplete pairs")
    ratios = [b/a for a,b in zip(left,right)]
    return dict(workload=mode, mapped_ms=statistics.median(left), after_ms=statistics.median(right),
                paired_ms=statistics.median([b-a for a,b in zip(left,right)]),
                paired_ratio=statistics.median(ratios), ratio_range=[min(ratios), max(ratios)],
                paired_ratios=ratios, after_faster_pairs=sum(x<1 for x in ratios))


def run_cell(root, out, params, count, n, width, scale):
    key = f"{count}x{n}-w{width}-{scale}x"
    bundle, hosts, events, total = params
    meta = dict(series=count, samples=n, width=width, height=HEIGHT, scale=scale,
                fixture="standalone" if width == 336 else "wide",
                expected_bar_slots_per_series=min(n, width * scale),
                input_sha256=digest(bundle/"page.mock.json"), events_sha256=digest(events),
                hosts_sha256=digest(hosts), rows=[])
    rows = meta["rows"]
    for pair in range(ROUNDS):
        order = RENDERERS if pair % 2 == 0 else RENDERERS[::-1]
        for version in order:
            row = capture(root/version, params, width, scale)
            row.update(pair=pair+1)
            if sys.platform=="linux" and (count,n,width)==(2,8,336):
                row["matches_prior_linux"] = row["first_sha256"] == PRIOR[version,scale]
                print(key,version,"matches prior standalone Linux pixels",row["matches_prior_linux"])
            rows.append(row)
            write(out/(key+".json"),meta)
    meta["stable_replays"] = {v:len({r["frames_sha256"] for r in rows if r["version"] == v})==1
                              for v in RENDERERS}
    meta["versions_differ"] = rows[0]["frames_sha256"] != rows[1]["frames_sha256"]
    meta["summary"] = [summarize(rows,mode) for mode in MODES]
    write(out/(key+".json"),meta)
    for result in meta["summary"]:
        print(f"{key:22} {result['workload']:8} quads {result['mapped_ms']:.3f} ms  paths {result['after_ms']:.3f} ms  "
              f"paired ratio {result['paired_ratio']:.3f}, range {result['ratio_range'][0]:.3f}..{result['ratio_range'][1]:.3f}")
    return {k:v for k,v in meta.items() if k != "rows"}


def main():
    root, out = (Path(arg).resolve(strict=True) for arg in sys.argv[1:])
    swift = root / "loom-runtime-record"
    for name in list(os.environ):
        if name.startswith(("LOOM_PROOF_", "LOOM_CAPTURE_")): os.environ.pop(name)
    os.environ.update(TZ="UTC",LC_ALL="C",SWIFT_DETERMINISTIC_HASHING="1",TG_RUST_TOKENS="1",
                      LOOM_PROOF_SLOT_AUDIT="1",LOOM_CAPTURE_RETAIN_RESOURCES="1",
                      LOOM_PROOF_LOCALE_HOST=str(swift))
    hashes = {p:digest(root/p) for p in [*PATCHES,*RENDERERS,swift.name]}
    for file,want in PATCHES.items():
        if hashes[file]!=want: raise RuntimeError(f"unexpected {file} in recorders")
    if hashes["mapped"] == hashes["after"]: raise RuntimeError("identical binaries")
    build = dict(platform=platform.platform(), machine=platform.machine(), python=platform.python_version(),
                 host=os.getenv("PLATFORM"), build=os.getenv("BUILD"), head=os.getenv("RUNNER_HEAD"),
                 swift_base=(root/"base").read_text().strip(), engine=os.getenv("ENGINE"), sha256=hashes, pairs=ROUNDS,
                 warmup_per_block=WARM, timed_frames_per_block=SAMPLES, metric=__doc__)
    print(json.dumps(build))
    write(out/"build.json",build)
    summary = {}
    failed = []
    for count,n in SIZES:
        for width in ([336,n] if n>336 else [336]):
            with tempfile.TemporaryDirectory() as work:
                try:
                    params = prepare(swift,Path(work),count,n,width)
                except Exception as e:
                    failed.append([count,n,width,"prepare",str(e)])
                    print("failed:",failed[-1],file=sys.stderr)
                    write(out/"errors.json",failed)
                    continue
                for scale in (1,2):
                    key = f"{count}x{n}-w{width}-{scale}x"
                    try:
                        summary[key] = run_cell(root,out,params,count,n,width,scale)
                    except Exception as e:
                        failed.append([key,str(e)])
                        print("failed:",failed[-1],file=sys.stderr)
                        write(out/"errors.json",failed)
                    write(out/"summary.json",summary)
    if failed or len(summary) != 12: raise SystemExit("incomplete measurements")


if __name__ == "__main__":
    main()
