set -eu -o pipefail
for side in before after; do
  file="$(find packages/$side -type f -name libloom_gpui.so)"
  test -n "$file" && test -f "$file" || exit 1
  mkdir -p "libs/$side"
  cp "$file" "$(dirname "$file")"/{tree,revision} "libs/$side/"
done
test "$(cat libs/before/tree)" = 4e9e755d6879ce40e8313b10b90124b888487b66
test "$(cat libs/after/tree)" = "$MODIFIED_TREE"
sha256sum --check <<'HASH'
44daacb85709e64a2e23ca0a89c5fe05e178886fae8189b5afadc443e85f8d2b  libs/before/libloom_gpui.so
0b40ac88a846e299e191134f116a1d23fae07d36f915f48d779e0fa4d4943d6e  libs/after/libloom_gpui.so
HASH
