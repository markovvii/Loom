#!/usr/bin/env bash
set -euo pipefail
unset CDPATH
cd "$(dirname "$0")"

features=capture
[[ "${LOOM_HOST_CAPTURE:-1}" == 0 ]] && features=desktop
export CARGO_PROFILE_RELEASE_LTO="${CARGO_PROFILE_RELEASE_LTO:-thin}"
out=dist/LoomDesktop

case "$(uname -s)" in
    Darwin) name=libloom_gpui.dylib; link=(-- -C "link-arg=-Wl,-install_name,@rpath/$name"); swift=() ;;
    Linux) name=libloom_gpui.so; link=(-- -C "link-arg=-Wl,-soname,$name"); swift=(--static-swift-stdlib -Xlinker --no-export-dynamic) ;;
    *) name=loom_gpui.dll; link=(); swift=() ;;
esac
if [[ "$name" == *.so ]] && pkg-config --atleast-version=1.0 libpipewire-0.3; then
    features+=,pipewire-camera
fi
if [[ "$name" == *.so && "$(getconf GNU_LIBC_VERSION | cut -d. -f2)" -ge 36 ]]; then
    swift+=(-Xswiftc -use-ld=lld -Xlinker -z -Xlinker pack-relative-relocs)
fi

library=$(
    cd ../gpui
    cargo rustc --release --locked --lib --crate-type cdylib --features "$features" \
        --message-format=json-render-diagnostics ${link[@]+"${link[@]}"} |
        python3 ../desktop/package-library.py "$name"
)
if [[ "$name" == *.dll ]]; then
    library=$(cygpath -m "$library")
    cp "$library/loom_gpui.dll.lib" "$library/loom_gpui.lib"
fi
export LOOM_HOST_LIBRARY="$library"

swift build -c release ${swift[@]+"${swift[@]}"} ${LOOM_SWIFT_FLAGS:-}
products=$(swift build -c release --show-bin-path ${swift[@]+"${swift[@]}"} ${LOOM_SWIFT_FLAGS:-})
[[ "$name" == *.dll ]] && products=$(cygpath -u "$products")

rm -rf "$out"
mkdir -p "$out"
cp "$library/$name" "$out/"
cp -R demo fixtures README.md "$out/"
cp ../gpui/fonts/license.txt "$out/IBM-Plex-license.txt"
for bundle in "$products"/Loom_*.bundle "$products"/Loom_*.resources; do
    [[ -e "$bundle" ]] && cp -R "$bundle" "$out/"
done
[[ -d assets ]] && cp -R assets "$out/"

if [[ "$name" == *.dll ]]; then
    cp "$products/LoomDesktop.exe" windows/LoomDesktop.exe.manifest "$out/"
    runtime=$(dirname "$(cygpath -u "$(where.exe swiftCore.dll | head -1 | tr -d '\r')")")
    cp "$runtime"/*.dll "$out/"
    for file in vcruntime140.dll vcruntime140_1.dll msvcp140.dll; do
        cp "$(cygpath -u "$SYSTEMROOT")/System32/$file" "$out/"
    done
    if [[ -n "${FFMPEG_BIN:-}" ]]; then
        media=$(cygpath -u "$FFMPEG_BIN")
        cp "$media/ffmpeg.exe" "$media"/*.dll "$out/"
        cp "$media/../LICENSE" "$out/FFmpeg-license.txt"
    fi
else
    cp "$products/LoomDesktop" "$out/"
    tar -czf "$out.tar.gz" -C dist LoomDesktop
fi
echo "$out"
