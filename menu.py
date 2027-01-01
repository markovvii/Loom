import collections
import json
import os
from pathlib import Path
import re
import subprocess
import sys

DESKTOP = "LoomDesktopTests."
PORTABLE = "LoomUIPortableTests."
LAYER = DESKTOP + "LayerStageTests/"
PANEL = PORTABLE + "PortableMenuPanelTests/"
MENU = PORTABLE + "PortableMenuTests/"
MOTION = "LoomTests.HostedMotionPlanTests/testABrokenMotionOfAHostedViewIsRefused"
REQUIRED = {
    "desktop": {
        DESKTOP + "DocumentMenuTests/testAnOpenMenuFollowsTheSystemTheme",
        LAYER + "testAGrowingMenuPanelIsDrawnSmallerWithRounderCorners",
        LAYER + "testAPopoverIsDrawnWithItsShadowOverAViewAndADocument",
    },
    "portable": {
        MENU + "testAMenuOfAButtonAndAMenuOfASkinOnlyFade",
        MENU + "testTheCornerOfAShadowIsNeverMoreThanHalfOfTheShorterSide",
        PANEL + "testAPanelHasTheShadowAndTheRimOfTheMac",
        PANEL + "testAPanelTakesItsLookFromItsOptions",
    },
}
REMOVED = {
    "desktop": {LAYER + "testThePiecesOfAMenuShadowMeetWithoutALine"},
    "portable": {
        PANEL + "testTheShadowIsDrawnOnlyOutsideTheShape",
        PANEL + "testALargerShadowHasTheSameEdges",
        PANEL + "testAPanelOfAnotherSizeTakesThePiecesOfTheLastShadow",
    },
}
ADDED = {
    "desktop": {
        LAYER + "testAMenuShadowLeavesItsPanelClearAndShrinksWithIt",
        LAYER + "testTheBackdropOfAMenuHasTheLookOfTheMenu",
        LAYER + "testTheWindowScalesAPopoverShadowWithItsClearCentre",
        LAYER + "testTheWindowGrowsAMenuAndItsShadowFromThePressedCorner",
    },
    "portable": set(),
}


def report(text):
    print(text)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(text, file=summary)


