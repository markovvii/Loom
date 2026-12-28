import os
from pathlib import Path
import re
import subprocess as sp
import sys
import difflib

mode = sys.argv[1]
assert mode in ("before", "after")
dest = Path(os.environ["RUNNER_TEMP"]) / "comparison"
dest.mkdir(exist_ok=True)
for suite, args in [("runtime", ["--lib"]), ("scroll", ["--test", "scroll_commands"])]:
    result = sp.run(["cargo", "test", "--locked", "--offline", "-p", "loom-runtime", *args],
                    capture_output=True, text=True, errors="replace")
    text = result.stdout
    (dest / f"{suite}-{mode}.log").write_text(result.stderr + text, encoding="utf-8")
    print(suite, mode, "cargo exit", result.returncode, flush=True)
    if "test result:" not in text:
        print(result.stderr[-3000:])
        sys.exit(1)
    names = sorted(line for line in text.splitlines() if line.startswith("test ") and " ... " in line)
    print(*(line for line in names if "FAILED" in line), sep="\n")
    errors = text.split("\nfailures:\n", 1)[-1].split("\nfailures:\n")[0] if "failures:\n" in text else ""
    failures = sorted(re.sub(r"\s+\(\d+\) panicked at", " panicked at", part.strip())
                      for part in errors.split("---- ") if part.strip())
    print(*failures, sep="\n")
    summary = next(line for line in text.splitlines() if line.startswith("test result:"))
    print(summary)
    assert len(names) >= (1200 if suite == "runtime" else 1)
    assert result.returncode == 0 or any("FAILED" in line for line in names)
    report = "\n".join(names + failures + [summary.split(" finished in")[0]])
    (dest / f"{suite}-{mode}.txt").write_text(report, encoding="utf-8")
    if mode == "after":
        reference = (dest / f"{suite}-before.txt").read_text(encoding="utf-8")
        if reference != report:
            print("\n".join(difflib.unified_diff(reference.splitlines(), report.splitlines())))
            sys.exit(1)
        print("All existing tests have identical outcomes, including the original assertions.")
