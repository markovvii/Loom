import json
import os
from pathlib import Path
import runpy
import struct
import subprocess
import sys


FORM = b'state note = "alpha beta"\nTextField("Note", text: $note).id("note").frame(width: 420, height: 240)\n'
STEPS = ["--click", "200,120", "--type", "z", "--key", "left",
         "--click", "200,120", "--type", "y", "--key", "shift-left", "--click", "200,120"]
EDITED = [("alpha beta", 10, 10), ("alpha betaz", 11, 11), ("alpha betaz", 10, 10),
          ("alpha betaz", 11, 11), ("alpha betazy", 12, 12), ("alpha betazy", 12, 11),
          ("alpha betazy", 12, 12)]


def inspect_trace(raw, pattern, rust, red):
    states = []
    for line in raw.splitlines():
        if match := pattern.search(line):
            state = (int(match[1]), json.loads(match[2]) if match[2] != "secure" else None,
                     int(match[3]), int(match[4]), match[5])
            if not states or states[-1] != state:
                states.append(state)
    sessions = list(dict.fromkeys(state[0] for state in states))
    fields = [state[1:4] for state in states]
    return dict(sessions=sessions, fields=fields,
                gpui="LoomDesktop: glass: gpui" in raw,
                route=bool(states) and all(0 < session and (session >= 2**31) == rust for session in sessions),
                expected=len(sessions) == (3 if red else 1) and all(state[-1] == "none" for state in states)
                and fields == ([EDITED[0]] * 3 if red else EDITED))


def record(out, phase):
    folder = Path("dist/LoomDesktop")
    for item in ("LoomDesktop.exe", "loom_gpui.dll", "demo/input.loom", "Loom_LoomCompiler.resources",
                 "Loom_LoomLayoutPlans.resources"):
        if not (folder / item).exists():
            raise SystemExit(f"Missing packaged asset {item}")
    document = out / "FieldSource.loom"
    if phase == "before":
        document.write_bytes(FORM)
    if document.read_bytes() != FORM:
        raise SystemExit("Field source changed between runs")
    pattern = runpy.run_path("Tests/ime/check.py")["FIELD"]
    for route, flag in (("swift", "0"), ("rust", "1")):
        name = f"{phase}-{route}"
        env = dict(os.environ, TG_RUST_ONLY="0", TG_LOOM_SWIFT_OFF="0", TG_RUST_UI=flag,
                   TG_RUST_KEYS=flag, TG_RUST_UI_PAGES=flag)
        png = out / f"{name}.png"
        trace = out / f"{name}-fields.txt"
        args = [folder / "LoomDesktop.exe", document, "--verbose", "--size", "420x240",
                "--scale", "1", *STEPS, "--shot", png]
        print(name, subprocess.list2cmdline(args), flush=True)
        with trace.open("wb") as stream:
            try:
                status = subprocess.run(args, env=env, stdout=stream, stderr=subprocess.STDOUT,
                                        timeout=120).returncode
            except (OSError, subprocess.TimeoutExpired) as error:
                stream.write(str(error).encode("utf-8"))
                status = -1
        raw = trace.read_text(encoding="utf-8", errors="replace")
        result = inspect_trace(raw, pattern, route == "rust", name == "before-rust")
        result["cli"] = status
        result["shot"] = png.is_file() and png.read_bytes().startswith(
            b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + struct.pack(">II", 420, 240))
        print(raw[-2500:], result)
        (out / f"{name}.json").write_text(json.dumps(result, indent=2), encoding="utf-8")


def compare(out):
    before, after = [[line.split()[0] for line in (out / f"{phase}.sha256").read_text().splitlines()]
                     for phase in ("before", "after")]
    errors = []
    if before[0] == after[0]:
        errors.append("LoomDesktop.exe did not change")
    if before[1] != after[1]:
        errors.append("GPUI changed between builds")
    report = ["### Windows LoomDesktop.exe CLI replay", "",
              "Click, type z, Left, click, type y, Shift+Left, click. Only unpatched Rust should lose both edits.",
              "", "| Run | Exit | GPUI | PNG | Route | Sessions | Text and selection | Expected |",
              "|---|---|---|---|---|---|---|---|"]
    for name in ("before-swift", "before-rust", "after-swift", "after-rust"):
        row = json.loads((out / f"{name}.json").read_text())
        sequence = " → ".join(f"{text} {a}..{b}" for text, a, b in row["fields"])
        report.append(f"| {name} | {row['cli']} | {row['gpui']} | {row['shot']} | {row['route']} | "
                      f"{row['sessions']} | {sequence} | {row['expected']} |")
        if row["cli"] or not all(row[key] for key in ("gpui", "shot", "route", "expected")):
            errors.append(f"{name} failed. See {name}-fields.txt and {name}.json")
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
