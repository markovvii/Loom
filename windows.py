import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys

proof = Path(os.environ["RUNNER_TEMP"]) / "proof"
phase = sys.argv[1]
tests = ["testSingleLine", "testMiddleParagraph", "testHoldThirdClickAndDragAcrossParagraphs"]
groups = ["FieldTests", "FieldAffixTests", "FieldLineTests", "FieldPlateTests",
          "FieldSpeechTests", "FieldSpellingTests", "KeyTests"]
build = True


def run(route, name, test_filter):
    global build
    flag = "0" if route == "swift" else "1"
    env = dict(os.environ, TG_RUST_ONLY="0", TG_LOOM_SWIFT_OFF="0", TG_RUST_UI=flag,
               TG_RUST_KEYS=flag, TG_RUST_UI_PAGES=flag, LOOM_EXPECT_RUST=str(flag == "1").lower())
    if name in tests and flag == "1":
        env["LOOM_CLICK_POINTS"] = (proof / (name + ".points")).read_text().strip()
    args = [env["WIN_BASH"], "windows/test.sh", "-j", "4", "-Xswiftc", "-gnone", "--disable-swift-testing"]
    if not build:
        args.append("--skip-build")
    log = proof / f"{route}-{name}.log"
    with log.open("wb") as stream:
        result = sp.run(args + ["--filter", "LoomDesktopTests[.]" + test_filter], env=env,
                        stdout=stream, stderr=sp.STDOUT, timeout=3600 if build else 240)
    text = log.read_text(encoding="utf-8", errors="replace")
    if build and "Test Suite '" not in text:
        print(text[-3500:])
        raise RuntimeError("The XCTest executable did not start")
    build = False
    print(route, name, "status", result.returncode, flush=True)
    return result.returncode, text


def clicks(route, test):
    status, log = run(route, test, "TripleClickDragTests/" + test + "$")
    rust = str(route != "swift").lower()
    [point] = re.findall(r"^triple-target (.+)$", log, re.M)
    assert len(point.split()) == (6 if test == tests[-1] else 2)
    target = proof / (test + ".points")
    if route == "swift":
        target.write_text(point)
    assert target.read_text() == point
    trace = [line for line in log.splitlines() if line.startswith("triple ")]
    print(*trace, sep="\n")
    phases = ["clicks=1", "clicks=2", "clicks=3"]
    if test == tests[-1]:
        phases += ["drag=down", "drag=up", "drag=released"]
    assert [line.split()[1] for line in trace] == phases + ["settled"]
    marker = f" rust={rust} typist={rust}"
    assert all(marker in line for line in trace)
    normalized = [line.replace(marker, "") for line in trace]
    if route == "before":
        assert status and "clicks=3" in log and "Typed replacement" in log
        assert "Executed 1 test, with 2 failures" in log
        assert any("error:" in line and "clicks=3" in line for line in log.splitlines())
    else:
        assert not status and "Executed 1 test, with 0 failures" in log
        ref = proof / (test + ".swift.json")
        if route == "swift":
            ref.write_text(json.dumps(normalized))
        assert normalized == json.loads(ref.read_text())


def neighbors(route):
    results = {}
    for group in groups:
        status, text = run(route, group, group + "/")
        found = re.findall(r"Test Case '(?:LoomDesktopTests[.])?(" + group + r"[.]\w+)' (passed|failed|skipped)", text)
        bad = [name for name, result in found if result != "passed"]
        print("completed", len(found), "non-passing", bad)
        if bad:
            for line in text.splitlines():
                if "error:" in line:
                    print(line[:320])
        if not found or bool(status) != any(result == "failed" for _, result in found) or "Executed " not in text:
            print(text[-1200:])
            results[group + ".incomplete"] = "incomplete"
        results.update(found)
    (proof / (route + ".json")).write_text(json.dumps(results, indent=2))
    return results


errors = []
for route in (["swift", "before"] if phase == "before" else ["after"]):
    for test in (tests[:2] if route == "before" else tests):
        try:
            clicks(route, test)
        except (AssertionError, ValueError, FileNotFoundError) as error:
            print("Probe failed", route, test, error)
            errors.append([route, test])
    neighbors(route)
if phase == "before":
    (proof / "probe-errors.json").write_text(json.dumps(errors))
else:
    errors += json.loads((proof / "probe-errors.json").read_text())
    swift, before, after = [json.loads((proof / (route + ".json")).read_text()) for route in ("swift", "before", "after")]
    changed = {n: [before.get(n), after.get(n)] for n in before.keys() | after.keys() if before.get(n) != after.get(n)}
    known = [n for n in before if before[n] == "failed" and after.get(n) == "failed"]
    print("Probe failures", errors, "Swift total", len(swift), "Rust changes", changed, "failed on both Rust builds", known)
    assert not errors and swift.keys() == before.keys() == after.keys()
    assert all(value == "passed" for value in swift.values()) and not changed
    assert all(value in ("passed", "failed") for value in after.values())
    if known:
        print("::warning::Existing Rust failures remain present: " + ", ".join(known))
