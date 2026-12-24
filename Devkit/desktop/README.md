# LoomDesktop

LoomDesktop runs Loom screens in a GPUI window on macOS, Linux and Windows. LoomCompiler and LoomCore compile, run and lay out the screen. GPUI shapes the text and paints. The `loom_media` crate decodes pictures, GIFs, stickers and video.

## Run

```sh
./LoomDesktop
./LoomDesktop fixtures/settings.root.loom
./LoomDesktop my.loom --mock my.mock.json --prelude prelude.loom
```

Without arguments it opens a list of screens. Escape returns to the list unless the screen takes the key. `--help` prints every option.

On Windows messages go to the terminal it is started from. A start from Explorer opens no console on Windows 11 24H2 or later, older versions still show an empty one.

Video needs `ffmpeg` with libvpx beside the program or on PATH. The Windows package has it. Linux needs a Vulkan driver, Wayland or X11, fontconfig, libxkbcommon and the ALSA library (libasound).

On Linux and Windows `.sound`, `.audio` and `audio.*` play through the default output device, with the built-in sounds only. On Windows they move along when another device becomes the default. A device that stops is opened again, and the sounds go on where they were. Sound pauses while another screen is shown. Without a device the screen runs silently and tries again, at first after a second and later every eight seconds. `--shot` and `--bench` make no sound. On macOS LoomDesktop has no sound yet.

## Modals and popovers

A document with `presentation = "modal"` or `"popover"` is a card over the screen that opened it, by the rules of the `screens` topic. A modal dims the screen and is as high as its content, with its title, close button and primary button. A popover opens below the pressed view, or above it when there is more room, and is no higher than that room. Started on their own, both stand in an empty window and stay open. `demo/cards.loom` opens one of each.

`emit("open", "name", arguments)` opens `name.loom` from the same folder. The arguments are its initial `state`. It takes the prelude, theme, icons and strings file of the screen that opened it, but nothing from that screen's mock. What it `requires` can come from the arguments or from its own mock, and an account is assumed. A document without a `presentation` fills the window and has no navigation bar. `emit("close")` and Escape go back.

Cards appear and disappear without an animation, and the edge of a modal's header fades without a blur. Tab moves inside the opened document and doesn't reach its close button and primary button. `--fixture` draws the document alone, like `loom shot`.

## Liquid Glass

`.glass(...)`, `glassGroup`, `Segments(glassSize:)` and the lenses of `Toggle` and `StepSlider` are drawn by GPUI's renderer. `--glass gpui|flat` chooses, `LOOM_GLASS` is the same setting for a host, and the default is `gpui` where the renderer has effects, else the flat panel. The window answers whether it has effects when it draws a frame, so a GPU without compute shaders draws the flat panel. `--verbose` prints the choice. The demo is `demo/glass.loom`.

Not drawn: `contentLensing` (the children are drawn as they are), and the rounded clips of ancestors (glass is cut by their rectangle). Glass under a transform other than a translation or a `pressScale` is the flat panel.

## Cursors

`cursor(...)` takes every name of LoomUI. Windows has no hands or copy cursor of its own, so `openHand`, `closedHand` and `dragCopy` are the pointing hand there. With PlatformServices, a cursor from `Platform.current.cursor.set` stays until the pointer reaches a view with another cursor, and one from `push` stays until its `pop`. On Windows `hide` hides the cursor over every window of the program, also while it moves, until each `hide` has its `unhide`. Elsewhere `hide` is not supported.

## Wallpaper

`gradient(type: "wallpaper", …)` is drawn from the pixels LoomUI uses, with its phases, `rotation` and `canvas`. A `pattern` is mixed with the colors, or drawn over them in a dark theme, with `invert` and over one color. A vector pattern is not mixed, and on a renderer without effects no pattern is. Not drawn: a wallpaper from the host theme. Without `colors` it is the `card` color.

## SVG

Shapes, strokes and linear gradients are painted directly. A drawing with a radial, mirrored or repeated gradient, with a clip path that isn't a rectangle, with overlapping shapes that fade together, or with a stroke stretched more one way than the other becomes a picture first, once per size, colors and tint. Android has no such pictures: there a clip path mostly cuts by its bounds, and a gradient is one color.

## Shimmer

`gradient(type: "shimmer", …)` sweeps on the same clock in every view, with all the options of LoomUI.

The moving `mask("shimmer")`, `mask("pending")` and `mask("thinking")` fade a view and its children in strips.
## Turned views

A view with `rotation`, a negative `scale` or a skew is drawn upright into a bitmap, and the bitmap is turned as a whole: text, pictures, shadows, rounded clips and children. The bitmap is kept while nothing in the view changes, so a spinning view is not drawn again. A view made only of shapes and paths is turned without a bitmap. In a view with an emoji, an inner shadow or more than 4096 parts, each child is turned on its own. What cannot be turned, and any view on a renderer without effects, is drawn as before: shapes and their shadows turn, text and pictures only move.

## Opacity

A view with an `opacity` below 1 fades as one picture when its parts overlap: children, the text over a background, a border or a shadow do not show through each other. A view that contains glass, a backdrop or a `.blend(...)`, and any view on a renderer without effects, fades part by part.

## Shadows

A shadow has the shape of the view's box. With `path: false`, and for a `Path`, it has the shape of what the view draws, with its children. That shadow is blurred once and kept while the view moves. Content with an emoji, an inner shadow, glass, a backdrop or a `.blend(...)` casts no such shadow.

## Physics

On Linux and Windows a `Physics` container runs its rigid bodies and joints, with the solver and the rules of [Loom2D](../../docs/loom2d.md): `.body(...)`, `.joint(...)`, force fields, dragging and throwing, the events, `p2d` actions, queries and sources, and `.body(.platformer)` driven by `p2d.input`. Children are drawn and hit where their bodies are. A paused world asks for no frames, neither does a world at rest unless the document has `.platformer`, `on tick` or `on fixedTick`, and a document without `Physics` has no world.

[2D games](../../docs/game-core.md) run too: the `camera:` of a container moves and zooms its views, and presses land where the views are shown. `Sprite` plays its sheet with its events, on its own or on a body. `Tilemap` shows its layers, collides, reports triggers and follows `p2d.setTile`. Pixels are enlarged to whole device pixels without smoothing. While a zoom moves, the last picture of a map is stretched, and the sharp one follows when the zoom rests. Pictures that left the screen are kept up to 32 MB, and a game that is no longer shown gives all of them back.

Not simulated: soft bodies, particle ropes and cloth, fluids and grains, letters and confetti. These views stay as they are laid out. Keys don't drive a `.platformer`, and `p2d.keys()` is empty. On macOS LoomDesktop has no physics yet.

