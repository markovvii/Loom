import hashlib
import io
import json
import os
from pathlib import Path
import platform
import shutil
import struct
import subprocess as sp
import sys
import tarfile
import tempfile

SCENES = {
    "chat-history-prepend": (3, 960, 1360, "messages", 4000, 0, "loading", "true", "false"),
    "gift-grid-live": (75, 860, 1360, "items", 1000, 0, "pressed", "0", "1"),
    "chatlist-live": (21, 420, 1360, "chats", 3000, 0, "connection", "Chats", "Connecting"),
    "profile-parallax": (54, 460, 1360, "items", 900, 0, "y", "0", "40"),
    "media-grid-fling": (51, 1800, 1360, "items", 20000, 223, "picked", None, None),
}
SCENE_DIR = "Benchmarks/LoomLayoutBench/Scenes"
PROOF_DIR = "rust/runtime-proof/swift"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def decode_open(data):
    src = io.BytesIO(data)

    def number(fmt):
        return struct.unpack("<" + fmt, src.read(struct.calcsize("<" + fmt)))[0]

    def value():
        tag = number("B")
        if tag <= 2:
            return (None, False, True)[tag]
        if tag == 3:
            return number("q")
        if tag == 4:
            return number("d")
        if tag == 5:
            return src.read(number("I")).decode("utf8")
        if tag == 6:
            return [value() for _ in range(number("I"))]
        if tag == 7:
            return {value(): value() for _ in range(number("I"))}
        if tag == 8:
            return value()
        raise ValueError(f"Unknown CoreValue tag {tag}")

    require(value() == "open", "first core event must be open")
    args, slots = value(), value()
    require(src.tell() == len(data) and isinstance(args, dict) and isinstance(slots, dict), "invalid open packet")
    return args, slots


def inspect_core(path, expected):
    end = path.stat().st_size
    lengths = []
    with path.open("rb") as f:
        while f.tell() < end:
            size, = struct.unpack("<I", f.read(4))
            require(0 < size <= end - f.tell(), "truncated core packet")
            if not lengths:
                initial, slots = decode_open(f.read(size))
            else:
                f.seek(size, 1)
            lengths.append(size)
    require(expected == len(lengths) and expected > 0, "core packet count differs from steps")
    return initial, slots, lengths


def describe(scene, source, bundle):
    seed, width, height, rows, expected, headers, slot, first, second = SCENES[scene]
    mock_file = source.with_suffix(".mock.json")
    mock = json.loads(mock_file.read_bytes())
    require((mock["width"], mock["height"]) == (width, height), f"{scene} viewport changed")
    require(digest(mock_file) == digest(bundle / "page.mock.json"), "prepare did not use the generated mock")
    page = (bundle / "page.loomb").read_bytes()
    version = int.from_bytes(page[4:6], "little")
    require(page[:4] == b"LOOM" and 1 <= version <= 10 and len(page) <= 16 << 20, "unsupported page header")
    steps = int((bundle / "steps").read_text())
    inputs, slots, sizes = inspect_core(bundle / "core", steps)
    model = [int(x) for x in (bundle / "model.tsv").read_text().split()]
    require(len(model) == 6 and len(slots) == model[0] and slot in slots, f"{scene} state slots changed")
    records = inputs[rows]
    require(len(records) == expected + headers, f"{scene} unexpected record count")
    require(sum(r.get("header") is True for r in records) == headers, f"{scene} unexpected section count")
    for items in (mock["state"][rows], slots[rows]):
        require([r["id"] for r in records] == [r["id"] for r in items], "seeded row ids changed")
    prefix = [scene, str(width), str(height), slot]
    hold = prefix + [first or "[]", second or "[]", "hold"]
    argv = prefix + [first, second, "time"] if first is not None else None
    if argv is None:
        require(slots[slot] == [], "expected empty list in picked")
    else:
        require(str(slots[slot]).lower() == first.lower() or (first == "0" and slots[slot] == 0),
                f"{scene} initial value for {slot} changed")
    info = {
        "seed": seed, "width": width, "height": height,
        "list_slot": rows, "records": len(records), "content_records": expected, "section_headers": headers,
        "state_slots": {name: {"list_length": len(v)} if isinstance(v, list) else v for name, v in slots.items()},
        "open_overrides": sorted(inputs), "change_slot": slot, "first": first, "second": second,
        "time_args": argv, "hold_args": hold, "core_packet_bytes": sizes,
        "page_version": version, "steps": steps, "model": model,
        "source_sha256": digest(source), "mock_sha256": digest(mock_file),
        "files": {name: {"bytes": (bundle / name).stat().st_size, "sha256": digest(bundle / name)}
                  for name in ("page.loomb", "core")},
    }
    if argv is None:
        info["limitation"] = ("Both items and picked are lists. The stock page_bench CLI parses scalar changes only. "
                              "hold ignores its two placeholders. Do not use [] as a timed scalar input.")
    if scene == "chat-history-prepend":
        info["note"] = "The original seeded scene contains 4000 messages."
    return info


