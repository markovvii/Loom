set -eu -o pipefail
mkdir -p logs
test "$(cat libs/before/revision)" = "$BASE"
test "$(cat libs/after/revision)" = "$BASE"
test "$(cat libs/after/tree)" = "$MODIFIED_TREE"
test "$(cat libs/before/tree)" != "$(cat libs/after/tree)"
{ echo "BASE $BASE"; echo "CLIENT $CLIENT"; echo "BEFORE $(cat libs/before/tree)"; echo "AFTER $(cat libs/after/tree)"; uname -srmo; lscpu |grep -E '^Model name|^CPU\(s\)'; nproc; swift --version; rustc -Vv; dpkg-query -W xclip sway wl-clipboard xvfb; } | tee logs/machine.txt
test -x runner/LinuxPortalTests-test-runner
echo "BOARD_BIN=$PWD/runner/LinuxPortalTests-test-runner" >> "$GITHUB_ENV"
sha256sum runner/* libs/*/libloom_gpui.so | tee logs/libraries.sha256
nm -D --undefined-only runner/LinuxPortalTests.so | grep 'loom_pasteboard_' |tee logs/linked-pasteboard.txt
for symbol in set write read query; do
  grep -E "[[:space:]]loom_pasteboard_${symbol}$" logs/linked-pasteboard.txt
done
for side in before after; do
  export LD_LIBRARY_PATH="$PWD/libs/$side:$PWD/runner"
  exe="$PWD/runner/LinuxPortalTests-test-runner"
  ldd "$exe" |tee "logs/$side-ldd.txt" | grep -F "libloom_gpui.so => $PWD/libs/$side/libloom_gpui.so "
  timeout 30 "$exe" --list-tests > "logs/$side-tests.txt"
  grep -Fx 'LinuxPortalTests.ClipboardTests/testAnotherProgramReturnsWhatWasCopied' "logs/$side-tests.txt"
  grep -Fx 'LinuxPortalTests.LinuxBoardMeasurements/testOwnedPaste' "logs/$side-tests.txt"
  env -u DISPLAY -u WAYLAND_DISPLAY timeout 30 "$exe" LinuxPortalTests.ClipboardTests/testWithoutAClipboardTheInstalledPlatformKeepsItsPasteboard | tee "logs/$side-no-display.txt"
  grep -F "testWithoutAClipboardTheInstalledPlatformKeepsItsPasteboard' passed" "logs/$side-no-display.txt"
done
