#!/usr/bin/env bash
set -euo pipefail
test "$RUNNER_OS" = Windows
test "$(git rev-parse HEAD)" = "$SOURCE"
test "$GITHUB_REPOSITORY" = markovvii/Loom
echo '48a65af491511a81d9972b9b0627e56ba0fcc1812fcd96c167273ca06ffb3683  ../checks/held4.patch
7b7c53b121c383d0ecdd69e117de1d302c5a12748e3d2b70aece4f01400daf3e  ../checks/DragTests.swift' | sha256sum -c
mode=$1
proof="$(cygpath -u "$RUNNER_TEMP")/proof"
mkdir -p "$proof"
probe=Devkit/desktop/Tests/LoomDesktopTests/TripleClickDragTests.swift
git apply --check ../checks/held4.patch
case "$mode" in
  before)
    rustup default stable
    rustc -Vv; cargo --version; swift --version
    test ! -e "$probe"
    cp ../checks/DragTests.swift "$probe"
    ;;
  after)
    git apply ../checks/held4.patch
    git diff --check
    git diff --stat
    cmp ../checks/DragTests.swift "$probe"
    touch "$probe"
    ;;
  *) exit 2 ;;
esac
export LOOM_RUST_LIBRARY="$(pwd -W)/rust/target/release"
export LOOM_PHYSICS_LIBRARY="$LOOM_RUST_LIBRARY"
export WIN_BASH="$(cygpath -m /usr/bin/bash.exe)"
log="$proof/build-$mode.log"
trap 'tail -40 "$log" | cut -c1-300' ERR
pwsh -NoProfile -File Scripts/build-rust.ps1 >"$log" 2>&1
pwsh -NoProfile -File Scripts/build-rust.ps1 -Check >>"$log" 2>&1
library=$(
  cd Devkit/gpui
  cargo rustc --release --locked --lib --crate-type cdylib --features capture,runtime-render \
    --message-format=json-render-diagnostics -- -C "link-arg=-MANIFEST:EMBED,ID=2" \
    -C "link-arg=-MANIFESTUAC:NO" \
    -C "link-arg=-MANIFESTDEPENDENCY:type='win32' name='Microsoft.Windows.Common-Controls' version='6.0.0.0' processorArchitecture='*' publicKeyToken='6595b64144ccf1df'" \
    2>>"$log" | python ../desktop/package-library.py loom_gpui.dll
)
trap - ERR
export LOOM_HOST_LIBRARY="$(cygpath -m "$library")"
cp "$LOOM_HOST_LIBRARY/loom_gpui.dll.lib" "$LOOM_HOST_LIBRARY/loom_gpui.lib"
sha256sum "$LOOM_RUST_LIBRARY/loom_bridge.lib" "$LOOM_HOST_LIBRARY/loom_gpui.dll" | tee "$proof/$mode.sha256"
if [ "$mode" = after ]; then
  for i in 1 2; do
    test "$(sed -n "$i p" "$proof/before.sha256" | cut -c1-64)" != "$(sed -n "$i p" "$proof/after.sha256" | cut -c1-64)"
  done
fi
cd Devkit/desktop
python -Bu ../../../checks/windows.py "$mode"
