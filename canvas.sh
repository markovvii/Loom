set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
proof="$GITHUB_WORKSPACE/proof"
export BEFORE="$proof/before" AFTER="$proof/after" RETAINED="$proof/retained"
export PIXELS=rust/render/proof/pixels
export LOOM_RENDER_OUT="$RETAINED"
mkdir -p "$BEFORE" "$AFTER" "$RETAINED" "$proof/original"
command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
test "$(git rev-parse HEAD)" = "$REF"
test "$(git rev-parse HEAD:rust/render/gpui_tests.rs)" = 1b141f517aacaac4f365799a39bde7fc80642ccc
grep 'a.abs_diff(b) > 2' rust/render/gpui_tests.rs
function compare_canvas() {
    local tag="$1" seen="$2" log="$proof/$1.log" code=0 watcher
    export TMPDIR="$RUNNER_TEMP/temporary-$tag"
    mkdir -p "$TMPDIR"
    (
        shopt -s nullglob
        while [[ ! -e "$seen/end" ]]; do
            for file in "$TMPDIR"/loom-swift-canvas-*/*.png; do
                if [[ ! -e "$seen/${file##*/}" ]]; then ln "$file" "$seen" 2>/dev/null || true; fi
            done
            sleep 0.002
        done
    ) &
    watcher=$!
    "${command[@]}" -- "$TEST" --nocapture --test-threads=1 > "$log" 2>&1 || code=$?
    touch "$seen/end"
    wait "$watcher"
    echo "Original test exit status on $tag: $code"
    tail -18 "$log" |cut -c1-1200
    grep -Eq 'test result: (ok|FAILED). (1 passed; 0 failed|0 passed; 1 failed)' "$log"
    if [[ "$code" != 0 ]]; then
        test "$code" = 101
        grep -q 'panicked at .*gpui_tests.rs:444:5' "$log"
    fi
    echo "$code" > "$proof/$tag.status"
    echo "Seen shots $(find "$seen" -name '*.png' |wc -l)"
}
case "$1" in
capture)
    cp "$PIXELS"/swift-*.png "$proof/original/"
    cp "$RUNNER_TEMP/adapter" "$proof/adapter.txt"
    grep '^gpui = ' Devkit/gpui/Cargo.toml
    if ! "${command[@]}" --no-run > "$RUNNER_TEMP/build.log" 2>&1; then
        grep -aE -A10 '^error' "$RUNNER_TEMP/build.log" | cut -c1-200 | head -55 || true
        tail -10 "$RUNNER_TEMP/build.log"
        exit 1
    fi
    tail -4 "$RUNNER_TEMP/build.log"
    compare_canvas before "$BEFORE"
    test "$(cat "$proof/before.status")" = 101
    code=0
    "${command[@]}" -- --ignored native_batches_match_retained_window_pixels --nocapture --test-threads=1 > "$proof/retained.log" 2>&1 || code=$?
    tail -15 "$proof/retained.log" |cut -c1-240
    echo "$code" > "$proof/retained.status"
    git diff --exit-code --stat
    git diff --cached --exit-code --stat
    ;;
refresh)
    cc -x c -O2 -Wall -o "$RUNNER_TEMP/join" - -lpng <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>
#include <png.h>
#include <string.h>
static void read_rgba(const char *path, unsigned w, unsigned h, unsigned char *dest) {
    png_image file = {.version = PNG_IMAGE_VERSION};
    assert(png_image_begin_read_from_file(&file, path));
    assert(file.width==w && file.height==h);
    file.format = PNG_FORMAT_RGBA;
    assert(png_image_finish_read(&file, NULL, dest, 0, NULL));
    png_image_free(&file);
}
int main(int argc, char **argv) {
    assert(argc==7);
    unsigned w=atoi(argv[1]), h=w*3/4, stride=4*w;
    assert(w==96 || w==144 || w==192);
    unsigned char *pixels=malloc(17*h*stride);
    assert(pixels);
    read_rgba(argv[2],w,17*h,pixels);
    read_rgba(argv[3],w,h,pixels+4*h*stride);
    read_rgba(argv[4],w,h,pixels+5*h*stride);
    read_rgba(argv[5],w,h,pixels+15*h*stride);
    FILE *f=fopen(argv[6],"wb");
    assert(f);
    png_structp writer=png_create_write_struct(PNG_LIBPNG_VER_STRING,NULL,NULL,NULL);
    assert(writer);
    png_infop metadata=png_create_info_struct(writer);
    assert(metadata);
    if(setjmp(png_jmpbuf(writer)))return 2;
    png_init_io(writer,f);
    png_set_IHDR(writer,metadata,w,h*17,8,PNG_COLOR_TYPE_RGBA,PNG_INTERLACE_NONE,PNG_COMPRESSION_TYPE_DEFAULT,PNG_FILTER_TYPE_DEFAULT);
    png_set_compression_level(writer,9);
    png_write_info(writer,metadata);
    for(unsigned row=0;row<17*h;row++)png_write_row(writer,pixels+row*stride);
    png_write_end(writer,NULL);
    png_destroy_write_struct(&writer,&metadata);
    free(pixels);
    return fclose(f)!=0;
}
C
    for pair in 1:96 1.5:144 2:192; do
        scale="${pair%:*}"; w="${pair#*:}"
        shots="$BEFORE"
        if ! test -s "$shots/layers-$scale.png" || ! test -s "$shots/scaled-$scale.png" || ! test -s "$shots/tints-$scale.png"; then shots="$RETAINED"; fi
        "$RUNNER_TEMP/join" "$w" "$proof/original/swift-$scale.png" "$shots/tints-$scale.png" "$shots/scaled-$scale.png" "$shots/layers-$scale.png" "$PIXELS/swift-$scale.png"
    done
    /usr/bin/python3 -B ../qa/audit.py before
    ;;
verify)
    compare_canvas after "$AFTER"
    /usr/bin/python3 -B ../qa/audit.py after
    git diff --stat
    git diff --cached --exit-code --stat
    test "$(git diff --name-only | LC_ALL=C sort)" = "$(printf '%s\n' "$PIXELS"/swift-*.png | LC_ALL=C sort)"
    mkdir -p "../bundle/$PIXELS"
    cp "$PIXELS"/swift-*.png "../bundle/$PIXELS/"
    sha256sum "$PIXELS"/swift-*.png |tee "$proof/SHA256SUMS"
    for file in "$PIXELS"/swift-*.png; do echo "$file $(git hash-object "$file")"; done
    ;;
tests)
    "${command[@]}" -- the_old_side_of_a_card_stands_between_pixels_in_the_first_frame_of_its_flip --test-threads=1 > "$proof/card.log" 2>&1 || { tail -23 "$proof/card.log"; exit 1; }
    tail -10 "$proof/card.log"
    grep -q '1 passed; 0 failed' "$proof/card.log"
    code=0
    timeout -k 30 30m xvfb-run -a "${command[@]}" -- --test-threads=1 > "$proof/all.log" 2>&1 || code=$?
    echo "$code" > "$proof/all.status"
    grep -E '^test result:|^error|^failures:|\\.\\.\\. FAILED|^ *display-mix' "$proof/all.log" |tail -48 || true
    tail -12 "$proof/all.log" |cut -c1-440
    (cd "$GITHUB_WORKSPACE/source" && sha256sum -c "$proof/SHA256SUMS")
    test "$(git diff --name-only | LC_ALL=C sort)" = "$(printf '%s\n' "$PIXELS"/swift-*.png | LC_ALL=C sort)"
    exit "$code"
    ;;
*) exit 2 ;;
esac

