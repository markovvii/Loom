import collections, os, re, subprocess, sys, time
root, binary, out = sys.argv[1:4]
wanted = sys.argv[4:]
folder = os.path.join(root, "Tests/LoomDesktopTests")
suites = {}
for name in sorted(os.listdir(folder)):
    if name.endswith(".swift"):
        text = open(os.path.join(folder, name), encoding="utf-8").read()
        found = [(m.start(), m.group(1)) for m in re.finditer(r"\bclass (\w+)\s*:\s*\w*Case\b", text)]
        for i, (at, suite) in enumerate(found):
            end = found[i + 1][0] if i + 1 < len(found) else len(text)
            suites[suite] = re.findall(r"\bfunc (test\w+)\(", text[at:end])
results, raw = {}, open(os.path.join(out, "raw.log"), "w", encoding="utf-8")
def run(names, limit):
    command = [binary] + ([os.environ["BUNDLE"]] if os.environ.get("BUNDLE") else []) + [",".join("LoomDesktopTests." + n for n in names)]
    try:
        done = subprocess.run(command, capture_output=True, timeout=limit)
        text, code = (done.stdout + done.stderr).decode("utf-8", "replace"), done.returncode
    except subprocess.TimeoutExpired as late:
        text, code = ((late.stdout or b"") + (late.stderr or b"")).decode("utf-8", "replace"), "timeout"
    raw.write(f"=== {names} -> {code}\n{text}\n")
    seen = dict(re.findall(r"Test Case '(\w+\.\w+)' (passed|failed|skipped)", text))
    lines = collections.Counter(re.findall(r"error: (\w+\.\w+) :", text))
    return {k: v + (f" ({lines[k]})" if v == "failed" else "") for k, v in seen.items()}, code
for suite in wanted or sorted(suites):
    tests = suites.get(suite)
    if not tests: continue
    began = time.time()
    seen, code = run([suite], 600)
    results.update(seen)
    lost = [t for t in tests if f"{suite}.{t}" not in seen]
    for test in lost if code != 0 else []:
        one, code = run([f"{suite}/{test}"], 90)
        results.update(one or {f"{suite}.{test}": f"ended with {code}"})
    mine = [v for k, v in results.items() if k.startswith(suite + ".")]
    print(suite, len(mine), "passed", sum(v == "passed" for v in mine), "alone", len(lost) if lost else 0, round(time.time() - began), "s", flush=True)
with open(os.path.join(out, "results.txt"), "w") as f:
    for key in sorted(results): f.write(f"{key}\t{results[key]}\n")
print(collections.Counter(v.split(" ")[0] for v in results.values()))
sys.exit(0 if any(v == "passed" for v in results.values()) else 1)
