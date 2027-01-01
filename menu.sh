set -euo pipefail
test "${MENU_FIX:-0}" = 1
test "$SUITE" = desktop
file="Devkit/desktop/Sources/LoomDesktop/DocumentMenu.swift"
out="../case/Loom/$file"
test "$(git hash-object "$file")" = 9794ba20c73165f3cda5ed6e5760849b42c882e0
test "$(git hash-object Sources/LoomUI/Portable/Menu.swift)" = e408acfc9265761ae0e4d4edacefe9af775aacd0
grep -F 'private static func list(' "$file" | grep -F -- '-> LoomView {'
grep -F 'var onLevel: ((any LoomPageView,' Sources/LoomUI/Portable/Menu.swift
test -f "$out" && test ! -L "$out"
if cmp -s "$file" "$out"; then
    sed -e 's/self?.level = view }/self?.level = view as? LoomView }/' "$file" > "$out"
fi
test "$(git hash-object "$out")" = 5575a22c80f899de75b244c082e8621db9298d57
diff -u "$file" "$out" > ../logs/menu.patch || test $? = 1
cat ../logs/menu.patch
test "$(grep -c '^+ ' ../logs/menu.patch)" = 1
test "$(grep -c '^- ' ../logs/menu.patch)" = 1
git -c core.fileMode=false --work-tree="$(cd ../case/Loom && pwd)" diff --exit-code -- . ':(exclude)Devkit/desktop/Package.swift' ":(exclude)$file"