def build(engine, tools, results, root):
    recorder = tools / "loom-runtime-record"
    source = root / "sources"
    env = dict(os.environ, TZ="UTC", LC_ALL="C", DYLD_LIBRARY_PATH=str(tools), LOOM_PROOF_LOCALE_HOST=str(recorder))
    env.pop("LOOM_PROOF_PROFILE", None)

    def run(*args, output=None):
        sp.run([recorder, *args], env=env, stdout=output, check=True, timeout=100)

    def git_id(path):
        return sp.check_output(["git", "-C", engine, "rev-parse", "HEAD:" + path], text=True).strip()

    manifest = {
        "repository": "TelegramMessenger/Loom", "benchmark_commit": os.environ["BENCH_BASE"],
        "recorder_commit": os.environ["RECORDER_BASE"], "recorder_run": int(os.environ["BUILD"]),
        "recorder_run_head": os.environ["BUILD_HEAD"], "recorder_artifact": int(os.environ["ARTIFACT"]),
        "recorder_sha256": digest(recorder),
        "same_source_trees": {path: git_id(path) for path in (SCENE_DIR, PROOF_DIR)},
        "page_bench_git_blob": git_id("rust/runtime/examples/page_bench.rs"),
        "generator": dict(machine=platform.machine(), macOS=platform.mac_ver()[0], TZ="UTC", LC_ALL="C"),
        "usage": ("Extract scenes.tar.xz. Run the release page_bench from the extraction directory with time_args. "
                  "Use hold_args for a resident-memory probe. Both read page.loomb and the first core packet. "
                  "The archive preserves all core packets. Timing reports median and minimum in ns, not the worst frame."),
        "model_fields": ["slots", "functions", "expressions", "actions", "nodes", "root"],
        "scenes": {},
    }
    run("generate", source)
    for page in (engine / SCENE_DIR / "Scenarios").glob("*.loom"):
        shutil.copyfile(page, source / page.name)
    manifest["kit_sha256"] = digest(source / "kit.loom")
    for name in SCENES:
        scene, bundle = source / (name + ".loom"), root / name
        print("Preparing", name, flush=True)
        run("prepare", scene, bundle)
        with (bundle / "core").open("xb") as core:
            run("core", bundle, output=core)
        info = describe(name, scene, bundle)
        manifest["scenes"][name] = info
        print(name, info["records"], "records", info["steps"], "packets", info["time_args"] or "hold only")
    results.mkdir(parents=True, exist_ok=True)
    archive = results / "scenes.tar.xz"
    with tarfile.open(archive, "w:xz", preset=6) as tar:
        for scene in SCENES:
            for name in ("page.loomb", "core"):
                path = root / scene / name
                entry = tarfile.TarInfo(f"{scene}/{name}")
                entry.size = path.stat().st_size
                with path.open("rb") as f:
                    tar.addfile(entry, f)
    manifest["archive_sha256"] = digest(archive)
    with tarfile.open(archive, "r:xz") as tar:
        expected = {f"{s}/{f}": desc for s, page in manifest["scenes"].items() for f, desc in page["files"].items()}
        for entry in tar:
            info = expected.pop(entry.name)
            require(entry.isfile() and entry.size == info["bytes"] and
                    hashlib.sha256(tar.extractfile(entry).read()).hexdigest() == info["sha256"], "archive mismatch")
        require(not expected, "incomplete archive")
    (results / "app.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(archive.name, archive.stat().st_size, "bytes", manifest["archive_sha256"])


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        build(*(Path(p).resolve() for p in sys.argv[1:]), Path(work))
