#!/usr/bin/env bash
set -euo pipefail
test "$GITHUB_REPOSITORY" = markovvii/Loom
test "$GITHUB_ACTIONS" = true
test "$RUNNER_OS" = Linux && test "$SUITE" = portable
export QA_PHASE="$1"
case "$QA_PHASE" in
    before) export AFTER="$TREE" SOURCE_SHA="$BASE" PATCH_SHA=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855;;
    after|joint) ;;
    *) exit 2;;
esac
test ! -e case && test ! -e logs
mkdir -p "evidence/$QA_PHASE"
ln -s "evidence/$QA_PHASE" logs
root="$PWD"
finish() {
    cd "$root"
    if test -d case; then mv case "run-$QA_PHASE"; fi
    if test -L logs; then unlink logs; fi
}
trap finish EXIT
git -C Loom worktree add --quiet --detach "$root/source-$QA_PHASE" "$BASE"
cd "source-$QA_PHASE"
bash ../checks/tree.sh before
bash ../checks/tree.sh after
if [[ $QA_PHASE == joint ]]; then
    patch="$RUNNER_TEMP/selected-layers.patch"
    echo "1115b14a25542f63f6b5967575747640c50e88469b8a7bdc1cbf0a59d0562cf6  $patch" | sha256sum -c
    test "$(git write-tree)" = f8fca2e42f382eccb28eee053b1729933d1c025c
    git apply --index --whitespace=error "$patch"
    git diff --cached --check
    git diff --cached --stat "$AFTER" | tee ../logs/extra-stat
    export AFTER=eb23bee41ebeebbc0e9583ddbddc6bb8a368531c
    test "$(git write-tree)" = "$AFTER"
fi
test "$(git hash-object Sources/LoomUI/Portable/PortableHostedKeyframes.swift)" = 0ab816f5780a0f357a005748b0dc3bd8b814a6e2
test "$(git write-tree)" = "$AFTER"
git diff --exit-code
echo "Source $QA_PHASE $AFTER"
bash ../checks/swift.sh host
bash ../checks/swift.sh build
code=0
bash ../checks/swift.sh test || code=$?
bash ../checks/tree.sh verify
sha256sum -c ../logs/native.sha
df -h .
exit "$code"
