# Architecture

How the engine is put together: the pipeline from source to layers, the modules, the host profile, the value model, and what a host provides when it embeds a `LoomView` (context, theme, images, native controls, navigation). It also covers scrolling, sticky headers, swipe actions, list animations and the runtime limits. Read it before embedding Loom in an app or changing engine behaviour; the language itself starts at [start.md](../Sources/LoomCompiler/Docs/start.md), and the Swift side of a host is detailed in the [hosting](../Sources/LoomCompiler/Docs/hosting.md) topic.

## Pipeline

```
source.loom ──LoomCompiler──▶ Document ──encoded()──▶ .loomb bytes
                                  ▲                          │
                                  └──── Document(data:) ◀────┘  (bounded, validated)
Document ──LoomRuntime──▶ Element tree ──LayoutEngine──▶ frames ──Renderer──▶ CALayers
              ▲ state slots, actions                                   (LoomView hosts)
```

- **Compile.** `LoomCompiler.compile(source, prelude:, libraries:, trust:)` parses the language, inlines components, resolves module imports and checks every library call against the document's trust. The result is a `Document`: a tree of nodes with props, an expression table and action bytecode. Literal properties are folded directly. Dynamic properties reuse the emitted instructions when fold analysis found a runtime dependency before evaluation and produced no new helper expressions. A folder build also reuses parsed modules across source files when their bytes match. It records each screen’s dependencies and links each screen separately.
- **Encode and decode.** `document.encoded()` writes the compact binary `.loomb`; `Document(data:limits:)` reads it back and validates every index, jump target, depth and size against `DecodeLimits`. The binary holds no native code, only data the runtime interprets. Its format version is described in [Format versions](#format-versions).
- **Run.** `LoomRuntime` holds the state slots, evaluates expressions with dependency tracking, runs actions and handlers, and builds the `Element` tree, including lazy rows.
- **Lay out and render.** `LayoutEngine` computes frames; `Renderer` maps elements to Core Animation layers. `LoomView` (an `NSView`) hosts the result and owns input, scrolling, native controls and accessibility. `LoomLayerHost` renders the same pipeline into a plain `CALayer` for components embedded as sublayers, without input (see the [hosting](../Sources/LoomCompiler/Docs/hosting.md#layer-hosts) topic).

## Format versions

A `.loomb` starts with `LOOM` and a little-endian `UInt16` format version. `Document(data:)` accepts versions 1 to `Document.formatVersion` and refuses a newer one (`unsupported version N`) before it reads anything else. `encoded()` writes the **oldest** version that holds what the document uses, so a document that uses nothing new keeps the same bytes and still loads in older runtimes.

| Version | Needed for |
|---|---|
| 1–4 | The base format: strings, state, functions, expressions, actions, nodes, handlers, sources, meta |
| 5 | Compiled vector drawings (`Svg`) |
| 6 | Record shapes (records with a fixed key set) |
| 7 | Timers, `await`, `exclusive` actions, `groupBy` and the version 7 built-ins |
| 8 | Await groups, `frame` and `store` instructions and the version 8 built-ins |
| 9 | Properties whose key is above 255, such as `fontFeatures` |
| 10 | The `shortCircuit` instruction: `&&`, `\|\|` and `??` whose right side does more than read one value |

**Property keys.** `PropKey` is a `UInt16`. Each property of a node is written as two bytes and its value:
- the key's low 8 bits;
- a tag byte: the value kind in bits 0–1 (`0` constant, `1` expression, `2` binding, `3` action) and the key's high bits in bits 2–7.

A key below 256 has zero high bits, so its bytes are the ones every earlier version wrote. A key from 256 to 16,383 sets the high bits and makes the encoder write version 9. A decoder rejects high bits in a version 8 or older document (`bad prop tag`) and a key it doesn't know (`bad prop key`). Up to 16,384 keys fit; the compiler's duplicate check holds 512, and `PropKeyFormatTests` fails before either is exceeded.

**Adding to the format.** A change that older runtimes can't read takes the next version number:
1. Bump `Document.formatVersion`.
2. Set a `requiresVersionN` flag on the `Writer` where the new data is written, and lower the written version only when the flag is off (the chain at the end of `encoded(formatVersion:)`).
3. Gate the decoder on `version >= N`, so the new data is refused in an older document.
4. Add a fixture compiled by the previous engine to `Tests/Fixtures/format` and keep `PropKeyFormatTests` decoding it and writing it back byte for byte.

A host that ships compiled documents separately from its app, such as a screen-update channel, should only ship documents built by an engine with the app's own format version, or check the version byte before it installs a document.

## Modules

| Module | Role |
|---|---|
| `LoomCore` | Values, bytecode, the binary codec and its limits, the reactive runtime, layout. No AppKit. |
| `LoomCompiler` | Lexer, parser and code generator; library declarations and profiles; the embedded docs (`Sources/LoomCompiler/Docs`). |
| `LoomUI` | `LoomView`, the renderer, the CoreText text system, themes, images, native controls, accessibility, `LoomSections`. |
| `LoomNavigation` | `LoomNavigationController`, a generic stack of screens over `LoomNavigationStage`. |
| `LoomTools` | The editor, the Demo gallery, developer commands and the `loom_*` agent tools. |
| `LoomCommandLine`, `loomc` | The command line ([tools/cli.md](tools/cli.md)). |
| `Loom2D`, `LoomDeformables` | 2D rigid bodies and deformable bodies for `Physics { }` ([physics.md](physics.md), [loom2d.md](loom2d.md)). |
| `Loom3D`, `Loom3DPhysics`, `LoomGLTF`, `LoomModelPayload` | Metal 3D scenes, 3D rigid bodies, glTF import and the model payload ([loom3d.md](loom3d.md), [loom3d-physics.md](loom3d-physics.md), [3d-models.md](3d-models.md)). |
| `LoomGame` | Fixed-step clock, game camera and the other game primitives ([game-core.md](game-core.md)). |
| `LoomAudio`, `LoomAudioPayload` | Sound effects, music, positional sound and the audio payload ([audio.md](audio.md)). On Linux and Windows `LoomAudio` is `Sources/LoomAudio/Portable` with its own mixer; the host supplies the output device. |
| `LoomAssetCore`, `LoomAssetServer`, `LoomCMSVerifierServer`, `LoomServiceSandbox`, `LoomAssetClient`, `LoomAssetWire` | Parsing of plugin archives, metadata, stored values and signatures in a sandboxed helper process, the app-side client and the wire formats between them ([security.md](security.md)). |

Nothing in `LoomCore` or `LoomUI` depends on the physics, 3D or audio modules (`LoomCore` uses only the game data types of `LoomGame`, such as pixel art and tilemaps); they register themselves with the runtime when a host installs them (for example `Loom2D.install()`).

## Host profile

`LoomHostProfile` is everything host-specific the compiler and the tools need, installed once at startup as `LoomHostProfile.current`:

- `name`, the `prelude` (the host's components, as Loom source), `preludeDocs` and `libraries()` (every library the compiler checks calls against: the engine's and the host's);
- `docs`: extra documentation topics by name, such as a host's UI guidelines. `loomc docs`, `loom docs` and the `loom_docs` agent tool list them after the engine's topics, serve `<topic> <heading>` sections and include them in `search`; `export-profile` writes them to `docs/<topic>.md`;
- `tooling` (`LoomHostTooling`): where the developer tools find the host's sources and strings in a checkout (`sourceDirectories`, `localizationDirectory`, `stringsPath`, `themeOverridePath`, `hostSourceDirectories`), the editor's assistant tooltip and the library the Demo gallery's message finder reads.

`LoomHostProfile.engine` is the default: no prelude, only engine libraries, and tooling that names no host. `loomc` runs it unless a host wraps `loomc` with its own profile or passes `--profile <dir>`; `loomc export-profile <dir>` and `LoomHostProfileFile` write and read a profile as data, and `profile.with(tooling:)` keeps a loaded profile's tooling separate from its prelude and libraries.

## Embedding a view

```swift
import LoomCompiler
import LoomCore
import LoomUI

let source = """
state count = 0
VStack(spacing: 8) {
    Text("\\(count)").font(.title).id("value")
    Button("Add") { count += 1 }.id("add")
}.padding(16).background(.surface)
"""
let document = try LoomCompiler.compile(source, trust: .user)
let view = LoomView(document: document, theme: .light, frame: NSRect(x: 0, y: 0, width: 320, height: 200), trust: .user)
view.onEmit = { name, args in print(name, args) }
view.runtime.set("count", .int(5))
```

- State slots are the document's contract with its host: the host sets them through `view.runtime.set(_:_:)` and reads events from `emit(...)` through `onEmit`. The view redraws on the next main-queue turn; `updateNow()` applies pending changes at once (tests).
- `LoomView`'s `trust` defaults to `.untrusted`. Pass the same trust you compiled at.
- A host that runs third-party documents compiles them out of process and never accepts bytecode from outside its bundle or its own compiler; see [security.md](security.md) and the [Devkit](../Devkit/README.md#hosting-documents).

## Values and records

A `Value` is plain data: nil, bool, int, double, string, list or record. A record is a `LoomRecord`: a `LoomShape` (the sorted key list, interned process-wide with a numeric id) and the values in key order.

- Field reads go through a per-instruction inline cache of (shape id, index), so reading `item.title` across a list of rows of one shape is an index after the first row.
- `["a": x, "b": y]` literals compile with their shape resolved at decode time, so building a record is one array.
- Hosts that return many rows should build them with a pre-registered `LoomShape.builder([...])` and `make(values)` in the declared order; declaring the keys sorted makes `make` zero-copy. `Value.record([String: Value])` is the convenient initializer for small or one-off results.
- `LoomRecord` keeps a dictionary-like API (`r["k"]`, `keys`, `count`, iteration, `merging`, `dictionary`). Equality compares shapes and values.
- `Document.meta` is a `LoomRecord` of the document's `meta key = value` lines.

## Context, theme and strings

Documents never read globals. Everything environmental comes from the `LoomUIContext` the host builds once and hands to every view:

- the theme (`LoomTheme`: colour tokens, fonts, `isDark`, an image registry);
- `localize(key)` for `l10n` keys;
- factories for native controls, media, glass and hosted layers;
- optional services such as `copyAttributedText` for rich Copy.

The image registry (`LoomThemeImages`) can prefetch the constant image names of a document (`LoomThemeImages.names(in:)`) on a background queue while the host sets up the screen, so the first layout has every image without main-thread rasterisation.

### Theme switch

- Every `LoomTheme` has an `identity` (a hash of its colours, fonts and `isDark`). Setting the same theme again does nothing.
- With the same fonts, a switch runs one colour pass over the layers that resolved a colour token, inside one `CATransaction` with actions off: no new context, layout, text shaping or render walk. Shaped text keeps its lines and redraws its runs in the new colours; native controls get the new theme in place.
- A font change takes the full path (relayout and render).
- `LoomView.update(theme:)` takes a context whose theme alone changed.

### Copying text

Cmd+C and the text menu's Copy pass the selection to `LoomUIContext.copyAttributedText` when the host sets it: the shaped runs' fonts, strikethrough and underline, and `.link` set to each link's target. Without it, `copyText` gets the plain string.

## Images

- **Image sources.** A `LoomImageSource` (`LoomView(..., images:)`) serves images that load asynchronously. `Image(name)` asks the source first; the source claims the names it owns (`handles`, for example `avatar:<id>`), other names go to the theme registry. `loadImage` may deliver at once from a cache (the image is in the first frame) and again later (a photo after a placeholder; `animated` cross-fades for 0.2 s). A request is cancelled when the layer is recycled or the name changes, and late deliveries for an old request are dropped. When images outside the viewport change size, for example the tiles of a zooming grid, they keep their pictures and images created more than 200 points away meanwhile stay empty: a kept picture asks for its new size when it enters the viewport, an empty one when it comes within 200 points, and all of them when no image out there has resized for 0.25 s. A theme switch keeps each image until its replacement arrives. `thumbnailImage(_:size:scale:)` can return a small image at once (a blurred mini thumbnail) that stands in while a dropped image loads again after its hidden view returns (see [performance.md](performance.md#memory)).
- **Changing registry images.** `LoomImageNames.watch(name)` / `unwatch(name)` mark names whose registry image can change. `invalidate(names)` (any thread) reconfigures only the live layers that show those names, in one transaction, with no render pass or layout; `forget(names)` only drops cache entries. A watched image keeps its row out of list flattening.
- **Image pipeline.** `LoomImagePipeline` is an image source with per-prefix loaders: `pipeline.register("photo:") { name, size, scale, deliver in …; return cancel }`. A loader delivers decoded images in stages (`deliver(thumbnail, false)`, then `deliver(full, true)`) from any thread, and `LoomImagePipeline.background { }` runs work on the pipeline's worker threads. The element's `contentMode`, `cornerRadius` and `blur` reach the loader as `LoomImageOptions` and are drawn into the bitmap off the main thread; a baking loader (`register(_:baking:)`) draws them itself. One load per name, size, scale and options is shared by every element; loads start on the next run-loop turn and are cancelled when their last element goes away. Deliveries reach the main thread in batches, one transaction per batch. The pipeline, `TransformImageArguments` and `ImageDataTransformation` are portable: CoreGraphics bakes the options on a Mac, the Swift renderer of `LoomPictureDrawing` does it elsewhere.
- In a flattened list row, source images are separate layers on top of the row's bitmap.
- **Zooming into a viewer.** `LoomView.interactionView(id:)` returns a proxy view over an element (with `copy()` as its snapshot; its corner radius is the clipped layer's; an element with `.morphRadius()` gives it its `.cornerRadius` or `.glass` radius instead, and `.morphRadius(r)` gives it r, at most half the shorter side) and `setInteractionHidden(_:id:)` hides the element while a viewer is open.

## Native controls

`LoomUIContext.nativeControls` names node kinds the host renders with its own AppKit views, and `makeNativeControl` creates them. Loom keeps the element's frame in its layout and places the native view over it, updates the view from the element, and routes value changes to the binding or the nearest `onTap`.

- **Text fields.** `measureNativeControl` measures a field (a growing field is as tall as its text; `TextField(…).lineLimit(n)` grows up to n lines, also in Loom's own field when the host maps no `.textField`), `frame(for:)` places a control inside its element, and `LoomNativeTextInput` gives `LoomView` the responder, `shake()` and Return (`onSubmit`). With `previewNativeControl`, a field shows a host-drawn bitmap until it is first focused, and the real view is created then and kept. `LoomView.focusField(id:)` puts the caret in a field, `shake(id:)` signals failed validation, and `hasTextInput` answers without creating fields.
- **Hosted layers.** `LoomView(…, layers:)` (or `hostedLayers`) makes a host layer (`LoomHostedLayer`) for a `Media` element inside Loom's layer tree; `hostedLayerFilter` decides which elements are offered to it.
- **Natives that follow scrolling.** Native views inside a vertical scroll (switches, sliders, fields, media) live in one container per scroll at content coordinates. The container is clipped to the scroll's frame, its document view takes the content layer's position and size whenever `ScrollLayer.apply` sets them (in the same transaction), and it carries the content's animations: the glide, springs and blends. So natives move with their rows in every frame of a drag, wheel step, glide, rubber band, programmatic scroll or anchoring shift, with no per-frame main-thread work during a glide, and a scroll step moves one view instead of every hosted view. `hostedViewsFollowScroll` is on by default; a host that turns it off places natives in the view itself from the model offset, where they don't follow a glide and aren't clipped by the scroll. `mediaFollowsScroll` also renders media without layers. `retainsFollowedMedia` hides leaving media in place for hosts that pool their views. `renderMargins` sets how far beyond the viewport rows are created and kept.
- **Loom content above natives.** Native views draw over the `LoomView`'s layers. A subtree marked `aboveNatives()` renders into a raised layer-backed subview kept above them; hit testing returns the `LoomView` only over that subtree's painted elements, so natives below keep their clicks. `aboveNativesInScrolls` extends this to a subtree inside one vertical `ScrollView`.
- **Host-owned frames.** A control conforming to `LoomHostFramedControl` keeps the frame its host gives it and receives `slotChanged(_:)` with the element's rect instead.
- **Click pass-through.** With `passesThroughUnpainted`, a click on the `LoomView` that hits no painted or interactive element returns nil from `hitTest`, so the view below gets it. `takesClick(at:)` is the same test for hosts. A view marked `hitThrough()` and its subtree take no clicks in this test or in the `aboveNatives()` hit test.
- **Pausing loops.** `pausesWhenInactive` freezes endless animations (repeating keyframes, spinners) while the window is not key and resumes them where they stopped. Transitions and moves on those layers jump to their end.

## Scrolling

Every `ScrollView` scrolls on layers; there is no `NSScrollView` behind a Loom scroll.

- **Overscroll is a real offset.** A trackpad drag past an edge sets the offset below 0 or past the maximum, so scroll observers, `.loadMore`, anchoring and hosted views all see the stretch. Release springs back critically damped. `.elastic("top"|"bottom"|"none")` limits the edges per scroll, and `scrollElasticity = .none` turns it off for the view.
- **Input.** Steady wheel deltas are coalesced and applied once per display frame; began, ended and momentum events apply at once. Line scrolls move 24 pt per line. Page Up/Down, Home/End and Space/Shift-Space page the first scroll when nothing is focused. With `routesKeys` on, a key goes first to the focused control, then to a focused text field, then to the document's `on key(name, modifiers)` (arrows, Escape, Page Up/Down, Home/End, Return, Delete, Forward Delete and Space, with modifiers; the `input` topic).
- **Scroller.** An overlay scroller, hidden at rest, that takes knob drags, track paging and option-click jumps; `LoomView.scrollerInsets` insets its track.
- **Programmatic scrolls.** `scroll(_:toOffset:animated:)` without a timing function runs a critically damped spring that settles within the duration. `LoomView.autoscroll(_:with:)` scrolls toward a drag that leaves the scroll. A document scrolls with `scroll.to(id, anchor)` and `scroll.toOffset(id, offset)` (`import scroll`), which run after the action's changes are laid out and realise a lazy row first.
- **Observing.** `addLiveScrollObserver` reports a gesture's start and end; `visualScrollOffset(of:)` gives the presented offset. A document reads the offset with `ScrollView(offset: $y)`, and a view's size and top-left in the root (`width`, `height`, `rootX`, `rootY`; on a scroll also its offsets and content size) with `.geometry($g)`, written in the same update as the scroll or layout.
- **Accessibility.** A scroll whose content overflows is an `AXScrollArea` with its visible children.
- `shouldScroll` lets the host drop events (for example during a live swipe).
- **Momentum on the render server, with NSScrollView's physics.** Trackpad scrolling uses ports of the classes a real `NSScrollView` uses, checked bit for bit against vectors recorded from them: the stretch under the finger is `ScrollRubberBandModel` (its rubber band filter, 0.075, in whole points), the release velocity is `ScrollGestureVelocityModel` (its scroll wheel monitor), and when the finger lifts the whole glide is planned at once in `LoomScrollMomentum` (its default momentum: a quartic to a whole-point destination and, at an edge, its bounce, which also snaps back a stretched release).
  The plan is a discrete `CAKeyframeAnimation`, one value per display frame, on the scroll's content layer, its pinned headers and its native views' container, issued a short window ahead (`glideLookahead`, 0.25 s, ramped in over the first frames) and reissued as the window runs out, so the render server moves the content and a busy main thread doesn't stutter it.
  Each display frame the main thread only writes the matching model offset, so scroll observers, `.loadMore`, anchoring and lazy rows (realised ahead of the window) see the real position.
  Content that changes above the viewport rebases the plan without a jump.
  A new trackpad touch or wheel event, or a programmatic scroll, stops the glide at the presented position, and the system's momentum end freezes it as `NSScrollView` does; a stretched edge then snaps back or follows the finger. There is one glide engine (`LayerScrollGlide.swift`); the system's momentum events are not followed. `LOOM_MOMENTUM_LOG=1` logs the momentum events.
- Dragging and wheel steps run on the main thread; only the momentum after release runs on the render server.

How lists keep what the user sees in place is in [list-stability.md](list-stability.md).

## Navigation, sections and pages

Every screen is its own document with its own runtime and responder, so navigation moves whole views:

- **`LoomNavigationController`** (LoomNavigation) drives push/pop and swipe back for the host's navigation stage: pages are layers moved by one spring, and a swipe in the back direction (`LoomSwipeTracker`; `LoomView.scrollInverted` is set by the host from the system preference) pops past a quarter of the width.
- **`LoomSections`** pages between sibling screens: its `view` is a `LoomView` rendering `SectionsLayout.loom`, with each mounted page as a host-framed `Media` slot that the sections place and spring themselves. With `init(frame:count:)` only the selected page takes clicks and accessibility. A drag locks to horizontal on its first delta and switches when faster than 180 pt/s or past 0.35 of the width. Moving `view` out of its window during a swipe restores the selected page and discards the partial drag.
- **`Pager(selection:) { pages }`** is the same paging inside one document, for pages that share a runtime. Only the selected page and the page being dragged to or from are rendered; other pages keep their elements and scroll offsets. Measurement, layout, text shaping and lazy row realization of a page that is not shown wait until the page is about to show, by a drag or a selection. Nothing runs at rest.

## Sticky headers

`.sticky(cond)` on the top element of a lazy `for`'s row makes it a section header that pins at the top of the scroll view, pushed up by the next header; `.sticky("fixed")` pins without being pushed.

- The runtime keeps the sorted indexes of sticky rows without realising rows, evaluating the row template's top-level `sticky` props per item; only an edited range is re-evaluated on incremental updates. Keep the condition to the item's own fields.
- The real row is moved to its pinned place (no copy), drawn above other rows, and hit-tested first. The pinned row is realised even when its natural place is far above the viewport.
- Cost: one binary search and one row re-walk per scroll event; nothing per frame or at rest.
- Sticky headers are vertical only.

## Horizontal lists

`List(.horizontal)` is the lazy list along x inside a `ScrollView(.horizontal)`. Realisation, prefetch, incremental edits and animations are shared with vertical lists; sticky headers are vertical only.

## Swipe actions

`.reveal(leading:, trailing:) { … }` (with `onReveal`) adds swipe actions to a row. A horizontal trackpad swipe that begins over the row starts a session that slides the row and reveals its buttons, with springs, rubber banding, an armed state past the threshold and a fill on a full swipe. The motion is simulated on the main thread and handed to Core Animation as keyframes, so nothing runs while the row settles. Starting a swipe on another row closes the open one. The buttons are drawn above the row's parent, so a row may paint its own opaque background; only the optional `surface:` highlight is drawn under the row, so a row that uses `surface:` must not paint an opaque background.

## List update animations

An update that changes a `for`'s rows is structural and animates with the host's structural animation (`meta structuralAnimation`, 0.2 s by default; 0 applies updates at once):

- existing rows move and resize on ease-out (or on the `LoomCurve` a host passes to `LoomRuntime.animateNextFlush(_:curve:)` for that flush); a flattened row that only moved keeps its bitmap, pinned to its top edge;
- inserted rows fade in; removed rows fade out while the gap closes; moves slide;
- rows that enter because of a scroll, and a list's first population, don't fade.

The cost scales with the change, not the list: the old and new items are compared from both ends, only the edited range is keyed, and row offsets after it move by one vectorised add. Anything unexpected (a key that reads the index or state, several distant edits) falls back to a full keyed diff. Rows that slide entirely outside the viewport move without animation.

Republishing a list whose items are mostly unchanged costs only the changed rows:

- a realised row whose item is unchanged (the same value, or an equal one) is not evaluated, marked, measured or redrawn;
- when only values from outside the row change (a `let` above the `for`, such as `let shown = filter(rows, …)`, or the row's index after a move), the row's locals are updated and only the template expressions that read one of them run again; actions read the new values when they run;
- an update that keeps the number of rows keeps the list's row placement and its record of created rows: only a row whose element was replaced or whose offset moved is placed and revisited.

### Resources owned by a realised lazy row

An app-trusted host can call `LoomView.bindLazyRowResources(to:prepare:retire:)` on the main thread with a lazy `for` element before any of its rows are realised. The `for`'s key must depend only on the raw item and constants (no state, outer locals, indexes or calls).

- `prepare` runs synchronously before the realised row's descendants are evaluated, with the row's lifetime and raw item. It must return before rendering, dispatching actions or mutating the view, and must not retain the view.
- A lifetime belongs to one physical row. Updates and moves that keep the row keep its lifetime; a newly realised row gets a fresh one, even when it reuses a removed row's key.
- `retire` runs once on the main thread after the removed row has been detached or frozen for its exit animation.
- When replacing a document, pass the binder to `update(context:document:bindLazyRowResources:)` so it runs on the new runtime before sources start. Set `rowHeightHint` first so a populated list can compute offsets without creating rows.

## Reveal and flash

`LoomView.reveal(id:animated:flash:)`, and `ui.reveal(id)` from a document, scroll an element into view and optionally flash it:

- The element is centred in the viewport minus the bottom inset; a row in the top half, or taller than the viewport, scrolls to the top; the offset is clamped to the content.
- Within one viewport the scroll is a 0.35 s spring; further away the content starts one viewport from the target and eases in over 0.35 s. A user scroll or a new reveal cancels it.
- The flash is a layer in the `focus` colour token whose opacity springs to 0.5 and back. Inside a card it is clipped by the card.
- `ui.reveal` waits for an id that does not exist yet (data arriving later) and retries after each update on the next run-loop turn, then drops it. A scroll, a new reveal or a new document drops it too:

```swift
state focus: String = ""
on appear() { if focus != "" { ui.reveal(focus) } }
```

## Safety and limits

`Document(data:)` validates the magic and version, every index (strings, state, expressions, actions, nodes), jump targets, that the node graph is a tree, depth, and every collection and string size against `DecodeLimits`. The VM has no I/O: actions change state slots, call declared library functions or `emit` an event, and the host decides what an event may do. Images come only from the theme registry, SF Symbols, plain bundle names (no `/`, `..` or `~`) or host image sources.

`LoomRuntimeLimits` (`Sources/LoomCore/Limits.swift`) bounds what a document can make the app do: expression and action steps, string and value sizes, live elements, continuous evaluation time, native views, bitmap sizes and geometry. Hosts read `LoomRuntime.exceeded`. The full table, with the trust levels each limit applies at, is in [security.md](security.md#runtime-limits).

Fuzz targets and how to run them are in [security.md](security.md#fuzzing).

## Rules and pitfalls

- A document never reads globals or the clock directly; everything comes from state slots, the context and declared libraries.
- `.loomb` is a build artifact compiled from source by your own compiler. Never load bytecode from outside the app bundle.
- Compile and render at the same trust; a `LoomView` defaults to `.untrusted`.
- Nothing animates by default: a change animates only under `withAnimation`, a view's own `animation`/`transition`, or the host's structural animation.
- Give every `for` over records a stable `key`; without it rows lose their state and moves don't animate.
- Code that changes layers while a list scrolls should go through `LoomView.performOnScrollFrame(_:)` and pool removed layers ([performance.md](performance.md)).
- Native views always draw above Loom layers unless the Loom subtree is marked `aboveNatives()`.

## Additive compositing

`.blend("plusL")` assigns Core Animation's `plusL` compositing operation directly to the element's layer on macOS 10.13 and later. The compositor adds both the foreground colour and its alpha to the backdrop. The mode uses the existing blend modifier and layer lifetime at every trust level. The [surface reference](../Sources/LoomCompiler/Docs/surface.md#blend) includes a translucent highlight example.

## Alpha morphology

`.alphaMorphology` installs Core Image morphology, optional Gaussian blur and coverage-to-colour filters on the existing Core Animation layer. Subsequent changes to that layer and its child layers pass through the same filters. A separate `.blur` is applied last and keeps its animation key path. Untrusted documents are limited to 8 points of dilation, erosion and Gaussian radius. Higher trust levels allow 64 points. The [surface reference](../Sources/LoomCompiler/Docs/surface.md#alphamorphology) shows the modifier in a document.

LoomDesktop takes the same rules from `AlphaMorphologyPlan` in LoomCore and applies them on the CPU to a bitmap of the view. It grows and shrinks the outline with a disc, and lowers the resolution for a radius above 32 pixels.

## Pointer-driven transforms

`.pointerTransform` maps absolute hover coordinates into the bounds of the element or a named ancestor. One per-view frame subscriber writes the composed matrices into the existing layers in one transaction. Pointer input does not write document state. Each layer may use its own parallax, rotation, perspective, depth and zoom and may forward the pose to a shader argument. The frame clock requests the fast display rate up to 120 Hz at app trust. Untrusted documents use the existing 30 Hz cap. See the [surface reference](../Sources/LoomCompiler/Docs/surface.md#pointertransform) for a layered example.

## Inverting transforms

`LoomTransform3D.checkedInverse()` returns nil when a transform has no usable 3D inverse. Nil doesn't mean the layer is invisible: a layer flattened along z has no inverse and is still on screen, while an edge-on layer has one. To map a pointer into a layer, intersect the layer's plane; passing z = 0 through the inverse is wrong for any tilted layer.

Comparing the determinant with zero isn't enough, because rounding leaves most rotated singular transforms a tiny nonzero one. Two checks catch different cases:

- **Cancellation.** The determinant must exceed 1e-12 of the summed magnitude of its 24 products. This catches two flattened axes, where the inverse can look moderate.
- **Condition.** The summed magnitude of the entries times that of the inverse entries must stay below 1e12, with lengths measured in units of the transform's own largest offset, or of 1 when that is smaller. This catches a flattened layer that is turned and turned back, where one column holds only rounding noise. The unit keeps a long scroll from looking singular.

A determinant below the smallest normal number and nonfinite values give nil too. The checks compare against rounding noise, so extreme inputs can still fall on the wrong side: a flattened layer whose noise is then scaled up along z by far more than 1000, or nested perspective layers with tiny scales or offsets of many perspective distances.

## Image sampling

`.sampling("nearest" / "linear" / "trilinear")` sets the Core Animation minification and magnification filters of the element's layer, and of the host's layer when the element is a `Media`. `trilinear` minifies through mipmaps and magnifies linearly; an empty value restores the `CALayer` default, linear. Recycled and unhosted layers get the default back. The element keeps its own layer, so it is never drawn into a flattened row bitmap. See the [views reference](../Sources/LoomCompiler/Docs/views.md#image).

## Fractional frames

Layer frames are rounded to backing pixels and centred children to whole points by default. `.pixelSnap(false)` keeps the element's layout frame exactly as computed, both in the layer and in the parent's centring offset, which matches a native view placed at fractional coordinates. It is the document form of the host's `LoomView.fractionalLayerFrameIDs`. See the [layout reference](../Sources/LoomCompiler/Docs/layout.md#pixelsnap).

## Per-view drag threshold

`LoomView.dragThreshold` (default 3 pt) is how far the mouse must move before an `onDrag` starts, and the slop after which a press stops being a tap. `.dragThreshold(points)` overrides it for one view: the drag gesture armed at mouse down reads `dragThreshold(for:)` (the element's value, else the view's), and the tap slop uses the armed drag view's threshold, or the view-wide value when no drag view is under the mouse-down point. A tap on any other view keeps the default slop. The value lives in the element's rare style, and the runtime notes at load whether any node uses the modifier (`hasDragThresholds`, found in the same pass as its other document flags), so documents without it read no style on a drag. See the [input reference](../Sources/LoomCompiler/Docs/input.md#dragthreshold).

## Tab order opt-out

`LoomView.focusables()` walks the visible tree in document order and collects buttons, tappable views, toggles, sliders and enabled text fields; Tab and Shift-Tab cycle through that list. `.focusable(false)` sets the element's `skipsTab` rare-style flag. When the runtime found the modifier in the document at load (`hasTabOptOuts`), the collected list drops every element that has the flag or sits under a view that has it, so the element and its subtree are never Tab stops; other documents run the walk exactly as before. Pointer input, VoiceOver and programmatic focus don't read the flag. See the [input reference](../Sources/LoomCompiler/Docs/input.md#focusable).

`.busy(cond)` sets the element's `busy` rare-style flag. The runtime notes the modifier at load (`hasBusy`) and bumps `busyGeneration` only when an element's flag flips, so applying a false value costs nothing. `LoomView.hit` drops any hit inside a busy subtree (no tap, press colour or hover) and `activate` returns early for one, which covers the mouse, Return and Space and scripted taps. VoiceOver presses, adjustments and custom actions check it when they run, and `openMenu` checks it for the view that owns the menu. Nothing else reads it: the control isn't `disabled`, so it keeps its look. After a render whose busy flags or structure changed, `syncBusyAnnouncement` walks the tree once to see whether anything is busy, announces `busyLoadingText` 0.25 s after the first busy view appears and `busyDoneText` when the last one goes away, if the first announcement was made and no other window or sheet took the key focus. An accessibility element inside a busy subtree that takes presses reads `busyLoadingText` after its value. See the [input reference](../Sources/LoomCompiler/Docs/input.md#busy).

## Adjustable accessibility

`.accessibilityAdjustable(increment: { … }, decrement: { … })` compiles into one `onAccessibilityAdjust` action, `if #increment { … } else { … }`, whose hidden local the runtime fills with true for increment. `LoomAccessibilityElement` allows `accessibilityPerformIncrement` and `accessibilityPerformDecrement` on any enabled element with that action, runs it, updates the view and posts `valueChanged` so VoiceOver reads the new `accessibility(value:)`. Such an element defaults to the slider role. The built-in `Slider` keeps its own stepping path. The action lives in the element's rare accessibility style, and the role and selector checks read it only when the runtime found the modifier at load (`hasAdjustables`), so other documents pay nothing. See the [accessibility reference](../Sources/LoomCompiler/Docs/accessibility.md#accessibilityadjustable).
