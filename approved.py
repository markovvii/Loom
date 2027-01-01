#!/usr/bin/env python3
"""Read only the approved public diff. Keep no repository content in the workflow checkout."""
import os,hashlib,subprocess as sp,re
from pathlib import Path
C="14ff91b225ceb9631838983c7dd3912e74f87dfc"
PRIMARY="d47a58c5b80bf6c73882feaf31409a398ae3b991"
ORIGINAL="7a5952c50ad8e5d41c527fa30c05b5b5c849ab55"
FULL="b3dfad75c064ec63f2a542c2a7d143a51428ab3c677636853d470f1b66c1e5c0"
SELECTION="1115b14a25542f63f6b5967575747640c50e88469b8a7bdc1cbf0a59d0562cf6"
OURTREE="f8fca2e42f382eccb28eee053b1729933d1c025c"
JOINT="eb23bee41ebeebbc0e9583ddbddc6bb8a368531c"
KEEP=["Sources/LoomUI/Portable/"+n+".swift" for n in ("KeyframePlayer","PortableLayerKeyframes","PortableLayerRuns","PortableLayers","PortableOverlays","PortableViewLayer")]
KEEP+=["Sources/LoomCoreAnimation/Timeline.swift","Tests/LoomUIPortableTests/WindowRedrawTests.swift"]
KEEP+=["rust/"+f+".rs" for f in ("animation-clock/src/timeline","bridge/src/clock","bridge/src/clock/layers","motion/src/layer_motion/mirror")]
def sha(data):return hashlib.sha256(data).hexdigest()
def get():
    assert __debug__
    raw=sp.check_output(["gh","api","-H","Accept: application/vnd.github.diff","repos/markovvii/Loom/commits/"+C])
    assert sha(raw)==FULL and raw.startswith(b"diff --git a/")
    chunks={p.split(b" ",1)[0].decode():b"diff --git a/"+p for p in raw.split(b"diff --git a/")[1:]}
    assert len(chunks)==22 and len(KEEP)==12 and set(KEEP)<=set(chunks)
    kept=b"".join(v for k,v in chunks.items() if k in KEEP)
    assert sha(kept)==SELECTION
    assert not re.search(br"^(?:old mode|new mode|new file|rename |copy |GIT binary patch)",kept,re.M)
    return kept
if __name__=="__main__":
    assert os.environ["GITHUB_REPOSITORY"]=="markovvii/Loom" and os.environ["RUNNER_OS"]=="Linux"
    patch=get()
    with (Path(os.environ["RUNNER_TEMP"])/"selected-layers.patch").open("xb") as f:f.write(patch)
    print(C,FULL,SELECTION,sorted(KEEP),sep="\n")
