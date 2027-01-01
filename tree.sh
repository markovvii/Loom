set -euo pipefail
test "$GITHUB_REPOSITORY" = "markovvii/Loom"
mkdir -p ../logs
test "$(git rev-parse HEAD)" = "$BASE"
test "$(git rev-parse 'HEAD^{tree}')" = "$TREE"
case "$1" in
    before)
        test "$(git write-tree)" = "$TREE"
        { git rev-parse HEAD 'HEAD^{tree}'; rustc -Vv; cargo -V; uname -a; } | tee ../logs/toolchain
        ;;
    after)
        if test "$TREE" != "$AFTER"; then
            echo "$PATCH_SHA  ../checks/source.patch" | sha256sum -c
            git apply --index --whitespace=error ../checks/source.patch
        fi
        git diff --cached --check
        git diff --cached --stat | tee ../logs/changes
        git diff --cached --shortstat -- '*.swift' | tee ../logs/lines
        git diff --cached --unified=0 | bash scripts/unsafe-diff.sh -
        ;;
    verify) ;;
    *) exit 2 ;;
esac
test "$1" = before || test "$(git write-tree)" = "$AFTER"
git diff --exit-code
{ git write-tree; echo "$SOURCE_SHA" "$PATCH_SHA"; } | tee "../logs/$1.tree"