def run():
    pkg, side = os.environ["PACKAGE"], os.environ["SIDE"]
    root = Path("loom/Devkit/desktop" if pkg == "desktop" else "loom")
    logs = Path("logs")
    mode = "diagnostic" if (logs / "diagnostic.patch").exists() else "clean"
    report(f"### {pkg} {side} ({mode})")
    if mode == "diagnostic":
        report("The clean build failed. Only HostedMotionPlanTests.fields was split in the diagnostic build.")
    bindir = Path(subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=root, text=True).strip())
    print(bindir, "bins", [p.name for p in bindir.glob("*") if p.is_file() and os.access(p, os.X_OK)])
    inventory = subprocess.check_output(["swift", "test", "list", "--skip-build"], cwd=root, text=True)
    (logs / "inventory.txt").write_text(inventory)
    selected = {
        x for x in inventory.splitlines()
        if re.fullmatch(r"\w+\.\w+/test\w+", x) and re.search("menu|popover|openingpress", x, re.I)
    }
    needed = REQUIRED[pkg] | (REMOVED[pkg] if side == "before" else ADDED[pkg])
    if not needed <= selected:
        sys.exit(f"Discovery missed {sorted(needed - selected)}")
    if mode == "diagnostic":
        if MOTION not in inventory.splitlines():
            sys.exit("The test using fields was not discovered")
        selected.add(MOTION)
    print(f"Discovered {len(selected)} selected cases")
    results = {}
    runners = {}
    if pkg=="desktop":
        binary,=root.glob(".build/debug/*PackageTests.xctest")
        runners = {name: binary.resolve() for name in selected}
    for p in (bindir.iterdir() if pkg=="portable" else []):
        if not (p.is_file() and os.access(p, os.X_OK) and "Test" in p.name and (p.suffix == ".xctest" or "runner" in p.name)):
            continue
        tests = subprocess.run([str(p), "--list-tests"], cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
        for case in set(tests.stdout.splitlines()) & selected:
            runners[case]=p
    print("Directly runnable",len(runners))
    if not runners:
        args = ["swift","test","--skip-build","--filter","^(" + "|".join(map(re.escape, sorted(selected))) + ")$"]
        proc = subprocess.run(args,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors="replace", timeout=360)
        (logs / "swift-tests.log").write_text(proc.stdout)
        print(proc.stdout[:600], proc.stdout[-2000:])
        if not proc.returncode:
            for name in selected:
                short = name.split(".",1)[1].replace("/",".")
                if any(("'"+x+"' passed") in proc.stdout for x in (short, name.replace("/","."))):
                    results[name]="passed"
    pattern = re.compile(r"^Test Case '([^']+)' (passed|failed|skipped)\b", re.M)
    with (logs / "tests.log").open("w") as log:
        for name in sorted(selected, key=lambda x: (x not in needed, x)):
            if name in results:
                continue
            runner = [str(runners[name]), name] if name in runners else ["swift","test","--skip-build","--filter","^"+re.escape(name)+"$"]
            proc = subprocess.run(
                ["timeout", "-k", "5", "75"] + runner,
                cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, errors="replace"
            )
            print(f"\n--- {name} (exit {proc.returncode})\n{proc.stdout}", file=log, flush=True)
            matches = pattern.findall(proc.stdout)
            target = name.split(".", 1)[1].replace("/", ".")
            status = "incomplete"
            if len(matches) == 1 and matches[0][0] in (target, name.replace("/", ".")):
                found = matches[0][1]
                if proc.returncode == int(found == "failed"):
                    status = found
            results[name] = status
            print(f"{status:10} {name}")
            if status != "passed":
                print(proc.stdout[-1200:])
    (logs / "results.json").write_text(json.dumps({"mode": mode, "cases": results}, indent=2))
    report(f"Executed {len(results)} selected tests. {dict(collections.Counter(results.values()))}")
    for name, status in sorted(results.items()):
        if status != "passed" or name in needed:
            report(f"- {status} `{name}`")
    if "incomplete" in results.values() or (mode == "diagnostic" and results[MOTION] != "passed"):
        sys.exit("Incomplete XCTest run or failing diagnostic test")
    if side == "after" and any(results[x] != "passed" for x in needed):
        sys.exit("A required menu test did not pass")


def compare():
    errors = []
    for pkg in ("portable","desktop"):
        report(f"### {pkg}")
        pair = []
        for side, revision in (("before", os.environ["BASE"]), ("after", os.environ["HEAD_SHA"])):
            folder = Path("results") / f"menu-{pkg}-{side}"
            if not (folder / "results.json").exists() or (folder / "revision").read_text().strip() != revision:
                errors.append(f"{pkg} {side} lacks results for {revision}")
                continue
            data = json.loads((folder / "results.json").read_text())
            cases = data["cases"]
            if data["mode"] == "diagnostic" and cases.pop(MOTION, None) != "passed":
                errors.append(f"{pkg} {side} diagnostic test did not pass")
            report(f"- {side} ({data['mode']}), {dict(collections.Counter(cases.values()))}")
            pair.append(data)
        if len(pair) != 2:
            continue
        if pair[0]["mode"] != pair[1]["mode"]:
            errors.append(f"{pkg} clean and diagnostic builds cannot be compared directly")
        before, after = [item["cases"] for item in pair]
        if before.keys() - after.keys() != REMOVED[pkg] or after.keys() - before.keys() != ADDED[pkg]:
            errors.append(f"{pkg} unexpected change in discovered tests")
        if "incomplete" in before.values() or "incomplete" in after.values():
            errors.append(f"{pkg} incomplete test run")
        for name in sorted(before.keys() | after.keys()):
            old, new = before.get(name), after.get(name)
            if old != new or new != "passed":
                report(f"- {old or 'absent'} → {new or 'absent'} `{name}`")
            if new is not None and new != "passed" and (old != new or name in REQUIRED[pkg]):
                errors.append(f"{name} {old} → {new}")
    if errors:
        for error in errors:
            report("- " + error)
        sys.exit(1)
    report("No new failures or skips. All required menu cases passed after the change.")


if __name__ == "__main__":
    {"run": run, "compare": compare}[sys.argv[1]]()
