import re
import subprocess
import sys
from pathlib import Path

tools = Path("C:/Program Files/LLVM/bin")
bridge, window = map(Path, sys.argv[1:])


def run(tool, *arguments):
    return subprocess.run([tools / tool, *map(str, arguments)], check=True, capture_output=True, text=True, errors="replace").stdout


own = {line.split()[-1] for line in run("llvm-nm.exe", "--defined-only", "--extern-only", bridge).splitlines() if len(line.split()) == 3}
exported = re.findall(r"^\s*Name: (\S+)$", run("llvm-readobj.exe", "--coff-exports", window / "loom_gpui.dll"), re.M)
kept = [name for name in exported if name not in own]
print(f"{len(own)} functions of the bridge, {len(exported)} exports of the window, {len(kept)} kept")
assert "loom_host_signal" in kept and "loom_bar_strength" not in kept
definition = window / "window.def"
definition.write_text("LIBRARY loom_gpui.dll\nEXPORTS\n" + "".join(f"  {name}\n" for name in kept), encoding="ascii")
run("llvm-dlltool.exe", "-m", "i386:x86-64", "-D", "loom_gpui.dll", "-d", definition, "-l", window / "loom_gpui.lib")
