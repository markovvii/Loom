import argparse
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent
BRIDGES = {"CLoomBridge", "LoomBridge"}
NAMES = ("tag", "language", "paragraph")


def build(args, extra):
    source = args.src.read_text(encoding="utf-8-sig")
    marker = "public struct LoomSpellingWord"
    if source.count(marker) != 1 or source.count("public enum LoomSpellingScript") != 1:
        raise SystemExit("Expected one LoomSpellingScript enum and one LoomSpellingWord marker")
    prefix = source.partition(marker)[0]
    keep = set(filter(None, args.imports.split(",")))
    if keep - BRIDGES:
        raise SystemExit("Use only CLoomBridge or LoomBridge in --imports")
    remove = {"import " + name for name in BRIDGES - keep}
    enum = "".join(line for line in prefix.splitlines(True) if line.strip() not in remove)
    if "public enum LoomSpellingScript" not in enum:
        raise SystemExit("LoomSpellingScript does not precede LoomSpellingWord")
    with tempfile.TemporaryDirectory(prefix="script-check-") as directory:
        here = Path(directory)
        path = here / "LoomSpellingScript.swift"
        path.write_text(enum, encoding="utf-8")
        command = [
            args.swiftc, "-O", "-parse-as-library", "-module-name", "ScriptCheckProbe",
            "-module-cache-path", str(here / "modules"), str(path), str(ROOT / "ScriptCheck.swift"),
            *extra, "-o", str(args.exe.resolve()),
        ]
        subprocess.run(command, check=True)


def run(exe, *args):
    result = subprocess.run([str(exe.resolve()), *args], stdout=subprocess.PIPE, text=True, encoding="utf-8")
    if result.returncode:
        tail = result.stdout.splitlines()[-1:] or ["No output"]
        raise SystemExit(f"{exe.name} {args[0]} failed ({result.returncode}): {tail[0]}")
    return [line.split("\t") for line in result.stdout.splitlines()]


def verify(exe):
    units = ""
    words = {}
    paragraph = None
    for row in run(exe, "verify"):
        if row[0] == "units" and len(row) == 3 and int(row[1]) == len(units) and len(row[2]) == 256:
            units += row[2]
        elif row[0] == "text" and len(row) == 4 and row[1] not in words:
            pair = tuple(map(int, row[2:]))
            if not all(0 <= code <= 17 for code in pair):
                raise SystemExit("Bad script identifier")
            words[row[1]] = pair
        elif row[0] == "paragraph" and len(row) == 3 and paragraph is None:
            paragraph = tuple(map(int, row[1:]))
        else:
            raise SystemExit(f"Unexpected verification row in {exe.name}: {row[:2]}")
    if (len(units) != 65536 or not all("A" <= c <= "R" for c in units) or len(words) < 1200
            or "" not in words or paragraph is None or paragraph[0] < 8192 or paragraph[1] <= 1):
        raise SystemExit(f"Incomplete verification in {exe.name}")
    return units, words, paragraph


def parity(before, after):
    left, first, paragraph = verify(before)
    right, second, other = verify(after)
    if list(first) != list(second) or paragraph[0] != other[0]:
        raise SystemExit("Different input sequences")
    errors = 0
    for i, (a, b) in enumerate(zip(left, right)):
        if a != b:
            if errors < 8:
                print(f"U+{i:04X} before={ord(a) - 65} after={ord(b) - 65}")
            errors += 1
    for key, a in first.items():
        b = second[key]
        if a != b:
            if errors < 8:
                print(f"UTF8={key[:100]} (tag, language) before={a} after={b}")
            errors += 1
    if paragraph != other:
        print(f"paragraph before={paragraph} after={other}")
        errors += 1
    if errors:
        raise SystemExit(f"{errors} unequal input rows, benchmark skipped")
    print(f"Verified {len(left)} UTF-16 units, {len(first)} strings in both initializers, "
          f"{paragraph[0]} UTF-16 units per paragraph, script mask {paragraph[1]}", flush=True)


def compare(args):
    if args.before.samefile(args.after):
        print("Self-check only. Both inputs are the same executable.")
    parity(args.before, args.after)
    expected = {}
    samples = {name: {"A": [], "B": [], "ratios": []} for name in NAMES}
    for i in range(args.rounds):
        order = "ABBA" if i % 2 == 0 else "BAAB"
        for side in order:
            exe = args.before if side == "A" else args.after
            rows = run(exe, "bench", str(args.scale))
            if tuple(row[0] for row in rows) != NAMES:
                raise SystemExit(f"Unexpected benchmark output from {exe.name}")
            for name, count, elapsed, digest in rows:
                if expected.setdefault(name, (count, digest)) != (count, digest):
                    raise SystemExit(f"{name} work or result changed in round {i + 1}")
                if int(count) <= 0 or int(elapsed) <= 0:
                    raise SystemExit(f"Invalid measurement for {name}")
                samples[name][side].append(int(elapsed) / int(count))
        for name, data in samples.items():
            a, b = data["A"][-2:], data["B"][-2:]
            data["ratios"].append(sum(b) / sum(a))
            print(f"{i+1} {order} {name} ns A={a[0]:.3f},{a[1]:.3f} B={b[0]:.3f},{b[1]:.3f}", flush=True)
    for name, data in samples.items():
        count, digest = expected[name]
        print(f"{name} count={count} digest={digest} median_ns before={median(data['A']):.3f} "
              f"after={median(data['B']):.3f} median_round_delta={100 * (median(data['ratios']) - 1):+.2f}%")


def main():
    parser = argparse.ArgumentParser(description="Check extracted Swift script selection at -O")
    sub = parser.add_subparsers(dest="action", required=True)
    make = sub.add_parser("build", help="Append swiftc arguments after --")
    make.add_argument("--src", required=True, type=Path)
    make.add_argument("--exe", required=True, type=Path)
    make.add_argument("--swiftc", default=os.environ.get("SWIFTC", "swiftc"))
    make.add_argument("--imports", default="", help="Retain these original imports, e.g. CLoomBridge,LoomBridge")
    check = sub.add_parser("compare")
    check.add_argument("--before", required=True, type=Path)
    check.add_argument("--after", required=True, type=Path)
    check.add_argument("--rounds", default=5, type=int)
    check.add_argument("--scale", default=1, type=int)
    argv = sys.argv[1:]
    split = argv.index("--") if "--" in argv else len(argv)
    args = parser.parse_args(argv[:split])
    if args.action == "build":
        build(args, argv[split + 1:])
    else:
        if split != len(argv) or args.rounds < 1 or args.scale < 1:
            parser.error("compare expects positive rounds and scale and no extra flags")
        compare(args)


if __name__ == "__main__":
    main()
