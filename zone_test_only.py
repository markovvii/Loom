import sys
from pathlib import Path

manifest = Path(sys.argv[1])
source = manifest.read_text(encoding="utf-8")
source += '''
let otherTargets: Set<String> = ["LoomDesktopMain", "HostedEditorInput", "WindowsClipboardTests", "HostInputTests", "SurfaceLifecycleTests"]
package.targets.removeAll { otherTargets.contains($0.name) }
package.products.removeAll { $0.name == "LoomDesktop" }
package.targets.first { $0.name == "LoomDesktopTests" }?.sources = ["SystemTimeZoneTests.swift"]
'''
manifest.write_text(source, encoding="utf-8", newline="\n")
