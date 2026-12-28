import ast
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys


check = Path("Tests/ime/check.py")
folder = Path("dist/LoomDesktop")
title = "Tab and Shift-Tab during preedit"


def scenario(source):
    nodes = list(ast.walk(ast.parse(source)))
    [form] = [ast.literal_eval(n.args[0]) for n in nodes if isinstance(n, ast.Call)
              and isinstance(n.func, ast.Attribute) and n.func.attr == "write_text"
              and isinstance(n.func.value, ast.Name) and n.func.value.id == "form"]
    [steps] = [ast.literal_eval(n) for n in nodes if isinstance(n, ast.List)
               and any(isinstance(v, ast.Constant) and v.value == "zhong" for v in n.elts)]
    return form, steps


def run(args, env, log, timeout):
    print(subprocess.list2cmdline(args), flush=True)
    with log.open("wb") as stream:
        try:
            return subprocess.run(args, env=env, stdout=stream, stderr=subprocess.STDOUT,
                                  timeout=timeout).returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            stream.write(str(error).encode("utf-8"))
            return -1


def inspect_trace(name, trace, pattern):
    rust = name.endswith("-1")
    fields = [m for line in trace.splitlines() if (m := pattern.search(line))]
    snapshots = [m.group(2, 3, 4, 5) for m in fields]
    sessions = [int(m[1]) for m in fields]
    marker = ('"abzhong"', "7", "7", "2..7")
    route = [int(m[1]) >= 2**31 for m in fields if m.group(2, 3, 4, 5) == marker]
    target = [('"12"', '0', '2', 'none'), ('"3"', '1', '1', '0..1'),
              ('"abz"', '0', '3', 'none'), ('"3"', '0', '1', 'none')]
    if name == "before-1":
        target = [('"123"', '3', '3', '2..3'), ('"ab"', '2', '2', 'none'), ('"12"', '0', '2', 'none')]
    remaining = iter(snapshots)
    observed = all(item in remaining for item in [marker, *target])
    return dict(sessions=sessions, fields=snapshots, route=bool(route) and all(v == rust for v in route),
                expected=observed and snapshots[-1] == target[-1])


def record(out, phase):
    form, steps = scenario(check.read_text(encoding="utf-8"))
    document = out / "two.loom"
    document.write_bytes(form.encode("utf-8"))
    pattern = runpy.run_path(str(check))["FIELD"]
    for flag in (["0", "1"] if phase == "before" else ["1"]):
        name = f"{phase}-{flag}"
        print(f"\n{name}  TG_RUST_KEYS={flag} TG_RUST_UI={flag} TG_RUST_UI_PAGES={flag}")
        env = dict(os.environ, TG_RUST_ONLY="0", TG_LOOM_SWIFT_OFF="0", TG_RUST_UI=flag,
                   TG_RUST_KEYS=flag, TG_RUST_UI_PAGES=flag)
        png = out / f"{name}.png"
        trace = out / f"{name}-fields.txt"
        args = [folder / "LoomDesktop.exe", document, "--verbose", "--size", "420x560",
                "--scale", "1", *steps, "--shot", png]
        status = run(args, env, trace, 120)
        raw = trace.read_text(encoding="utf-8", errors="replace")
        print(f"CLI exit {status} (0x{status & 0xffffffff:08x})\n{raw[-2300:]}")
        result = inspect_trace(name, raw, pattern)
        result["cli"] = status
        result["shot"] = png.is_file() and png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")
        log = out / f"{name}.log"
        result["replay"] = run([sys.executable, "-Bu", check, "replay", folder], env, log, 1200)
        (out / f"{name}.status").write_text(str(result["replay"]) + "\n")
        lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
        result["differences"] = [s for s in lines if s.startswith("DIFFERENT ")]
        result["scales"] = sum(s.startswith("painted ") for s in lines)
        expect = "DIFFERENT " if name == "before-1" else "same "
        result["tab"] = any(s.startswith(expect + title) for s in lines)
        print(*(s for s in lines if title in s or s.startswith("DIFFERENT ")), sep="\n")
        print("replay", result["replay"], "caret checks", result["scales"])
        if not result["tab"] or result["scales"] != 20:
            print("\n".join(lines[-15:])[-3000:])
        (out / f"{name}.json").write_text(json.dumps(result, indent=2), encoding="utf-8")


def compare(out):
    before, after = [[line.split()[0] for line in (out / f"{phase}.sha256").read_text().splitlines()]
                     for phase in ("before", "after")]
    errors = []
    if before[0] == after[0]:
        errors.append("LoomDesktop.exe did not change")
    if before[1] != after[1]:
        errors.append("GPUI changed between the two runs")
    report = ["### Windows LoomDesktop.exe CLI replay", "",
              "| Route | CLI | PNG | Key path | Field sequence | IME probe | Full replay exit | Caret checks |",
              "|---|---|---|---|---|---|---|---|"]
    for name in ("before-0", "before-1", "after-1"):
        row = json.loads((out / f"{name}.json").read_text())
        report.append(f"| {name} | {row['cli']} | {row['shot']} | {row['route']} | {row['expected']} | "
                      f"{row['tab']} | {row['replay']} | {row['scales']} |")
        if row["cli"] or not all(row[key] for key in ("shot", "route", "expected")):
            errors.append(f"{name} direct check failed. See {name}-fields.txt and {name}.json")
        red = name == "before-1"
        if not row["tab"] or row["replay"] != int(red) or len(row["differences"]) != int(red) or row["scales"] != 20:
            errors.append(f"{name} full replay diverged. See {name}.log")
    report += ["", "Expected failure only for unpatched Rust (before-1). Swift (before-0) and patched Rust (after-1) must pass."]
    report += ["- " + error for error in errors]
    summary = "\n".join(report) + "\n"
    print(summary)
    (out / "report.md").write_text(summary, encoding="utf-8")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as handle:
        handle.write(summary)
    for error in errors:
        print("::error::" + error)
    return bool(errors)


if __name__ == "__main__":
    records = Path(os.environ["RUNNER_TEMP"]) / "records"
    if sys.argv[1] == "compare":
        sys.exit(compare(records))
    record(records, sys.argv[1])
