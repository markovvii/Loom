#!/usr/bin/env python3
"""Compare fresh Linux LoomDesktop processes. Exit 0 equal, 1 different, 2 incomplete."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile

from PIL import Image, ImageChops


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def save(path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def inputs(root, tmp):
    # Devkit/desktop/Tests/parity/check.py uses the checkout's prelude and PNG icon set.
    resources = root / "packages/LoomTelegram/Sources/LoomTelegram/Resources"
    prelude = resources / "prelude.loom"
    theme = root / "tools/loom/theme/themes.json"
    strings = root / "Telegram-Mac/en.lproj/Localizable.strings"
    for path in [prelude, resources / "contracts.json", resources / "TelegramLibraries.json",
                 resources / "modules", resources / "families", theme, strings]:
        if not path.exists():
            raise FileNotFoundError(path)
    raw = strings.read_bytes()
    text = raw.decode("utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8")
    local = tmp / strings.name
    local.write_text(text, encoding="utf-8")
    icons = tmp / "icons"
    icons.mkdir()
    files = sorted((theme.parent / "images").glob("*.png"))
    if not files:
        raise FileNotFoundError(theme.parent / "images")
    for image in files:
        (icons / image.name).symlink_to(image)
    save(icons / "icons.json", {p.stem: {"file": p.name} for p in files})
    return ["--prelude", str(prelude), "--strings", str(local), "--icons", str(icons)], theme


def documents(root):
    files = {}
    for folder in root.glob("packages/*/Sources/*/Loom"):
        if folder.relative_to(root).parts[1] == "Loom":
            continue
        for doc in folder.rglob("*.loom"):
            if not doc.name.endswith((".mock.loom", ".test.loom")):
                files.setdefault(doc.stem, []).append(doc)
    return files


def draw(exe, root, folder, args, engine):
    png = folder / (engine + ".png")
    log = folder / (engine + ".log")
    fallback = folder / (engine + ".fallback.tsv")
    fallback.write_bytes(b"")
    png.unlink(missing_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TG_RUST_", "TG_LOOM_"))}
    env.update(TG_RUST_UI_FALLBACK=str(fallback), LC_ALL="C.UTF-8", TZ="UTC")
    env["LD_LIBRARY_PATH"] = os.pathsep.join(filter(None, [str(exe.parent), env.get("LD_LIBRARY_PATH")]))
    if engine == "swift":
        env["TG_RUST_UI_PAGES"] = "0"
    command = [str(exe), *args, "--shot", str(png)]
    result = {"TG_RUST_UI_PAGES": env.get("TG_RUST_UI_PAGES"), "command": command}
    with log.open("wb") as stream:
        try:
            p = subprocess.run(command, cwd=root, env=env, stdin=subprocess.DEVNULL,
                               stdout=stream, stderr=subprocess.STDOUT, timeout=120)
            result["exit"] = p.returncode
        except subprocess.TimeoutExpired:
            result["error"] = "timeout after 120s"
    result["fallback"] = fallback.read_text(errors="replace").splitlines()
    if result.get("exit") != 0 or not png.is_file():
        result.setdefault("error", f"no successful shot, see {log.name}")
        return result, None
    try:
        with Image.open(png, formats=["PNG"]) as im:
            image = im.convert("RGBA")
        result.update(size=image.size, png_sha256=digest(png),
                      rgba_sha256=hashlib.sha256(image.tobytes()).hexdigest())
        return result, image
    except (OSError, ValueError) as error:
        result["error"] = str(error)
        return result, None


def ranges(projection):
    for run in re.finditer(rb"[^\0]+", bytes(projection)):
        yield run.span()


def difference(a, b, folder):
    if a.size != b.size:
        return {"error": f"unequal dimensions {a.size} vs {b.size}"}
    # Pillow may use alpha alone for RGBA.getbbox(), so union all four channels explicitly.
    channels = ImageChops.difference(a, b).split()
    union = channels[0]
    for band in channels[1:]:
        union = ImageChops.lighter(union, band)
    mask = union.point([0] + [255] * 255)
    count = mask.histogram()[255]
    report = {"different_pixels": count, "bbox": mask.getbbox(), "regions": [],
              "max_delta_rgba": [band.getextrema()[1] for band in channels]}
    if not count:
        return report
    mask.save(folder / "diff.png")
    # Split on empty rows, then empty columns. Bounds use exclusive right and bottom.
    for y0, y1 in ranges(mask.getprojection()[1]):
        strip = mask.crop((0, y0, mask.width, y1))
        for x0, x1 in ranges(strip.getprojection()[0]):
            part = strip.crop((x0, 0, x1, strip.height))
            _, top, _, bottom = part.getbbox()
            report["regions"].append({"bbox": [x0, y0 + top, x1, y0 + bottom],
                                      "pixels": part.histogram()[255]})
    report["regions"].sort(key=lambda region: -region["pixels"])
    return report


def compare(exe, root, folder, doc, scenario, shared, theme, look):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "diff.png").unlink(missing_ok=True)
    mock = next((p for ext in (".mock.json", ".mock.loom") if (p := doc.with_suffix(ext)).is_file()), None)
    # --fixture resolves mock dimensions, then metadata, then 400 x 700, side by side.
    args = [str(doc), *shared, "--fixture", "--scale", "1", "--glass", "flat", "--theme", f"{theme}:{look}"]
    if mock:
        args.extend(["--mock", str(mock)])
    if scenario:
        args.extend(["--scenario", scenario])
    row = {"source": str(doc.relative_to(root)), "source_sha256": digest(doc),
           "mock": str(mock.relative_to(root)) if mock else None, "mock_sha256": digest(mock) if mock else None}
    row["rust"], rust = draw(exe, root, folder, args, "rust")
    row["swift"], swift = draw(exe, root, folder, args, "swift")
    if rust is not None and swift is not None:
        row["byte_equal"] = (folder / "rust.png").read_bytes() == (folder / "swift.png").read_bytes()
        row.update(difference(rust, swift, folder))
    invalid = "error" in row or any("error" in row[k] or row[k]["fallback"] for k in ("rust", "swift"))
    row["status"] = 2 if invalid else int(not row["byte_equal"] or bool(row["different_pixels"]))
    save(folder / "comparison.json", row)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("desktop", type=Path)
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("pages", nargs="+")
    options = parser.parse_args()
    exe, root, out = (p.resolve() for p in (options.desktop, options.app, options.output))
    out.mkdir(parents=True, exist_ok=True)
    report = {"system": platform.platform(), "scale": 1, "pairs": {}, "status": 0}
    try:
        report["desktop_sha256"] = digest(exe)
        revision = exe.parent.parent / "revision.txt"
        report["engine"] = revision.read_text().strip() if revision.is_file() else None
        if (root / ".git").exists():
            report["app"] = subprocess.check_output(["git", "-C", root, "rev-parse", "HEAD"], text=True).strip()
        files = documents(root)
        with tempfile.TemporaryDirectory() as tmp:
            shared, theme = inputs(root, Path(tmp))
            for name in dict.fromkeys(options.pages):
                stem, _, scenario = name.partition("@")
                for look in ("Day", "Night"):
                    key = f"{name}/{look}"
                    try:
                        choices = files.get(stem, [])
                        if len(choices) != 1 or not re.fullmatch(r"[\w.-]+(?:@[\w.-]+)?", name) or name in (".", ".."):
                            raise ValueError(f"{name!r} matched {len(choices)} pages or is invalid")
                        row = compare(exe, root, out / key, choices[0], scenario, shared, theme, look)
                    except (OSError, ValueError) as error:
                        row = {"status": 2, "error": str(error)}
                    report["pairs"][key] = row
                    report["status"] = max(report["status"], row["status"])
                    save(out / "summary.json", report)
                    print(key, "status", row["status"], "size", row.get("rust", {}).get("size"),
                          "bytes", row.get("byte_equal"), "pixels", row.get("different_pixels"),
                          "bbox", row.get("bbox"), flush=True)
                    if row["status"] == 2:
                        print(json.dumps(row, ensure_ascii=False)[:2400], file=sys.stderr)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        report.update(status=2, error=str(error))
        print(error, file=sys.stderr)
    save(out / "summary.json", report)
    return report["status"]


if __name__ == "__main__":
    sys.exit(main())
