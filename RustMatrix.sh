#!/usr/bin/env bash
set -euo pipefail
stage=$1
case "$stage" in before|after) ;; *) exit 2 ;; esac
set +e
cargo test --locked --no-fail-fast -p loom-spelling -p loom-bridge --lib --tests -- --test-threads=3 2>&1 | tee "../../$stage.log"
status=${PIPESTATUS[0]}
set -e
test "$status" = 101
python -B - "$stage" <<'PY'
from pathlib import Path
from collections import Counter
import re,sys
stage=sys.argv[1]
def passed(side):
    body=Path('../../'+side+'.log').read_text(encoding="utf-8",errors="replace")
    fail=re.findall(r'^test (.*?) \.\.\. FAILED$',body,re.M)
    print(side,'failures:',fail)
    assert fail==['every_exported_function_catches_a_panic'],fail
    assert 'loom_physics_limits(trust: u8)' in body
    for line in body.splitlines():
        if line.startswith("error:"):
            assert line.startswith(('error: test failed','error: 1 target failed')),line[:160]
    greens=Counter(re.findall(r'^test (.*?) \.\.\. ok$',body,re.M))
    print(side,sum(greens.values()),'tests passed')
    assert sum(greens.values())>1200
    return greens
before=passed("before")
if stage=="after":
    after=passed("after")
    print("Unavailable or regressed:",before-after)
    print("Additional passing tests:",after-before)
    assert not before-after
    assert after-before == Counter(["languages_of_the_system_dictionaries","border::spelling_tests::dictionary_tags_choose_one_script_and_preserve_character_boundaries"])
PY
