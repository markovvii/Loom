"""Windows LoomDesktop CLI probe, using the same installed CLI as package.sh.

Run WheelProbe.py before or after from Devkit/desktop after packaging that build.
Run WheelProbe.py compare after both. Only Python's standard library is needed.
The directory defaults to RUNNER_TEMP/records/scroll, or set WIN_SCROLL_DIR.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import zlib

STORY = r"""state begins = 0
state changes = 0
state ends = 0
state lastList = "none"
state lastY = 0
state trail = "events"

on liveScroll(phase, y, id, t) {
    if phase == "began" { begins = begins + 1 }
    if phase == "changed" { changes = changes + 1 }
    if phase == "ended" { ends = ends + 1 }
    lastList = id
    lastY = y
    let listCode = id == "inner" ? "i" : (id == "outer" ? "o" : "?")
    let phaseCode = phase == "began" ? "B" : (phase == "changed" ? "C" : (phase == "ended" ? "E" : "?"))
    trail = trail + " " + listCode + phaseCode + str(y)
}

VStack(spacing: 0) {
    Text("began \(begins)   changed \(changes)   ended \(ends)").weight(.semibold).frame(width: 480, height: 28).id("counts")
    Text("last \(lastList) \(lastY)").frame(width: 480, height: 28).id("last")
    Text(trail).font(size: 12).lineLimit(1).frame(width: 480, height: 28).id("events")
    ScrollView {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Rect().fill("#234368").frame(width: 480, height: 100)
                    Rect().fill("#FFCB52").frame(width: 480, height: 40).id("needle")
                    Rect().fill("#5974B9").frame(width: 480, height: 40)
                }
            }.id("inner").frame(width: 480, height: 120)
            Rect().fill("#12AE93").frame(width: 480, height: 72).id("ruler")
            Rect().fill("#C9E9DF").frame(width: 480, height: 300)
        }
    }.id("outer").frame(width: 480, height: 180)
}.frame(width: 480, height: 264)
""".encode("utf-8")
SIZE = (480, 264)
BUILDS = ("before", "after")
MODES = ("rust",)
# None gives the previous precise gesture time to finish. Positions in points.
# First iB0 is "inner began at 0". B / C / E are began / changed / ended.
CASES = {
    "still": ([], "", [0, 0]),
    "plain": ([-12, -8, None, 5], "iB0 iC12 iC20 iE20 iB20 iC15 iE15", [15, 0]),
    "eight": ([-8], "iB0 iC8 iE8", [8, 0]),
    "edge": ([-52, -8], "iB0 iC52 iC60 iE60", [60, 0]),
    "short": ([-52, -16], "iB0 iC52 iC60 iE60 oB0 oC8 oE8", [60, 8]),
    "handoff": ([-20, -70], "iB0 iC20 iC60 iE60 oB0 oC30 oE30", [60, 30]),
    "single": ([-90], "iB0 iC60 iE60 oB0 oC30 oE30", [60, 30]),
}
REST = ["--wait", "0.5", "--wait", "0.125"]


def check(ok, text):
    if not ok:
        raise ValueError(text)


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for data in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(data)
    return h.hexdigest()


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def save(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def steps(case, point):
    result = ["--wait", "0.125"]
    for delta in CASES[case][0]:
        if delta is None:
            result += REST
        else:
            x, y = point
            result += ["--scroll", f"{x},{y},0,{delta}", "--wait", "0.03125"]
    return result + REST


def column(path, x):
    """Unfilter a single RGB(A) PNG and retain one column, away from indicators."""
    data = path.read_bytes()
    check(data[:8] == b"\x89PNG\r\n\x1a\n", "Not PNG")
    offset, packed, fmt = 8, bytearray(), None
    while offset < len(data):
        size, tag = struct.unpack_from(">I4s", data, offset)
        body = data[offset + 8:offset + 8 + size]
        checksum, = struct.unpack_from(">I", data, offset + 8 + size)
        check(zlib.crc32(tag + body) == checksum, "PNG checksum")
        if tag == b"IHDR":
            fmt = struct.unpack(">IIBBBBB", body)
        elif tag == b"IDAT":
            packed.extend(body)
        elif tag == b"IEND":
            break
        offset += size + 12
    check(fmt and fmt[:2] == SIZE and fmt[2] == 8 and fmt[3] in (2, 6)
          and not any(fmt[4:]) and 0 <= x < SIZE[0], f"Unexpected PNG format {fmt}")
    stride = 4 if fmt[3] == 6 else 3
    width = SIZE[0] * stride
    raw = zlib.decompress(packed)
    check(len(raw) == SIZE[1] * (width + 1), "Truncated PNG")
    # Left predictors only need the scanline prefix ending at our sample.
    stop = stride * (x + 1)
    prev, colors = bytearray(stop), []
    for start in range(0, len(raw), width + 1):
        kind = raw[start]
        check(kind <= 4, "Unknown PNG row filter")
        row = bytearray(raw[start + 1:start + 1 + stop])
        for i in range(stop):
            left = row[i - stride] if i >= stride else 0
            up = prev[i]
            if kind == 4:
                diag = prev[i - stride] if i >= stride else 0
                p = left + up - diag
                predictor = min((left, up, diag), key=lambda v: abs(p - v))
            else:
                predictor = (0, left, up, (left + up) // 2)[kind]
            row[i] = (row[i] + predictor) & 255
        colors.append(tuple(row[stop - stride:stop - stride + 3]))
        prev = row
    return colors


def picture_offsets(colors, top):
    # The amber marker belongs to both scroll views. The teal one only moves
    # with the outer view. Three matching rows avoid anti-aliased boundaries.
    def locate(target):
        for y in range(top, len(colors) - 2):
            if all(max(abs(a - b) for a, b in zip(color, target)) <= 32 for color in colors[y:y + 3]):
                return y - top
        return None
    amber = locate((255, 203, 82))
    teal = locate((18, 174, 147))
    if amber is None or teal is None:
        return None
    outer = 120 - teal
    return [100 - amber - outer, outer]


def inspect(nodes, case):
    def find(key):
        matches = [n for n in nodes if n.get("id") == key]
        check(len(matches) == 1, f"Expected one #{key}, got {len(matches)}")
        return matches[0]
    frames = {key: find(key)["frame"] for key in ("outer", "inner", "ruler", "needle")}
    x, y, w, h = frames["outer"]
    left, top, width, height = frames["inner"]
    check([w, h, width, height] == [480, 180, 480, 120] and left == x
          and 0 <= y <= SIZE[1] - h, f"Unexpected list geometry {frames}")
    outer = y + 120 - frames["ruler"][1]
    inner = top + 100 - frames["needle"][1]
    counts = find("counts")["text"]
    last = find("last")["text"]
    trail = " ".join(find("events")["text"].split())
    counts = re.fullmatch(r"began\s+(\d+)\s+changed\s+(\d+)\s+ended\s+(\d+)", counts)
    last = re.fullmatch(r"last\s+(\w+)\s+(-?\d+(?:\.\d+)?)", last)
    check(counts and last and trail.startswith("events"), "Invalid counter fields")
    recorded = re.sub(r"(?<=\d)\.0+(?=\s|$)", "", trail[6:].strip())
    expected = CASES[case][1]
    expected_last = expected.split()[-1] if expected else "nE0"
    expected_owner = {"i": "inner", "o": "outer", "n": "none"}[expected_last[0]]
    actual_counts = [int(n) for n in counts.groups()]
    matched = (recorded == expected and actual_counts == [expected.count(k) for k in "BCE"]
               and last[1] == expected_owner and float(last[2]) == float(expected_last[2:]))
    return dict(frames=frames, tree_offsets=[inner, outer], counts=actual_counts, last=[last[1], float(last[2])],
                events=recorded, events_ok=matched, tree_ok=[inner, outer] == CASES[case][2] and y - top == outer)


def replay(folder, exe, source, mode, case, point):
    base = folder / f"{mode}-{case}"
    png, tree, log, fallback = (base.with_suffix(ext) for ext in (".png", ".tree.json", ".log", ".tsv"))
    fallback.touch(exist_ok=False)
    env = dict(os.environ, TG_RUST_ONLY="0", TG_LOOM_SWIFT_OFF="0", TG_RUST_UI="1",
               TG_RUST_WHEEL="1", TG_RUST_UI_PAGES=str(int(mode == "rust")),
               TG_RUST_UI_FALLBACK=str(fallback))
    # Keep the ordinary document window. --fixture would bypass DesktopStage.
    command = [exe, source, "--verbose", "--size", "480x264", "--scale", "1",
               *steps(case, point), "--shot", png, "--tree", tree]
    print(subprocess.list2cmdline(command), flush=True)
    with log.open("wb") as stream:
        status = subprocess.run(command, env=env, stdin=subprocess.DEVNULL, stdout=stream,
                                stderr=subprocess.STDOUT, timeout=100).returncode
    raw = log.read_text(encoding="utf-8", errors="replace")
    check(status == 0 and png.is_file() and tree.is_file() and not re.search(r"(?i)(?:fatal error|panic[k]?ed at|failed to load)", raw), f"CLI exit {status}, see {log.name}")
    return inspect_run(fallback, tree, png, mode, case, point)


def inspect_run(fallback, tree, png, mode, case, point):
    refusals = [line.partition("\t")[2] for line in fallback.read_text(encoding="utf-8").splitlines()] if fallback.exists() else []
    # The stage may initially wait for a hosted slot. Keep all diagnostics.
    route_ok = all(re.fullmatch(r"present item \d+: pending hosted slot, omit until next change", x) for x in refusals)
    result = inspect(read(tree), case)
    x, y, _, _ = result["frames"]["outer"]
    pixels = picture_offsets(column(png, x + 36), y)
    result.update(refusals=refusals, route_ok=route_ok, pixel_offsets=pixels, point=point,
                  pixels_ok=pixels == CASES[case][2], expected_offsets=CASES[case][2],
                  expected_events=CASES[case][1])
    return result


def record(out, phase):
    check(sys.platform == "win32", "Run on the Windows runner")
    exe = Path("dist/LoomDesktop/LoomDesktop.exe").resolve(strict=True)
    dll = exe.with_name("loom_gpui.dll")
    bridge_dir = Path(os.environ.get("LOOM_RUST_LIBRARY", "../../rust/target/release"))
    source = out / "WheelStory.loom"
    folder = out / phase
    folder.mkdir(parents=True, exist_ok=False)
    if phase == "before":
        source.write_bytes(STORY)
    check(source.read_bytes() == STORY, "Changed page between runs")
    files = [source, exe, dll, bridge_dir / "loom_bridge.lib"]
    receipt = {path.name: sha(path) for path in files}
    save(folder / "hashes.json", receipt)
    print(phase, receipt)
    for mode in MODES:
        point = None
        for case in CASES:
            try:
                check(case == "still" or point, "Initial window geometry unavailable")
                row = replay(folder, exe, source, mode, case, point)
                if case == "still":
                    x, y, w, h = row["frames"]["inner"]
                    point = [x + w // 3, y + h // 2]
            except (OSError, ValueError, KeyError, TypeError, struct.error, zlib.error, subprocess.TimeoutExpired) as error:
                row = dict(error=str(error))
            save(folder / f"{mode}-{case}.json", row)
            print(phase, mode, case, json.dumps(row), flush=True)


def compare(out):
    a, b = [read(out / phase / "hashes.json") for phase in BUILDS]
    issues, rows, points = [], {}, set()
    if a["WheelStory.loom"] != b["WheelStory.loom"] or a["WheelStory.loom"] != hashlib.sha256(STORY).hexdigest() or (out / "WheelStory.loom").read_bytes() != STORY:
        issues.append("Page changed between builds")
    if a["LoomDesktop.exe"] == b["LoomDesktop.exe"]:
        issues.append("Same executable in both runs")
    lines = ["### Windows LoomDesktop, precise scroll replay", "",
             "The inner list stops at 60. A 90-point gesture transfers the remaining 30 to its parent.",
             "Counts are began / changed / ended. Both offsets are inner then outer.",
             "The document uses Rust. Only an initial wait for a hosted slot is expected on the stage.",
             "", "| Build | Route | Case | Counts | Last | Tree | PNG | Events | Refusals |",
             "|---|---|---|---|---|---|---|---|---|"]
    for phase in BUILDS:
        for mode in MODES:
            for case in CASES:
                name = f"{phase}/{mode}/{case}"
                row = read(out / phase / f"{mode}-{case}.json")
                if "error" not in row:
                    base = out / phase / f"{mode}-{case}"
                    trace = inspect_run(base.with_suffix(".tsv"), base.with_suffix(".tree.json"),
                                        base.with_suffix(".png"), mode, case, row["point"])
                    for key in ("events", "tree_offsets", "refusals", "pixel_offsets", "counts"):
                        if trace[key] != row[key]:
                            issues.append(name + " inconsistent " + key)
                    row = trace
                rows[name] = row
                if "error" in row:
                    issues.append(name + " " + row["error"])
                    continue
                if row["point"]:
                    points.add(tuple(row["point"]))
                if not row["route_ok"]:
                    issues.append(name + " unexpected fallback evidence")
                matched = all(row[k] for k in ("tree_ok", "pixels_ok", "events_ok"))
                row["matched"] = matched
                # The stock Rust implementation may already send some or all
                # notifications. Keep its actual trace as evidence, even if green.
                if not matched and (phase != "before" or mode != "rust" or case == "still"):
                    issues.append(name + " differs from the expected gesture")
                if case != "still" and row["pixel_offsets"] in (None, [0, 0]):
                    issues.append(name + " visible movement not established")
                lines.append(f"| {phase} | {mode} | {case} | {row['counts']} | {row['last']} | "
                             f"{row['tree_offsets']} | {row['pixel_offsets']} | {row['events']} | "
                             f"{', '.join(row['refusals']) or 'none'} |")
    if len(points) != 1:
        issues.append("Different or absent input coordinates")
    restored, unchanged = [], []
    for case in CASES:
        if case == "still":
            continue
        stock, patch = (rows[f"{phase}/rust/{case}"] for phase in BUILDS)
        if patch.get("matched") and "matched" in stock:
            (unchanged if stock["matched"] else restored).append(case)
    lines += ["", f"Stock Rust already matched {unchanged}. Cases newly matching the reference {restored}.",
              "The CLI sends pixel deltas and waits for rest. It cannot observe host listeners or a physical wheel.",
              "See the per-build .tree.json, .png, .log, .tsv and hashes.json files."]
    if issues:
        lines += ["", "Failures", *["- " + issue for issue in issues]]
    report = "\n".join(lines) + "\n"
    save(out / "comparison.json", dict(rows=rows, restored=restored, already_matched=unchanged, errors=issues,
                                       bridge_changed=a["loom_bridge.lib"] != b["loom_bridge.lib"],
                                       gpui_changed=a["loom_gpui.dll"] != b["loom_gpui.dll"]))
    (out / "report.md").write_text(report, encoding="utf-8")
    print(report)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
            handle.write(report)
    return bool(issues)


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in (*BUILDS, "compare"):
        raise SystemExit(__doc__)
    root = Path(os.environ["WIN_SCROLL_DIR"]) if os.getenv("WIN_SCROLL_DIR") else Path(os.environ["RUNNER_TEMP"]) / "records/scroll"
    if sys.argv[1] == "compare":
        sys.exit(compare(root.resolve()))
    record(root.resolve(), sys.argv[1])
