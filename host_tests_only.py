import sys
from pathlib import Path

manifest = Path(sys.argv[1])
source = manifest.read_text(encoding="utf-8")
source += '''
let unusedTargets: Set<String> = ["LoomDesktop", "LoomDesktopMain", "LoomDesktopTests", "HostedEditorInput", "SurfaceLifecycleTests"]
package.targets.removeAll { unusedTargets.contains($0.name) }
package.products.removeAll { $0.name != "LinuxPortal" }
'''
manifest.write_text(source, encoding="utf-8", newline="\n")