## Rounded clips

A rounded `clip()` cuts everything in the view. Boxes and pictures get the corners themselves. If a path, text, a shadow or a radial gradient reaches into a corner, the renderer masks the whole view. Without effects these are cut by the rectangle.

## Blur

`.blur(radius)` softens text, icons, shapes, paths, pictures and stacks. The host draws the view into a small bitmap, blurs it and keeps it while nothing in it changes. A view that contains an emoji, an inner shadow, glass or a `.blend(...)` is drawn sharp. A changed radius follows `.animation(...)`.

## Shaders

`MetalView` draws `gradient`, `aurora`, `meshGradient` and `blob`. `.colorEffect`, `.distortionEffect`, `.layerEffect` and `.shader` draw the built-in effects over a view: `grayscale`, `tint`, `shimmer`, `noise`, `wave`, `ripple`, `pixellate`, `mosaic`, `glow` and `scatter`. `identity` and all of these take blur passes, `passes: [["blur": 8]]`. `.alphaMorphology` draws the silhouette of a view the same way. The limits are in [docs/shaders.md](../../docs/shaders.md#loomdesktop). Custom Metal is not drawn.

## 3D scenes

`Scene3D` is drawn on the CPU on Linux and Windows, with four samples per pixel and the camera, light and fog formulas of the Metal renderer. `Mesh`, `Voxels`, `Model` and `Terrain` cast and receive [directional shadows](../../docs/loom3d.md). The renderer skips glyph materials, grass, `Particles3D`, linear lighting of meshes, tilt-shift and `Panel3D`. Shader materials draw as `lambert`, `mist`, `vignette`, `cloudShadows` and `idleFps` are ignored, and a picture is at most 2048 px on its longest side. A `Model` needs a payload that the host registered with `ModelLibrary`. A scene at rest asks for no frames, a removed or hidden one gives back its buffers, and a scene that takes long to draw runs at 30, 20, 10 or fewer frames a second. The host reports no key releases, so `on key(code, down)` only runs with `down` true.

For `.ascii`, LoomDesktop renders a grid of cells with its monospaced font. See the [ASCII farm](../../Sources/LoomGalleryDemos/GalleryAscii.swift) for sky, water, grass and daylight controls. Font metrics and glyph coverage depend on the platform.

For `Emitter3D` in an app document, supply the sprite image through the host or map its name to a local PNG in the `--media` file. A paused scene redraws when the host supplies a new image. Reusing the same image leaves the scene idle. [Image and draw limits](../../docs/loom3d.md) apply per scene.

`Scene3D` runs rigid bodies, joints and motors on the same fixed steps as on macOS. In [Pebble Mill](../../Tests/Fixtures/demos/games/pebblemill.loom), press Space to throw the ball and R to reset the bodies. See [Loom3D](../../docs/loom3d.md#loomdesktop) for the available events and `g3d` operations.

## Bent edge

`.bendsBottom()` curves the last 21 points of a vertical `ScrollView` away from the viewer and fades the rows at the bottom. Scrolling, layout and hit testing stay the same.

Horizontal scroll views, pagers, small views and views inside a blurred one keep a flat edge. The edge also stays flat while a blurred or shaded row crosses it or if its contents cannot be drawn into a bitmap. Use `.bendsBottom(false)` to turn the effect off.

## Views beside rows

`.rowPin(...)` keeps a view of an embedded screen beside its rows in the list of another one, with LoomUI's rules and names: `overlay.pinRows(to: list)` names the list, and `holdRowPins()` and `releaseRowPins(duration:timing:)` go around a change that moves rows. With Reduce Motion the views jump. The handlers hear of a fling while it runs; only `scroll` actions report their whole way at the start.

`overlay.passesThroughNonInteractive = true` leaves clicks, hover, wheel, menus, pinches and dropped files to the screen below, except over the overlay's own controls. It is off by default. A wheel that the overlay doesn't use goes to the screen below even over a control. With `paintsBackground = false` the overlay does not cover the list with its background.

## Parts of a text

`Text(value).glyphRange(from, to)` draws only the letters of a UTF-16 range. Measuring, wrapping, alignment and hit testing use the whole text, and the letters keep their ligatures, kerning and joined forms because the text is not shaped again. A cluster belongs to the range that contains its first unit, and the ellipsis of a shortened text has the index `-1`.

`Text(value).alongPath(rect:, radius:, offset:, speed:, inset:, anchor:, tracking:, repeat:)` sets the shaped clusters on the edge of a rounded rectangle with the geometry LoomUI uses, so ligatures, joined letters, emoji and right-to-left runs keep their shapes and advances. Each letter is drawn once and then only [turned](#turned-views) and moved. An emoji, and every letter on a renderer without effects, moves along the edge but stays upright. `speed` runs on the view's own clock; the text stands still with Reduce Motion, in an inactive window and in a fixture picture, and frames are asked for only while a letter is on screen. A new colour or size keeps the distance travelled, and a new argument starts again from `offset`. A text with inline images, spoilers, quotes or filled spans stays on its line.

`replicate(count:, x:, y:, rotation:, scale:, delay:, opacity:)` repeats the content of a view, each copy moved, turned, scaled and faded from the previous one around the middle of the view. `delay` shows the keyframes, transitions, spinners and shimmers of a copy that much later. An untrusted document gets at most 64 copies and any other document 1000.

Empty ranges draw nothing. Bounds that are not whole numbers or lie outside ±1,048,576 are ignored, and so is the range of a text with span backgrounds, spoilers, images or quotes.

## Legacy strikethrough

`.strikeStyle("legacy")` draws the strikethrough of a text as a line of one point in the color of each run, half a cap height above the baseline and rounded outwards to whole points, by the rule LoomUI uses. In a shortened line it stops at the visible text and leaves out the ellipsis.

## Transitions

`.transition(...)` plays `fade`, `grow` and `shrink` with the timing of LoomUI, also with Reduce Motion. A removed view is drawn in its old place until its exit ends, without taking input or space in the layout.

Not played: the spring, bounce, soft, pop and slide kinds, the `spring` curve, offsets, `blur`, `below`, views with `matchedGeometry` and views in lazy lists. They appear and go at once. An animated update doesn't fade views without a transition.

## Telegram screens

`fixtures` has the screens and mock data. The prelude, contracts, icons, theme and strings are private, so they are not in this repository and public packages don't have them. Make them from a Telegram for macOS checkout:

```sh
python3 sync-fixtures.py <telegram checkout>
```

This fills `assets`. With Telegram's `TelegramLibraries.json` beside the prelude, a `TextField` without a background has no plate, like in Telegram (`nativeControls`). To see the Telegram screens in a downloaded package, copy `assets` next to the program.

## Backdrops

`.backdrop(blur:, saturation:, brightness:)`, the materials and `variableBlur` blur what is drawn below the view. `window`, `hudWindow`, `titlebar`, `popover` and `light` use the values in the `effect-metrics` topic. The tones of `dark`, `ultraDark`, `menu` and `selection` come from the system on macOS, so here they are approximate. `variableBlur` fades between the blurred and the sharp picture. `behindWindow` blurs within the window, and `followsWindow` has no inactive look. A turned view, and any view on a renderer without effects, gets a panel instead, or nothing with `variableBlur`.

## Media

When `Screen.draw` handles a span's image or emoji, `canvas.inlineInk` gives the colour of that run, including its link or inherited text colour. Ordinary pictures get `nil`. A host can pass the colour as the `tint` of `canvas.image` for a template and keep the original colours of other pictures. The canvas already applies opacity and spoiler reveal.

`--media media.json` maps the names of `Media` to files. A name with [playback flags](../../Sources/LoomCompiler/Docs/hosting.md#runtime-media-data), such as `Media("lottie:duck:once")`, uses the file of `lottie:duck`. The flags pick what plays: `paused`, `still`, `once`, `manual`, `from=N`, `to=N`, `play=<token>` and `at=N`. The element's `onChange` gets the `load`, `frame`, `loop` and `end` events. A name without flags loops. In a window that is not active everything stands still and goes on at the same frame later.

## Effects and flights

`effects.play` and `effects.fly` draw a picture above the document, by the rules in [overlays](../../Sources/LoomCompiler/Docs/overlays.md#one-shot-effects-and-flights). The name is looked up like the name of an `Image`: in `--media`, then in `--icons`. An animated picture starts at its first frame and `effects.play` ends with its last one. A name without a picture draws nothing, and `then:` still runs.

## Blending

`.blend(...)` mixes a view with what is drawn below it. A box with a color or a linear gradient of up to 16 stops is mixed directly. A view with text, a picture, a path or children is mixed as one picture. The colors are those of Core Animation, and of Core Image for the names without `BlendMode`. Radial and conic gradients of a box are drawn as usual. If a view contains glass, a backdrop or another blend, only its fill is mixed. A turned view, and any view on a renderer without effects, isn't mixed. `destinationOut`, `sourceOut` and `copy` cut into the group they are drawn in, as in LoomUI.

## Build

```sh
./package.sh
```

The result is `dist/LoomDesktop`, with a `.tar.gz` beside it on macOS and Linux. It needs Rust, Swift 6.2, Python 3 and, on macOS, Xcode's Metal toolchain. `LOOM_HOST_CAPTURE=0` leaves out `--shot`.

The Rust crates are optimized together (thin LTO). After a change in Rust that takes about a minute more, and `CARGO_PROFILE_RELEASE_LTO=false ./package.sh` leaves it out. On Linux with glibc 2.36 or newer the program has packed relocations and needs at least that glibc to run.

## Check

On Linux and Windows, a capture-enabled build can run [document tests](../../Sources/LoomCompiler/Docs/testing.md) without a window. Pass a screen, its test file or a directory. Each test starts with fresh state, a virtual clock and its own screen. The runner reports failures by file, line and test name. A failed test or an empty selection sets exit status 1.

```sh
./LoomDesktop --test ../../Sources/LoomCompiler/Docs/recipes/chat.recipe.test.loom --filter "opens at the bottom"
./LoomDesktop --test my.loom --scenario offline --prelude prelude.loom
```

Keep each screen’s `name.mock.json` or `name.mock.loom` and any `name.libraries.json` beside `name.loom`, including in subdirectories. The runner uses the desktop renderer’s measurements. Use `--fixture` and `--element` with `--shot` separately from `--test`.

`--shot` draws without a window and saves a PNG. The steps before it go through GPUI's event dispatch in order:

```sh
./LoomDesktop demo/welcome.loom --click 60,220 --click 200,220 --type Loom --scroll 200,500,0,-200 --shot out.png
```

`--tap id` clicks the middle of the visible part of the element with this id. If the element is hidden, clipped, outside the window or doesn't respond to taps, LoomDesktop says why and exits with an error, like `tap("id")` in a document test.

`--element id` cuts the picture of `--shot` to the visible part of one element, as it looks after the last step. If it can't be seen, LoomDesktop says why, saves nothing and exits with an error.

`--tree out.json` also saves what the screen consists of after the last step: a list with the kind, id, text, frame, clipping, colors and layout of every element, by the rules of LoomUI's inspector. Hidden elements are in it, and the text of secure fields is not. It needs `--shot`.

`--mouse-down x,y`, `--mouse-drag x,y` and `--mouse-up x,y` hold the button across steps, so a picture can be taken with a control held.

`--key name` presses a key by the names that `key("…")` has in [document tests](../../Sources/LoomCompiler/Docs/testing.md), such as `return`, `shift+left` or `cmd+a`. So `delete` removes the character before the caret and `forwardDelete` the one after it. GPUI's own keystrokes, such as `backspace` and `ctrl-c`, work too. `menu` is the Menu key: it opens the menu of the focused view or field, and so does `shift-f10` on Linux and Windows.

`--preedit text[@start,end]` sets marked text the way an input method does and `--commit text` commits it. A trailing `@start,end` with two numbers sets the selection in UTF-16 units. Other `@` characters stay in the marked text.

A step that starts an `.animation` is drawn at its first frame. `--wait 0.1` after it shows the view on its way, and a longer wait shows where it ends.

`--drop x,y,path[,path]` drags files over a point and drops them, `--drag` leaves without dropping. The view under the pointer gets them through `onDropHover` and `onDrop`:

```sh
python3 Tests/drop/check.py dist/LoomDesktop
```

`--select x,y,x,y,clicks` presses at the first point, drags to the second and releases. `clicks` is 1, 2 for words or 3 for paragraphs. With `--verbose` every copied text is printed:

```sh
python3 Tests/selection/check.py dist/LoomDesktop
```

`--swipe x,y,dx` moves two fingers sideways on a trackpad over the point and lifts them, so a row with `.reveal` opens or runs its option. `--scroll` alone leaves the fingers down.

`--bench` plays one scene of [LoomLayoutBench](../../Benchmarks/LoomLayoutBench/README.md) in a window and saves the time of every frame, the processor time and the peak memory. The [perf arena](../../tools/arena/README.md) uses it on Linux and Windows:

```sh
./LoomDesktop --bench chat-fling-live --frames 240 --json out.json
```

On Linux, check that the grid paints a resized photo. The command exits with status 0 at the first image paint or 1 if the scene finishes without one. Run it from the packaged directory. Leave out the debugger for timing.

```sh
xvfb-run -a -s '-screen 0 1920x1440x24' gdb -nx -batch \
    -ex 'set breakpoint pending on' -ex 'set $_hit_bpnum = 0' -ex 'break loom_image_paint' \
    -ex run -ex 'quit $_hit_bpnum != 1' --args ./LoomDesktop --bench media-grid-fling --frames 12 --json /dev/null
```

Surface lifetime is covered without a desktop session. Resize updates the surface and keeps coverage. A minimized window skips redraws until it is restored at the same size. Losing the surface, closing, and opening again resets text and image counts, and the last close leaves zero live surfaces:

```sh
cargo test --manifest-path ../gpui/Cargo.toml --features capture --locked
cargo test --manifest-path Tests/lifecycle/Cargo.toml
swift test --filter SurfaceLifecycleTests
swift test --filter LoomDesktopTests
```

`swift test` needs `libloom_gpui` on the library search path, built with the capture feature.

`Tests/parity/check.py` draws every screen fixture of a Telegram checkout with Core Animation and with GPUI, day and night, and compares the pictures. A picture matches when at most 2% of its pixels differ by more than 40 in a channel. Core Animation's pictures are kept and drawn again when their screens or the command line tool change. `--glass metal` compares the glass that GPUI draws with LoomUI's Metal glass, and `--sheets` saves both pictures with their difference:

```sh
python3 -B Tests/parity/check.py ../telegram-macos --cli loomc-telegram --desktop dist/LoomDesktop --work out/parity --glass metal --sheets
```

`--fixture` draws a mock the way `loom shot` does: at the state the mock leaves, with animations at rest and the same stand-ins for missing pictures.

## Input methods

Text fields take composition from the system: `zwp_text_input_v3` on Wayland, IMM32 on Windows, NSTextInputClient on macOS. Every offset that crosses `loom_host.h` counts UTF-16 units and never splits a character's surrogates. Each focus starts a new session number and edits from an older session are dropped. Blur keeps the marked text, Escape removes it, and one composition is one undo step. A secure field turns the input method off and never passes its text to the system.

`KeyEntry` draws nothing. The document applies each edit record and draws the text, caret and selection. The input method is off for it, its text goes neither to the system nor to the `--verbose` field and copy lines, and it keeps the keyboard while disabled or busy.

`Tests/ime` replays one scenario through a real input method and compares the results:

```sh
python3 Tests/ime/check.py replay dist/LoomDesktop
python3 Tests/ime/linux.py dist/LoomDesktop 1.5 out/linux
powershell -ExecutionPolicy Bypass -File Tests\ime\windows.ps1 -App dist\LoomDesktop -Out out\windows -Dpi 144
python3 Tests/ime/check.py compare out/linux/trace.log out/windows/trace.log
python3 Tests/ime/check.py caret out/linux/trace.log out/linux/caret.png 1.5 caret
```

The first line needs no window or input method. The Linux run starts its own headless sway with fcitx5 and mozc, so install `sway grim fcitx5 fcitx5-mozc fonts-noto-cjk`. The Windows run needs the Japanese language with MS-IME and an unlocked desktop at the given DPI. It sends real keys and clicks, so leave the desktop alone until it ends. Both write a trace, screenshots and the peak memory. `caret` fails when the rectangle given to the system is more than one logical pixel from the painted caret.

## Screen readers

While assistive technology is connected, every frame describes the screen to it: roles, labels, values and actions, by the rules in [accessibility](../../Sources/LoomCompiler/Docs/accessibility.md). Without it the tree is not built. The text of a secure field is never described.

The Linux check reads and operates a screen through AT-SPI in its own headless sway. Install `sway at-spi2-core gir1.2-atspi-2.0 python3-gi`:

```sh
python3 Tests/access/linux.py dist/LoomDesktop
```

The Windows check does the same through UI Automation. It needs an unlocked desktop and opens a window for a few seconds, but sends no keys or clicks. On Windows 11 24H2 or later it also fails when a console opens with the window:

```sh
powershell -ExecutionPolicy Bypass -File Tests\access\windows.ps1 -App dist\LoomDesktop
```

## Windows clipboard

With the portable PlatformServices package beside Loom in a Telegram checkout, LoomDesktop installs the Windows general pasteboard at startup. For separate checkouts set `LOOM_PLATFORM_SERVICES` to the absolute path of that package. The package must build on Windows. The standalone demo without this dependency retains GPUI's text clipboard. The provider delegates named boards and other services to the installed platform.

Windows publishes Unicode text, UniformResourceLocatorW with a plain text fallback, ordered wide CF_HDROP paths and the registered PNG format. The limits are 4 MiB each for text and file lists, 4,096 paths, 128 KiB for URLs and 16 MiB for PNG. Readers choose the first usable type in their own preference order. A sequence change invalidates an in-progress read or incremental write. Each copy starts a new offer. Use `setData(_:forType: .png)` for encoded bytes. The host cannot render clipboard images without an isolated decoder.

Run `swift test` here with the desktop GPUI library on the library search path. On Windows put its directory on PATH as well. The default tests use a fake owner. Set `LOOM_CLIPBOARD_SMOKE=1` for native round trips, fixture comparison and the handle check. Set `LOOM_CLIPBOARD_INTEROP=1` in an unlocked, disposable Windows desktop to also exercise Notepad and Explorer. These tests replace the clipboard and the interactive test sends keyboard input. Keep the desktop idle until it finishes.

## Windows parser helpers

LoomDesktop installs the sandboxed process backend of the PlatformIsolation package, which must be next to PlatformServices, as `Platform.current.isolatedService`. It starts `<helper>.exe` from the program's folder in an AppContainer without capabilities. The container must be able to read that folder. Program Files allows it, any other place needs `icacls <folder> /grant *S-1-15-2-1:(OI)(CI)(RX)`. A helper that is missing, unreadable or can't be confined answers `.unavailable`, and nothing is parsed in the program instead. No parser helper is built for Windows yet.

## Protected content

A view with `.preventsCapture()` keeps the window out of screenshots, recordings and screen sharing on Windows while any part of the view is on screen. Windows can only exclude a whole window. Versions before Windows 10 2004 show it as a black window in captures instead. The window is captured again 250 ms after the last protected view has left the screen, so no capture catches a frame that still shows it. X11 and Wayland have no request for this, and `--shot` draws protected views like any other.

`Platform.current.captureProtection` leaves one window of the program out of captures in the same way, given its handle. It stays out when a protected view leaves the screen. Call it on the main thread. A window of another program or thread is refused. Turn the protection off when the window closes, because Windows may give its handle to a new one.

## Windows displays

LoomDesktop also installs the Windows monitors as `Platform.current.screens`. The Rust host lists them in physical pixels with their work area, DPI and refresh rate, and `WindowsDisplayLayout` maps them to logical screens. `main` is the screen under the foreground window, or the primary one without such a window. The process must be DPI aware for physical values, which the LoomDesktop manifest declares.

`observeParameters` reports monitors that are connected, disconnected, moved, resized or change their refresh rate. A burst of changes is reported once, after 100 ms without a new one, and only if the screens differ. A change of the work area alone, such as a moved taskbar, is not reported. `--verbose` prints the screens at startup and after each change.

`windowInfo(number:)` describes a window of any program by its handle: the process, its name, the title and the visible frame in the coordinates of these screens. Hidden and minimized windows and those on another virtual desktop have no description. Neither do Start and Search. The window of a Store app belongs to the Application Frame Host, so that is its process, and its name is the title. A program that hangs is not waited for. If Windows doesn't let LoomDesktop open the process, the name is missing.

## Windows file panels

LoomDesktop installs the native open and save dialogs as `Platform.current.filePanels`. Each dialog runs on its own thread, so the window keeps drawing, and the result arrives on the main thread. A sheet is modal if its window is a `WindowsParentWindow`, and fails if that window is gone or belongs to another process. Other dialogs have no owner and leave the window usable. `cancel()` also closes a question on top of the dialog, such as the one about replacing a file. A `%` in the suggested name becomes `_`, because Windows expands variables such as `%TEMP%` there.

Set `LOOM_DIALOG_SMOKE=1` to run `FileDialogTests` against real dialogs. They open and close by themselves on an unlocked desktop, so leave it alone until the tests finish.

## Windows share window

`Platform.current.sharing` opens the share window of Windows over the program's window with the text, the first web link and the files. Other links are added to the text. The title is the name of the first file, the first line of the text or the link. The window has to be in front, because Windows ignores the request otherwise. The completion gets true when the chosen app reports that it is done, and false when the share window or the program's window closes after Windows has taken the content, when another share starts, or when a file can't be read. A share that starts while Windows is still opening the previous one gets false at once.

`LOOM_SHARE_SMOKE=1` lets `ShareTests` open the share window four times and close it again on an unlocked desktop. Nothing is shared.

## Windows media keys

LoomDesktop installs the system media transport controls as `Platform.current.mediaControls`. The media panel shows the published track, and media keys, panel buttons and seeking arrive on the main thread. The Rust host opens the controls on its own thread with the first track, so that track appears a moment later. There is no artwork. If Windows can't open the controls, the panel stays empty until the next start.

`cargo test --manifest-path ../gpui/Cargo.toml --features capture --locked transport -- --ignored` reads the panel back from Windows and presses its buttons. `LOOM_MEDIA_SMOKE=1` lets `MediaControlsTests` press real media keys, so stop other players first.

## Windows keyboard languages

`Platform.current.input.keyboardLanguages` lists the languages of the installed keyboard layouts, and `keyboardLanguage` is the one of the active layout. They are read at startup and when the layout of the window changes, and `keyboardSelectionDidChange` is posted on the main thread. A layout added in the settings appears with the next change. `--verbose` prints the languages at startup and after each change.

`LOOM_KEYBOARD_SMOKE=1` lets `KeyboardTests` open a window and switch it to the Russian layout, which is unloaded at the end unless it was installed before.

## Idle time

LoomDesktop answers `Platform.current.input.idleTime` on Linux and Windows. The Rust host asks Mutter's `IdleMonitor` or the X11 screen saver extension on Linux and `GetLastInputInfo` on Windows, and `LinuxIdleTime` and `WindowsIdleTime` turn the readings into seconds. A Wayland session never uses the X11 reading. Without an answer from the system, the time since the last key, click, scroll or pointer move in the window is used.

`LOOM_IDLE_SMOKE` turns on the native test on Windows. It moves the pointer.

## Windows network state

LoomDesktop reports the connection that Windows uses for the internet as `Platform.current.network`: whether there is one, and whether it is metered, which includes roaming and going over the data limit. In a window, `--verbose` prints the state at startup and after each change, for example after turning on "Metered connection" in the Windows settings.

## Windows appearance

`Platform.current.application` reports the light or dark mode for apps and the accent color of Windows. `Platform.current.accessibility` reports reduced motion when "Animation effects" is off, and reduced transparency when "Transparency effects" is off. The Rust host reads them from `UISettings`, and a change in the Windows settings arrives on the main thread. If Windows doesn't answer, the appearance is light, without an accent color or reduced effects. Screen readers are not reported yet.

An open window switches between the `Day` and `Night` themes with the system, and `motion.reduced()`, `env.reduceMotion` and `env.reduceTransparency` follow it. While the system reduces transparency, glass is drawn as the flat panel. A theme from `--theme`, `desktop.json` or the mock data stays, and so does `Day` from a theme file without `Night`. `--shot` and `--bench` don't follow the system. `--verbose` prints the settings at startup and after each change.

## Windows tray icon

With PlatformServices, `Platform.current.application.makeStatusItem()` on Windows returns the portable `WindowsStatusItem` over a native transport. The Rust host owns a hidden window on its own thread and registers the icon with `Shell_NotifyIcon` using `NOTIFYICON_VERSION_4`. The appearance and the accent color come from the [Windows settings](#windows-appearance).

The icon name is the path of a `.png` or `.ico` file, absolute or relative to the program's folder. It is at most 4 MiB and 1024 pixels on a side, and is scaled to the small icon size of the window's DPI. A name that is missing or unreadable shows the application icon. The tooltip stops at 127 UTF-16 units. Menus keep checked, disabled, separator and nested items, `&` in a title is shown literally, and icon ids go up to 65535.

A click and the Enter or Space key activate the icon, the middle button is the secondary action, and the right button or the menu key opens the menu at the icon. The host looks for the taskbar once a second. When Explorer restarts, the status item reports the shell lost and then registers the icon again. When the shell is missing at the start, the icon is added as soon as it appears. Callbacks run on the main thread. Icons are removed when the application quits.

`LOOM_TRAY_SMOKE=1` makes `swift test --filter TrayTests` show an icon in the notification area of the current desktop for a few seconds, press it, choose a menu item, change the icon and remove it.

## Windows application window

`WindowsPlatform.run` runs the window inside `WindowsApplication`, so `Platform.current.application` on Windows knows whether the app is active, hidden or on screen and posts its events. `keyWindow` is the window while it is in front. `windowState` and `observeWindow` report when it gets or loses the focus, is minimized or restored, gets another scale or closes. The Rust host hands over the handle of the window, and `WindowsWindowWatch` follows its messages. The host also reports when the window goes to another virtual desktop or comes back. The watch doesn't look at windows of other programs, so a window that they cover still counts as visible. `willTerminate` is also posted when the user signs out or shuts down Windows.

`hide` minimizes the window, and `isHidden` is true until it is restored. A window that the user minimized is not hidden. `activate` restores the window and brings it to the front, or the dialog that is open on it. If Windows doesn't allow that, because another program is in use, it flashes the taskbar button instead. File panels and the share window accept `keyWindow` as their window.

## Windows taskbar button

`Platform.current.application.dockBadgeLabel` shows an unread count on the taskbar button of every window. The number is drawn for the DPI of the window, counts above 99 become `99+`, and a label that is not a number shows nothing. It is set again when Explorer restarts or a window opens. `WindowsPlatform.describeUnread` makes the description for screen readers. `requestUserAttention` flashes the button three times, or until the window is in front when the request is critical, and does nothing while the app is in front.

## Windows sounds

`Platform.current.sounds` plays files, data and the sounds in `Windows\Media` by name through `MediaPlayer`, each up to 16 MiB. A sound plays to its end even if the caller releases it. Windows has no decoder for `.caf`, so those stay silent. The Mac name `Glass` maps to the default Windows notification sound. `isAudible` is false when there is no output device, when it is muted or when its volume is zero, and Windows has one such device for both kinds of output.

`cargo test --features capture -- --ignored a_sound_ends` in `Devkit/gpui` plays a silent sound on the default audio device.

## Windows battery, memory and display

With PlatformServices, `Platform.current.power` reports the battery level and `Platform.current.memoryPressure` a shortage of memory, so the app can empty its caches. Windows tells the host when the level or the power source changes and when physical memory is low. The memory that Windows can still commit is also read every 10 seconds. The first subscriber starts a watch, and cancelling the last subscription stops it. A window with `--verbose` prints the level at startup and when it changes, or `battery: absent` when there is no battery.

`Platform.current.application.keepDisplayAwake(reason:)` keeps the computer and the display on until it is cancelled, through `WindowsDisplayAwake.system` of PlatformServices. Closing the lid or choosing Sleep still puts the computer to sleep. `powercfg /requests` lists the program for an administrator.

## Linux battery level

With PlatformServices, `Platform.current.power` follows UPower's display device on the system bus. The first subscriber starts the watch. Cancelling the last subscription stops it. A window with `--verbose` prints the level at startup and when it changes, or `battery: absent` when there is no battery. If UPower is missing or restarts, subscribers wait for the next valid reading. If the system bus is unavailable, the host retries in the background with a delay that doubles from 250 ms to a maximum of 30 seconds.

Run `/usr/bin/python3 Tests/power/linux.py swift test --filter PowerTests` in this folder for a private bus and a simulated UPower service. It needs `dbus-run-session`, `gdbus`, `python3-dbus` and `python3-gi`. Set `LOOM_PLATFORM_SERVICES` to the package path for a separate checkout and `LOOM_HOST_LIBRARY` to the folder containing `libloom_gpui.so` if built outside `../gpui/target/release`.

## Linux sounds

`Platform.current.sounds` plays files, data and named sounds through the default output device, each up to 16 MiB and three minutes. The host reads plain WAV itself and needs `ffmpeg` for Ogg, Opus, MP3, AAC, FLAC, CAF and AIFF. Up to 32 sounds play at once, and a sound plays to its end even if the caller releases it. Names and the beep come from the `freedesktop` sound theme in the XDG data folders, other themes are not read. Without the theme the beep is silent. The Mac name `Glass` maps to `complete`. `isAudible` is false when there is no output device. A muted device counts as audible.

`LOOM_SOUND_SMOKE=1` makes `swift test --filter SoundTests` play the beep and `Glass` on the default audio device. It needs `ffmpeg` and the theme.

## Windows links, files and sleep

`Platform.current.workspace` opens links and files with the program Windows has for them, shows files in Explorer and names the default browser. Links open only for `http`, `https`, `mailto` and `tel`. If no app is set for a link, Windows asks for one. A file that Windows can't open or that lies on a network share returns false. After a second without an answer from Windows the call returns true. `recycle` only moves files to the Recycle Bin. A file that is too big for it or lies on a network drive stays where it is and the call reports an error, while the other files of the same call still move. `willSleep` and `didWake` come from the power events of Windows. `willSleep` may arrive only after the computer is back on, but always before `didWake`. Locking the session and turning the display off are not reported.

`frontmostApplication` and `runningApplication(processIdentifier:)` find the program in front and a program by its process ID, with the name from its version information. `activate()` restores a minimized window and brings it to the front. Windows allows that only while LoomDesktop is in front itself. A program that has ended stays ended, even if its ID is used again. `bundleIdentifier` is the app user model ID of a packaged program or of the window in front. Other programs have none.

`LOOM_PROGRAMS_SMOKE=1` lets `ProcessTests` open the Windows settings on an unlocked desktop and read their window and app user model ID.

## Windows file icons and thumbnails

`Platform.current.workspace.thumbnail` returns the picture in the thumbnail cache of Windows, or lets Windows make one of a photo, a video or a document. A cached picture that is smaller than asked is made again, unless the file is still in the cloud. Two threads take the requests from one queue, and at most 256 wait. A file whose picture takes more than 10 seconds gets none and no longer holds up the others. Shortcuts and files on network drives have no thumbnail.

`workspace.iconImage` takes icons of 48 and 256 pixels from the image lists of Windows instead of stretching the one of 32 pixels. A program that has only small icons gets the 48 pixel one instead of 256.

## Windows secrets

`Platform.current.secrets` keeps each secret in a file of its own under `%LOCALAPPDATA%\<app>\Secrets`, where `<app>` is the ID given to `WindowsPlatform.install(app:name:)`. Windows encrypts it for the signed-in user through `DataProtectionProvider`. A file copied to another user or renamed to another service or account doesn't open. The names of services and accounts are not encrypted.

## Windows location, camera and microphone

`Platform.current.location` finds one place through `Geolocator`. A request asks Windows for access first, and cancelling it stops the search. An altitude, heading or speed that Windows doesn't know is left out. `Platform.current.capturePermissions` reads and asks for access to the camera and the microphone through `AppCapability`. When this Windows can't answer, the access counts as granted, as `WindowsCapturePermissions` decides. LoomDesktop doesn't open the camera itself.

## Windows notifications

LoomDesktop installs `WindowsNotificationCenter` as `Platform.current.notifications`. The Rust host shows, lists and removes toasts through WinRT. `WindowsPlatform.install(app:name:)` writes the app ID and its display name to `HKCU\Software\Classes\AppUserModelId`, so a program without an installer can show toasts under its own name. Clicks, buttons and replies arrive on the main thread while the program runs, from the popup and from the notification center. Windows hides a popup that is replaced on screen and does not show an unchanged toast again, so the host removes the old toast before it shows the new one.

Set `LOOM_NOTIFICATION_SMOKE=1` to run `NotificationTests` against real toasts on an unlocked Windows 11 desktop. The test posts them and answers through UI Automation, without keys or the mouse. It also opens the notification center, so leave the desktop alone until it finishes. `LOOM_NOTIFICATION_SHOT` names a PNG file for a picture of the first toast.

## Linux file panels and notifications

With the same PlatformServices package, LoomDesktop on Linux installs file panels backed by the FileChooser portal. The Rust host owns the D-Bus connection and checks every reply: the sender must own the portal's name, and a selection holds at most 4,096 `file://` URIs of up to 32 KiB each. Swift receives only the result. Without a session bus the installed panels stay in place.

System dialogs that don't name a window belong to the app window: file panels, opening links and files, location, shortcuts, keeping the display awake and previews. The host gets the name of the window when it opens, `x11:` with its number on X11 and `wayland:` with a handle from xdg-foreign on Wayland. A compositor without xdg-foreign shows them as separate windows.

`swift test --filter LinuxPortalTests` skips the native test by default. In a disposable X session with a portal, set `LOOM_PORTAL_SMOKE` to a program that operates the dialog. It receives the step name and the folder.

`Platform.current.application.keepDisplayAwake` asks the Inhibit portal to keep the session from going idle and closes that request when it is cancelled. If the portal restarts, the request is sent again.

Notifications go through `org.freedesktop.Notifications` in the same way. The host accepts signals only from the owner of that name, with at most 64 KiB of text each. `LOOM_NOTIFICATION_SMOKE` names a program that clicks, counts and replies to alerts for the native test.

Each alert names the desktop file of the app in the `desktop-entry` hint. After a click the server may send an `ActivationToken` first. On X11 the host keeps the time of the click from it for 5 seconds, and the next `activate()` hands it to the window manager. Without that time KWin leaves the window behind the others and only marks it in the taskbar. On Wayland the token isn't used yet.

## GNOME Shell search

Ordinary LoomDesktop windows leave search off. An application that wants to share results with GNOME Shell can opt in at startup with a dedicated D-Bus name and object path.

```swift
LinuxPlatform.install(searchProvider: (busName: "org.example.Contacts.Search", objectPath: "/org/example/Contacts/Search"))
let index = Platform.current.searchIndex
let publisher = PlatformSearchPublisher(index: index)
```

Keep the publisher, call `hide` with the current set of hidden IDs (even when empty) and feed entries with `show`. Set `index.onRequest` to handle opening a result and launching a search on the main queue. The two activation methods accept the Shell timestamp, but `PlatformSearchRequest` has no timestamp field. The host does not raise a window itself.

The package supplies its own desktop file and a matching [search provider](https://developer.gnome.org/documentation/tutorials/search-provider.html) in `$datadir/gnome-shell/search-providers/org.example.Contacts.ini`.

```ini
[Shell Search Provider]
DesktopId=org.example.Contacts.desktop
BusName=org.example.Contacts.Search
ObjectPath=/org/example/Contacts/Search
Version=2
```

Registration runs off the main thread. A missing bus or an occupied name leaves the index local. LoomDesktop installs no files and supplies no D-Bus activation service, so the app must be running. Calling `LinuxPlatform.install()` again withdraws the provider.

The host checks the current owner of `org.gnome.Shell` on every call. Only enable this on a trusted session bus. Ownership of a bus name does not verify the executable. Search accepts up to 32 terms totaling 1,024 UTF-8 bytes and 100 identifiers of up to 1,024 bytes each. Each result can include a name and description of up to 4,096 Unicode scalars each and a 64 × 64 RGBA thumbnail. The host keeps no copy of previous results.

Run the round trip with synthetic entries on a private bus using `dbus-run-session` and `python3-dbus`.

```sh
python3 -B Tests/search/check.py swift test --filter SearchTests
```

## Linux media controls

LoomDesktop also shows the current track to the desktop and receives media keys over MPRIS. The Rust host owns the bus name `org.mpris.MediaPlayer2.telegram.instance<pid>` while something is playing or paused, and `MprisMediaControls` decides which commands reach the player.

## Linux location

`Platform.current.location` uses the Location portal over the connection of the file panels. A request opens a session, waits for permission, takes the first place and closes the session. The host drops a place whose latitude, longitude or accuracy is missing, not finite or out of range. An altitude, speed, heading or time that is unknown or broken is left out.

## Linux camera

`Platform.current.capturePermissions` asks for the camera through the Camera portal over the file panel connection. A session from `Platform.current.makeCameraSession(uniqueID:)` waits for permission before resolving the selected camera. A denial or a failed portal request stops the session. Desktop apps on Linux need no permission for the microphone.

`package.sh` enables the PipeWire reader when pkg-config finds PipeWire 1.0 or later. On Ubuntu 24.04 install `libpipewire-0.3-dev` and `libclang-dev`. For a manual Cargo build add `pipewire-camera` to the host features. The host opens the portal's remote on the connection that requested access and selects the video source whose V4L2 path matches the device. It accepts mapped I420, NV12 and YUY2 buffers. A build without PipeWire or a host without a portal can read V4L2 directly only after the installed permission service grants access.

## Windows camera

The desktop platform lists cameras through `WindowsCaptureDevices`. On start, a camera session resolves the selection to its original device link and opens a shared, video-only MediaCapture reader. The UI thread starts initialization. A worker waits for the result and reads CPU NV12 frames. Both desktop hosts deliver I420 planes, colour information, rotation and a monotonic timestamp to the session. Stopping a session drops its subscription even when called inside a frame callback.

## Linux application window

`LinuxPlatform.run` runs the window inside `LinuxApplication`, so `Platform.current.application` on Linux knows whether the app is active, hidden or on screen and posts its events. `activate`, `hide`, `terminate` and `requestUserAttention` reach the window also while it is minimized and draws no frames.

`isHidden` is true when the app hid itself and the desktop confirmed it. A window that is covered, on another workspace or minimized by the user is not visible, but not hidden. The X server or the compositor reports this. Wayland compositors without the `suspended` state never do.

`hide` minimizes the window, which a tiling compositor can ignore. `activate` asks the desktop for focus. On Wayland without a recent click in the app, the desktop can mark the window as asking for attention instead. Both kinds of attention requests look the same.

`LOOM_WINDOW_SMOKE` names a program for the native test, which hides, covers and raises a real window. The program covers the window with another one at the step `cover` and checks that the window asks for attention at `attention` and no longer does at `calm`.

## Linux memory

`Platform.current.memoryPressure` reports a shortage of memory, so the app can empty its caches. The warnings come from the MemoryMonitor portal over the connection of the file panels, and `LinuxMemoryPressure` also reads the kernel's stall times every 10 seconds, so it works without a portal too. An observer on the main queue wakes the window. `LOOM_MEMORY_SMOKE=1` runs the native test, which waits 30 seconds for a warning of level 255.

## Linux appearance

`Platform.current.application` reports the color scheme and the accent color of the desktop, and `Platform.current.accessibility` reports reduced motion. They come from the `org.freedesktop.appearance` settings of the portal, over the connection of the file panels. The host reads them at startup, after each change that the portal's owner reports and when the portal starts again. A setting that is missing, unknown or out of range counts as no preference: light, no accent color, normal motion. While the portal is away the last values stay.

An open window follows them as described for [Windows](#windows-appearance), and `--verbose` prints them at startup and after each change. If the first read has to start the portal, the window can open light and change when the portal answers.

`LOOM_APPEARANCE_SMOKE` names a program that serves the settings on a disposable session bus for the native test. It receives the step name.

## Linux global shortcuts

`HostPortalBus.makeGlobalShortcuts` returns `PortalGlobalShortcuts`, which binds one shortcut that works while another app has focus, through the GlobalShortcuts portal and over the connection of the file panels. Most desktops ask the user first and may bind another key than the preferred one, or none yet. Portals since 1.21 refuse an app without an app ID, such as one started from a terminal outside Flatpak. The host takes presses, releases and changed triggers only from the portal's owner. A list holds at most 64 shortcuts, and a broken list counts as no answer. When the portal goes away, a held shortcut is released. No screen uses it yet: the call screen has to pass the sleep and lock events of the session.

`LOOM_SHORTCUT_SMOKE` names a program that plays the portal on a disposable session bus for the native test. It receives the step name.

## Linux tray icon

`Platform.current.application.makeStatusItem()` returns a StatusNotifierItem with a `com.canonical.dbusmenu` menu. The Rust host owns its bus name and registers it whenever a panel appears, so the icon returns after the panel restarts.

## Linux launcher count

`Platform.current.application.dockBadgeLabel` sends an unread count to the launcher with `com.canonical.Unity.LauncherEntry`, which Ubuntu Dock, Dash to Dock and KDE Plasma read. A label that is not a number hides the count, and the count is sent again when the launcher restarts. The launcher finds the app by its desktop file: the one of the Flatpak, the one the process was started from, or `telegram.desktop`. The window has the same name as its `WM_CLASS` or `app_id`, so its icon and the count belong together.

`LOOM_LAUNCHER_SMOKE=1` makes `swift test --filter LauncherTests` send a few counts on the session bus.

## Linux file icons, thumbnails and previews

`Platform.current.workspace.iconImage` finds the type of a file by its name in the shared MIME database and draws the icon of the user's theme. The name of the theme comes from the Settings portal, once per launch. Parents of the theme follow, then Adwaita, breeze and hicolor. PNG and SVG icons are read, XPM icons are not, and an SVG icon can't load other files.

`workspace.thumbnail` reads the pictures in `$XDG_CACHE_HOME/thumbnails` and asks `org.freedesktop.thumbnails.Thumbnailer1`, such as Tumbler, for a missing one. The Rust host decodes files of up to 8 MiB and 1024 pixels in this process, because there is no parser helper for Linux yet. Both need the connection of the file panels.

`filePreviews` opens a file in the previewer of the file manager, `org.gnome.NautilusPreviewer`, which is Sushi on GNOME. The preview ends when its window closes. Without a previewer the file manager shows the file.

The check runs icons, thumbnails and previews in a mock session on its own bus. It needs `dbus-run-session`, `python3-dbus` and `python3-gi`:

```sh
python3 -B Tests/files/check.py swift test --filter FilesTests
```

## Linux keyboard languages

`Platform.current.input.keyboardLanguages` lists the languages of the keyboard layouts, and `keyboardLanguage` is the one of the active layout. The Rust host reads the names of the layouts from the keymap of the Wayland seat or from XKB on X11, finds them in the installed `evdev.xml`, and `LinuxKeyboardLanguages` maps them to languages. `keyboardSelectionDidChange` is posted when the layout or the list changes. A layout that is not in `evdev.xml` has no language. Input methods such as IBus are not read. `--verbose` prints the languages at startup and after each change.

## Linux programs

`Platform.current.workspace.runningApplication` reads the name, the desktop file and the state of a program from `/proc`. In an X11 session `frontmostApplication` is the program that owns the active window, and `activate()` asks the window manager to bring its topmost window forward. A Wayland session does not tell a program about the others, so there `frontmostApplication` is nil and nothing can be activated. The same goes for the Flatpak, which has its own process numbers. The lookup needs the connection of the file panels.

For the native test, set `LOOM_PROGRAMS_SMOKE` to the process number of a program with a window behind the active one.

## Linux clipboard

`Platform.current.pasteboard` on Linux shares text, HTML, files, links and pictures with other programs through `DesktopPasteboard`. On Wayland the Rust host uses `ext_data_control_v1` or `wlr_data_control_v1`, so it needs neither focus nor a click. GNOME offers neither, and there the host goes through Xwayland. An X11 session uses the `CLIPBOARD` selection, with `INCR` for large data. Copy and Paste in LoomDesktop take the same way. Without any of these the installed pasteboard stays and GPUI keeps copying text.

An owner that doesn't answer for 2 seconds is given up. What was copied is gone when the program quits, unless the desktop has a clipboard manager. Pasting by middle click still goes through GPUI.

For the native test, set `LOOM_CLIPBOARD_SMOKE` to an empty folder and run a program beside it that waits for the files `1` to `5`. Each names a format. The program reads the clipboard in that format and copies the result back, with `wl-paste` and `wl-copy` or with `xclip`. For `empty` it copies the text `empty`.

## Linux displays

LoomDesktop also installs the monitors of the session as `Platform.current.screens`. The Rust host reads them from `wl_output` and `xdg_output` on Wayland and from RandR 1.5 on X11, and `LinuxDisplayLayout` maps them to screens. A fractional Wayland scale comes from the logical size. X11 has one scale for all monitors, chosen the way GPUI chooses it. Its work areas come from `_GTK_WORKAREAS_D<n>`, or from `_NET_WORKAREA` with a single monitor. Wayland reports no work area and no primary monitor.

`observeParameters` reports a burst of changes once, after 100 ms, and only if the screens differ. `--verbose` prints the screens at startup and after each change. For the native test, set `LOOM_MONITORS_SMOKE` to the expected monitors, such as `DP-1 0,0 2560x1440 @1.5 60`.
