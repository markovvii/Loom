# Native media in lazy rows on macOS

This directory contains an isolated test of [Loom at c35ce04bf](https://github.com/TelegramMessenger/Loom/tree/c35ce04bf6decce13baa973e2ea4f60672c65508) and the proposed change in [list.patch](list.patch). Both runs use the same test source, including the original conditional-row check and an additional check that changes only the ancestor. The Rust bridge is built separately from each tree. The window is a real offscreen AppKit window. The images are rendered test content.

## What is compared

The red view is supplied by the app. In the first series we compare bytes against an AppKit control with the requested opacity. In the second series a blue sibling lies behind the view. The reference there is the meeting of the two views on an ordinary Loom page. No tolerance is used at either scale.

| Check | Before | After |
|---|---:|---:|
| Test images differing from the AppKit control | 22 of 100 | 0 of 100 |
| Overlap images differing from the ordinary page | 10 of 24 | 0 of 24 |
| Differing pixels on the 16 pt badge at 1× and 2×, parent at 0.5 | 256 and 1024 | 0 and 0 |
| Differing pixels with the view's own opacity at 0.5, 1× and 2× | 1536 and 6144 | 0 and 0 |

[Before, per case](before/pixels.txt) · [After, per case](after/pixels.txt)

| 2× crop | Before | After | Reference |
|---|---|---|---|
| Partial swipe | ![Before](before/reader-swipe-2x-list.png) | ![After](after/reader-swipe-2x-list.png) | ![AppKit](after/reader-swipe-2x-appkit.png) |
| View at half opacity | ![Before](before/independent-own-2x-list.png) | ![After](after/independent-own-2x-list.png) | ![AppKit](after/independent-own-2x-appkit.png) |
| With a blue sibling | ![Before](before/overlap-follows-parent-2x-list.png) | ![After](after/overlap-follows-parent-2x-list.png) | ![Ordinary Loom page](after/overlap-follows-parent-2x-ordinary.png) |

The extra `QA-OVERLAP-GROUP` lines record a different experiment. Flattening the two layers into one group before applying opacity produces a different color from the ordinary page in 12 of 24 samples. Both Loom paths retain the existing separate native-view behavior. This test makes no claim about changing that behavior or a full app page passing every checkpoint.

## During a fade

The last four tests compare an ordinary page with a visible row of a lazy list. With a fixed clock they request frames through the same transition. They cover a changing badge, a changing parent, both at once, and a change inside an animation action. Each also covers a control that opts out of following its ancestors. Of 56 observations including reuse, 46 differ in the stock engine and none with the patch. The `QA-29-FADE` lines record both the layer's opacity and the value passed to the control.

In the simultaneous case the two endpoints have the same opacity. At the midpoint the ordinary view has 0.75 of its own opacity, times 0.75 for the inner stack and 0.5 for the outer one. The list originally showed 1. It now matches 0.28125. This test requests a refresh at each observation. The compositor still drives its own animations between updates.

## Reproduce

On macOS with a logged-in WindowServer, Swift, Rust, Python 3 and a checkout of Loom containing the base commit, run `bash reproduce.sh /path/to/Loom /path/to/new-output` from this proof directory. The output path must be new. It holds a disposable source tree and build products. Only the two target lists are appended to the package manifest in that tree, for the focused tests and executable. The fixture uses helpers from the upstream LoomUI tests. To compare logs, look at the 100 `QA-RGBA` and 24 `QA-OVERLAP` lines in each output. The stock run is expected to fail, then all 17 tests should pass with the change.

## Timing

Apple M2, macOS 27.2, Swift 6.4.4, Rust 1.100.0. Both programs run once before timing the series. Each process runs all six traces, rotating the first trace, with binary order balanced over 12 pairs. Each trace uses 64 warmup steps and 240 timed steps. The test checks the scroll position, the number of visible badges and actual dimming as well as elapsed time. Each step submits work to Loom in a Release build. These are not end-to-end frame intervals or measurements of Telegram itself. The paired change is the median of the relative changes within the pairs.

[Measurements](run/times.tsv) · [Summary](run/summary.txt) · [Benchmark](QABench/main.swift) · [Analysis](run-bench.sh)

The [Rust tests on Linux](https://github.com/markovvii/Loom/actions/runs/52418865526) include four regression checks added to both runs. Two pre-existing scroll bar checks failed in both runs. The 183 optimized Mac display checks passed on Linux.
