#!/usr/bin/env bash
set -euo pipefail
unset CDPATH
umask 077
if [[ $# != 2 || $(uname -s) != Linux ]]; then
    echo "Usage on Linux: bash SpellDesktop.sh LOOM_ROOT PATH_TO_LOOMDESKTOP" >&2
    exit 2
fi
root=$(realpath -e -- "$1")
exe=$(realpath -e -- "$2")
[[ -f "$root/Devkit/desktop/Sources/LoomDesktop/Speller.swift" && -f "$exe" && -x "$exe" ]] || exit 2
host=$(realpath -m -- "${LOOM_HOST_LIBRARY:-$root/Devkit/gpui/target/release}")
rust=$(realpath -m -- "${LOOM_RUST_LIBRARY:-$root/rust/target/release}")
work=$(mktemp -d /tmp/loom-spell.XXXXXXXX)
trap 'rm -r -- "$work"' EXIT
cd "$work"
mkdir home data share config cache tmp core priority excluded

dictionary() {
    printf 'SET UTF-8\n%s' "${3-}" > "$1.aff"
    printf '%s\n' "$2" > "$1.dic"
}

check() {
    local name=$1 group=$2 languages=$3 text=$4 code=$5 names=$6 output=${7-} status=0
    env -i PATH=/usr/bin:/bin HOME="$work/home" TMPDIR="$work/tmp" \
        XDG_CONFIG_HOME="$work/config" XDG_CACHE_HOME="$work/cache" \
        XDG_DATA_HOME="$work/data" XDG_DATA_DIRS="$work/share" DICPATH="$work/$group" \
        LANG=C.UTF-8 LANGUAGE="$languages" LD_LIBRARY_PATH="${exe%/*}:$host:$rust" \
        timeout -k 2s 15s "$exe" --verbose --spell "$text" >out 2>err || status=$?
    : >wanted
    if [[ -n $output ]]; then printf '%s\n' "$output" >wanted; fi
    if [[ $status != "$code" ]] || ! cmp -s wanted out; then
        echo "FAIL $name exit=$status expected=$code or stdout differs" >&2
        head -c 300 out >&2
        head -c 500 err >&2
        exit 1
    fi
    local message="dictionaries: $names"
    if [[ $code == 2 ]]; then
        message="no dictionary for this text in $work/$group, $work/data/hunspell, $work/share/hunspell, $work/share/myspell, $work/share/myspell/dicts"
    fi
    if [[ $(<err) != "LoomDesktop: $message" ]]; then
        echo "FAIL $name unexpected dictionary list or search paths" >&2
        head -c 300 out >&2
        head -c 500 err >&2
        exit 1
    fi
    echo "PASS $name exit=$code dictionaries=$names"
}

dictionary core/en_US $'2\nhello\nworld/S' $'TRY aehlorstw\nSFX S Y 1\nSFX S 0 s .\n'
dictionary core/ru_RU $'1\nпривет' $'TRY аеи\n'
dictionary core/sr_Cyrl_RS $'1\nздраво'
dictionary core/sr_Latn_RS $'1\nzdravo'
dictionary priority/el_Mong_Arab_Cyrl_lAtN $'1\nsaluton'
dictionary priority/el_Mong_Arab_Cyrl $'1\nпривет'
dictionary priority/el_Mong_Arab $'1\nكتاب'
dictionary excluded/mn_Mong $'1\nмонгол'
dictionary excluded/th_TH $'1\nhello'

check corrections core en-US:ru-RU 'Hello wrolds, првиет qqqqqq' 1 'en_US, ru_RU' \
    $'wrolds: worlds, world\nпрвиет: привет\nqqqqqq'
check accepted core en-US:ru-RU 'Hello worlds, привет' 0 'en_US, ru_RU'
check bare-language core sr 'hello здраво' 0 'en_US, sr_Cyrl_RS'
check latin-alias core sr-LATIN-RS 'zdravo' 0 'sr_Latn_RS, en_US'
check near-region core 'sr-Latn-BA.UTF-8:sr-Cyrl-BA@variant' 'zdravo здраво' 0 'sr_Latn_RS, en_US, sr_Cyrl_RS'
check precedence priority 'el-Mong-Arab-Cyrl-lAtN:el-Mong-Arab-Cyrl:el-Mong-Arab' \
    'saluton привет كتاب' 0 'el_Mong_Arab_Cyrl_lAtN, el_Mong_Arab_Cyrl, el_Mong_Arab'
check mongolian-script excluded mn-Mong монгол 2 none
check excluded-language excluded th-TH hello 2 none
check missing-preferred core pl-PL:en-US hello 2 none
