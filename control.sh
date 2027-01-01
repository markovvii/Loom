set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/compared"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
tests=(
    desktop::stage::layer::shots::a_round_mask_matches_the_same_mask_over_a_kept_group
    desktop::stage::runtime_render::desktop_page::desktop_typeset::tests::a_line_counts_utf8_bytes_and_leaves_out_only_its_final_newline
    desktop::stage::runtime_render::desktop_page::desktop_typeset::tests::a_quoted_text_stays_in_its_room
    desktop::stage::runtime_render::hosted_page_tests::lists::the_ring_of_the_keyboard_focus_is_drawn
    desktop::stage::runtime_render::hosted_page_tests::looks::a_row_is_dragged_once
    desktop::stage::runtime_render::hosted_page_tests::texts::a_text_of_the_app_is_selected_by_the_letters_the_app_gives
    desktop::stage::runtime_render::hosted_page_tests::transitions::a_flip_with_drawing_on_the_container
    desktop::stage::runtime_render::hosted_page_tests::transitions::a_flip_without_drawing_on_the_container
    desktop::stage::runtime_render::hosted_page_tests::transitions::views_come_and_go_in_a_mirrored_page_as_recorded
    desktop::stage::runtime_render::hosted_page_tests::transitions::views_in_containers_come_and_go_as_recorded
    desktop::stage::runtime_render::hosted_page_tests::transitions::views_in_containers_come_and_go_in_a_timed_change_as_recorded
    desktop::stage::runtime_render::scene_batch::glass_rendering_tests::a_group_moves_only_the_pressed_panes_children_when_released
    desktop::stage::runtime_render::tests::swift_canvas_and_rust_batch_draw_the_same
    desktop::stage::runtime_render::tests::window_shots::turned::a_text_is_blurred_recolored_and_casts_its_own_shadow
    desktop::stage::runtime_render::tests::window_shots::turned::the_color_of_a_tilt_does_not_show_through_faded_text
    desktop::window::step_tests::hovers_changes_scrolls_and_sizes_in_any_order_show_what_a_whole_frame_shows
)
printf '%s\n' "${tests[@]}" > "$result/tests"
command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
test "$(git rev-parse HEAD)" = "$REF"
if ! "${command[@]}" --no-run > "$RUNNER_TEMP/build.log" 2>&1; then
    tail -40 "$RUNNER_TEMP/build.log"; exit 1
fi
tail -5 "$RUNNER_TEMP/build.log"
for side in before after; do
    if test "$side" = after; then git switch --detach "$REVISION"; fi
    git rev-parse HEAD | tee "$result/$side.head"
    git diff --exit-code HEAD --stat
    sha256sum rust/render/proof/pixels/swift-*.png | tee "$result/$side.files"
    grep 'a.abs_diff(b) > 2' rust/render/gpui_tests.rs
    export LOOM_RENDER_OUT="$RUNNER_TEMP/shots-$side"
    mkdir -p "$LOOM_RENDER_OUT"
    code=0
    timeout -k 30 24m xvfb-run -a "${command[@]}" -- --test-threads=1 --exact "${tests[@]}" > "$result/$side.log" 2>&1 || code=$?
    printf '%s\n' "$code" | tee "$result/$side.exit"
    grep -E '^test |^display-mix at|^thread ' "$result/$side.log"|cut -c1-640 |tail -44
    test "$code" = 101
    grep '^running 16 tests' "$result/$side.log"
    grep 'test result: FAILED' "$result/$side.log"
    find "$CARGO_TARGET_DIR/debug/deps" -maxdepth 1 -type f -executable -name 'loom_gpui-*' -exec sha256sum {} + > "$result/$side.binary"
    test -s "$result/$side.binary"
    git diff --exit-code HEAD --stat
done
cmp "$result/before.binary" "$result/after.binary"
cd "$result"
python3 -B - <<'PY'
from pathlib import Path
import re
def checked(name):
    t = Path(name+".log").read_text(errors="replace")
    outcomes = dict(re.findall(r"^test (\S+) \.\.\. (FAILED|ok)$",t,re.M))
    assert set(outcomes) == set(Path("tests").read_text().splitlines())
    counts = dict(re.findall(r"([a-z-]+ at [12](?:\.5)?x): (\d+) pixels",t))
    details = {}
    for pair in re.finditer(r"^thread '([^']+)' [^\n]+ panicked at ([^\n]+):\n([^\n]+(?:\n +(?:left|right): [^\n]*)*)",t,re.M):
        details[pair[1]] = (pair[2],pair[3])
    return outcomes,counts,details
old,prior,first=checked("before")
new,post,second=checked("after")
for name in old:
    print(name,old[name],"->",new[name],"same assertion",first.get(name)==second.get(name))
    if first.get(name)!=second.get(name):
        print("  before",str(first.get(name))[:450])
        print("  after ",str(second.get(name))[:450])
print("Original counts",prior)
print("Revised counts",post)
assert {name:count for name,count in prior.items() if not name.startswith(("scaled ","tints ","layers "))}==post
assert all(name.startswith(("display-mix ","linear-mix ")) for name in post)
assert old==new
PY

