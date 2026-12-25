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

On Linux and Windows `.sound`, `.audio` and `audio.*` play through the default output device: the built-in sounds and the document's own. On Windows they move along when another device becomes the default. A device that stops is opened again, and the sounds go on where they were. A sound on a body of a `Physics` container or on a node of the first `Scene3D` is heard from its place, in 3D by the camera, and a paused world or scene pauses the sound. Sound pauses while another screen is shown. Without a device the screen runs silently and tries again, at first after a second and later every eight seconds. `--shot` and `--bench` make no sound. On macOS LoomDesktop has no sound yet.

`--sounds sounds.json` names the document's own sounds, such as `{"ding":"ding.wav"}` for `audio.play("ding")`. In an app they come from the package, from `LoomAudio.register` or from `LoomAudio.soundLoader`. File paths are relative to the manifest. Without the option LoomDesktop looks for `sounds/sounds.json` beside the screen and in the folders above it, like `media/media.json`. A file found this way may only name files in its folder. If it does more or isn't such a map, stderr says so and it isn't used. `--sounds folder` takes every sound file of a folder under its name with and without the extension, as in a plugin package. The files are decoded by [`LoomAudioPayload.decodeFile`](../../docs/audio.md), without `ffmpeg`, in the background from the start. A sound has one or two channels at 8 to 48 kHz. There can be up to 256 files of up to 32 MiB and ten minutes, and 128 MiB of decoded sound in all, which is almost six minutes of stereo at 48 kHz. A changed file is read again after a restart. A name without a file, and a file that can't be read, is reported once on stderr and stays silent. `builtin:` names always mean the built-in sounds.

## Checking a screen

`./LoomDesktop my.loom --check` runs the screen without a window with generated data and reports rows that jump. See [checking a screen](../../docs/screen-check.md).

## Live reload

On Linux and Windows `--watch` shows an edit as soon as the file is saved:

```sh
./LoomDesktop my.loom --watch --mock my.mock.json --prelude prelude.loom
```

It follows the screen and every card opened over it: their files, modules and SVG files, the prelude with its families, modules and contracts, the theme, strings and mock, and `components.loom` and the own version of the screen in the folder of `--overrides`. An edit is read when the size and date of all these files have stayed the same for one check, 0.15 seconds, so an editor that saves by renaming or in several writes is fine. While one of them is written without a pause, edits of the others wait. A linked file is followed to where it is.

The document is compiled in the background, and the current one works until the new one takes over by the rules of `LoomView.reload`. State slots keep their values, except secret ones, so a new initial value of a known slot shows only after a restart. New slots start with their own, and `appear` handlers run again, so a page that opens a card in `onAppear` opens one more after every save. A list keeps its first visible row, other scroll views with an `id` their offset, and the focused field its focus and selection. Open cards stay. A popover finds its control again by `id`. In an edited mock only the slots whose value was changed are set again.

An edit that doesn't compile is printed as `file:line:column: message` and the current screen goes on working. The next save is tried again, and an error that stays the same is printed once. `desktop.json`, `--icons`, `--media` and `--models` are read once, and a module removed from the prelude's `modules` stays until a restart. `--watch` needs a window, so it can't be combined with `--shot` or `--bench`. Without it nothing is read again. On macOS LoomDesktop doesn't have it: it says so and exits.

## Modals and popovers

A document with `presentation = "modal"` or `"popover"` is a card over the screen that opened it, by the rules of the `screens` topic. A modal dims the screen and is as high as its content, with its title, close button and primary button. A popover opens below the pressed view, or above it when there is more room, and is no higher than that room. It stays open under a popover that is opened from it, and closes together with it when the screen below opens another one. Started on their own, both stand in an empty window and stay open. `demo/cards.loom` opens one of each.

`emit("open", "name", arguments)` opens `name.loom` from the same folder. The arguments are its initial `state`. It takes the prelude, theme, icons and strings file of the screen that opened it, but nothing from that screen's mock. What it `requires` can come from the arguments or from its own mock, and an account is assumed. A document without a `presentation` is a page (below). `emit("close")` and Escape go back. Emit `launchFlight` before `open` to let a view [fly](#flights-between-documents) into the opened document.

Cards open and close with the motion of LoomUI: a modal rises and fades in, a popover only fades in, and both fade out. A closing card takes no clicks or keys. `--shot` draws every card at rest. The edge of a modal's header fades without a blur. Tab moves inside the opened document and doesn't reach its close button and primary button. `--fixture` draws the document alone, like `loom shot`.

## Pages

A document without a `presentation` opens as a page over the whole window, by the rules of the `screens` topic: a bar with the title, a round back button and the buttons of `done` with `doneEnabled` and `doneState`, `rightButton` or `barButtons`. They run `on done()`, `on rightButton()` and `on barButton(id)`, and follow their state slots. Return runs `on done()` too, unless the button is disabled, loading or hidden. A menu or a popover from a handler opens at the button. A list at the top of the page scrolls under the bar; other content starts below it. `demo/pages.loom` opens one.

`meta search` names a bool slot. While it is truthy, a band of 50 points with a search field and a cancel button slides in below the bar. It covers the top of the page, so the page makes room for it. Each change of the text runs `on search(text)`. The field takes the keyboard, and takes it back after a click on a row or when a modal above the page closes. Escape and the cancel button set the slot to false. The end of a search clears the text and runs `on search("")`. `on key` of the page gets the keys of the field first, for example `search` for Ctrl+F and `return`. If the document doesn't call `ui.pass`, the field keeps the keys that edit its text, Tab and Escape.

The page slides in over the page below, which moves a third of the width, and out again with the spring and the 0.4 s of LoomUI (`LoomPageTurn` in `LoomNavigation`). Only the picture moves: a click goes to what will rest at its place. Escape, the back button and `emit("close")` go back. A two-finger swipe goes back with the fingers, unless a strip, a row with `.reveal` or an earlier page of a `Pager` takes it. On Windows it needs a precision touchpad. With reduced motion a page appears at once and only follows the fingers. A page that rests covers the page below, which isn't drawn and takes no input. With `background = "clear"` a page stands on the background of the window and, as in LoomUI, doesn't show the page below at rest. `--shot` draws pages at rest.

A document started by itself or from the list of screens gets the bar, without a back button, only if it has `done`, `rightButton`, `barButtons` or `search`. The title is in the middle of the bar, moves aside for the buttons, and is cut when there is no room left. `--tap navigation.back` and `--tap navigation.action.done` press the buttons; the others are `navigation.action.` with their `id`, or `rightButton`. Not supported: `sections`, and reaching the buttons with Tab. Going back doesn't restore the focused field.

## Windows

`emit("openWindow", "name", arguments)` opens `name.loom` from the same folder in a window of its own, by the same rules as `emit("open", …)`. `emit("close")` in it closes the window, and Escape closes only its cards and pages. Each window has its own size, scale, keyboard focus, cards, pages and accessibility tree. LoomDesktop ends when its last window is closed. `demo/windows.loom` shows it.

A host calls `Desktop.openWindow(screen)`. Work that changes a screen of another window goes into `HostWindow.perform`, so that its requests for a frame, a title or a cursor reach that window. `--shot` and `--fixture` draw the first window only.

`HostWindow.place` is the frame of a window and whether it is maximized or full screen, and `placeChanged` hears each change. A maximized or full screen window keeps the frame it returns to. `openWindow(screen, at: place, minimumSize: size)` opens a window there, and `Desktop.main.start(at:minimumSize:)` does it for the first window before `Desktop.run`. A frame that no screen shows, or whose top is above the screen, opens in the middle of the main one. Wayland hides the position of a window from programs, so only the size and the state come back there. On X11 the window manager can choose the position of a window that opened maximized or full screen and then left that state. A desktop can ignore a size, a position or a minimum size.

`emit("fullScreen", true)` and `emit("fullScreen", false)` turn full screen on and off for the window of the document, and `emit("fullScreen")` toggles it. It needs `app` trust. A host calls `window.setFullScreen(_:)` on an open window, or opens it with a `fullScreen` place. `--min-size WxH` limits the first window, and `--place file.json` opens it where it was and keeps its place in the file when LoomDesktop ends. `demo/fullscreen.loom` shows both.

## Dragging selected text

A press on selected text in a text field and a pull of 3 points takes the text along, by the rules of LoomUI's editor on the Mac. A caret shows the place, and Escape cancels. Within its field the text moves as one undo step, and Ctrl (Option on macOS) copies it instead. Another field always gets a copy. A field scrolls while the text is held at its edge.

Secure, secret and disabled fields, `CodeField` and `KeyEntry` neither give nor take text. Text doesn't go to other programs, and not between a document and one embedded in it.

## Dragging files out

`emit("dragFiles", paths)` in `onDrag` lets the pointer take files out of the window, to a folder or another program. `paths` is one path or a list. Missing files are left out, and only a document with `app` trust may do it. The press ends without a tap, and a picture of the pressed view follows the pointer until it leaves the window. A view that prevents capture has no picture. Letting go inside the window drops nothing, except on X11 after the pointer was outside: then a view with `dropKinds("files")` in the window gets the files. `demo/shelf.loom` shows it.

A host calls `Desktop.dragFiles(paths)`, also a moment after the press, when a file is ready. It returns false once the button is up, and it shows no picture. Works on Wayland, X11, Windows and macOS. On X11 the host speaks XDND itself once the pointer leaves the window. Escape cancels the drag there while the window has the keyboard, and the desktop shows no sign of a refused place because GPUI can't change the pointer outside its windows.

With a private X server, `GPUI_TEST_ISOLATED_DISPLAY=$DISPLAY cargo test --features capture drag_out -- --ignored` in `Devkit/gpui` drags files over windows that answer late, refuse them or go away, and over two windows of the same program.

## Liquid Glass

`.glass(...)`, `glassGroup`, `Segments` and the lenses of `Toggle` and `StepSlider` are drawn by GPUI's renderer. `--glass gpui|flat` chooses, `LOOM_GLASS` is the same setting for a host, and the default is `gpui` where the renderer has effects, else the flat panel. The window answers whether it has effects when it draws a frame, so a GPU without compute shaders draws a panel. There the panel shows a blurred picture of what is below it, with the tones of the system's glass but without its lens, except for a glass with its own path. The flat panel stays for `--glass flat`, for reduced transparency and inside a fading or turned view. `--verbose` prints the choice. The demo is `demo/glass.loom`.

On Linux and Windows, `.glass(contentLensing: true)` on a single view refracts its children at the rim and clips them to the glass. GPUI keeps their picture separate from the backdrop. A group, a flat panel or a view with children that cannot be captured keeps its usual drawing order. This includes child drawings with continuous corners, another glass, a backdrop or a blend.

The same fallback applies above 4096 parts, 4096 pixels on either side of the padded picture, 2,097,152 pixels per picture or 4,194,304 per frame. A separate limit of 4,194,304 pixels per frame covers source images and saved layers together. Each image counts at its original size and each saved layer at the size of the padded picture.

Glass is drawn at the size its view has on the screen. Under `scale`, `keyframes(scale:)`, a transition or `pressScale`, the radius, blur, refraction, border and shadow grow by the same factor, and so does the refraction of its children. A `glassGroup` scales as a whole, and a member with a `scale` of its own is drawn apart from the others. `Segments` and the lenses scale too, but in a view that fades they are drawn without glass. The rounded clips of ancestors cut it, and the `clip()` of a `glassGroup` cuts the glass of the group. Under a rotation, a flip or a scale that differs by axis it is the flat panel.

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

A view with `rotation`, a negative or uneven `scale`, `rotation3D`, or a `.transform(matrix:)` that turns, slants or stretches it is drawn upright into a bitmap, and the bitmap is turned as a whole: text, pictures, shadows, gradients, rounded clips and children. The bitmap is kept while nothing in the view changes, so a spinning view is not drawn again. A view made only of shapes and paths in plain colors is turned without a bitmap. With perspective, in a matrix, `rotation3D`, a cube or a pointer tilt, the bitmap is drawn as the true trapezoid. Clicks land on the slanted rectangle nearest to its four corners. Views that cross in depth are drawn in their usual order. A picture without rounded corners that is only stretched needs no bitmap either. In a view with an inner shadow or more than 4096 parts, each child is turned on its own, and so is each child of a stretched view with a backdrop or a `.blend(...)` in it. What cannot be turned is drawn as before: shapes and their shadows turn, text and pictures only move, and corners and borders are not stretched. On a renderer without effects the turned bitmap is drawn in software too, and a view that shows more than a million pixels is drawn coarser while it turns.

## Opacity

A view with an `opacity` below 1 fades as one picture when its parts overlap: children, the text over a background, a border or a shadow do not show through each other. A child blend reads only the content inside its fading parent, even for a single child. Opacity on the blended view itself instead controls how strongly it mixes with its backdrop. A view that contains glass or a backdrop fades part by part. On a renderer without effects the picture is drawn in software and kept while nothing in it changes, and a view with a blend, an inner shadow or more than 4 million pixels fades part by part. A frame draws at most 16 million pixels this way.

## Shadows

A shadow has the shape of the view's box. With `path: false`, and for a `Path`, it has the shape of what the view draws, with its children. That shadow is blurred once and kept while the view moves. Content with glass or a backdrop casts no such shadow.

## Physics

A `Physics` container runs its rigid bodies and joints, with the solver and the rules of [Loom2D](../../docs/loom2d.md): `.body(...)`, `.joint(...)`, force fields, dragging and throwing, the events, `p2d` actions, queries and sources, and `.body(.platformer)` driven by `p2d.input`. Children are drawn and hit where their bodies are. A paused world asks for no frames, neither does a world at rest unless the document has `.platformer`, `on tick` or `on fixedTick`, and a document without `Physics` has no world.

`.body(.soft)`, `.rope`, `.chain`, `.cloth`, `.fluid` and `.particles` run too, by the same rules as in LoomUI. A soft body cuts its view to its outline. Without window effects the outline is filled with the background color, and the content is drawn over it uncut. The others are drawn instead of their view, in its background color, behind the other children of the container.

[2D games](../../docs/game-core.md) run too: the `camera:` of a container moves and zooms its views, and presses land where the views are shown. `Sprite` plays its sheet with its events, on its own or on a body. `Tilemap` shows its layers, collides, reports triggers and follows `p2d.setTile`. Pixels are enlarged to whole device pixels without smoothing. While a zoom moves, the last picture of a map is stretched, and the sharp one follows when the zoom rests. Pictures that left the screen are kept up to 32 MB, and a game that is no longer shown gives all of them back.

`p2d.burst` and `p2d.confetti` throw the same pieces as LoomUI, and `p2d.jump`, `push`, `velocity`, `spin` and `toss` move the letters of a `Text` with `.letters()`. The letters are cut from the text as it was laid out, so ligatures and joined forms stay whole, and the plain text returns when they are back.

## Rounded clips

A rounded `clip()` cuts everything in the view. Boxes and pictures get the corners themselves. If a path, text, glass, a shadow or a radial gradient reaches into a corner, the renderer masks the whole view. Without effects only the rows with the corners are masked, in software.

A `clip()` also cuts the view's own drawing or text. The cut follows the corner radius where LoomUI rounds the view. A slider, a divider, a toggle, a color picker, progress and charts keep square corners unless single corners are set, and so does the own drawing of a view with `.shadow(radius:)`.

## Blur

`.blur(radius)` softens text, icons, shapes, paths, pictures and stacks. The host draws the view into a small bitmap, blurs it and keeps it while nothing in it changes. A view that contains glass or a backdrop is drawn sharp. A `.blend(...)` inside it mixes with what the view itself draws. A changed radius follows `.animation(...)`.

## Shaders

`MetalView` draws `gradient`, `aurora`, `meshGradient` and `blob`. `.colorEffect`, `.distortionEffect`, `.layerEffect` and `.shader` draw the built-in effects over a view: `grayscale`, `tint`, `shimmer`, `noise`, `wave`, `ripple`, `pixellate`, `mosaic`, `glow` and `scatter`. `identity` and all of these take blur passes, `passes: [["blur": 8]]`. `.alphaMorphology` draws the silhouette of a view the same way. The limits are in [docs/shaders.md](../../docs/shaders.md#loomdesktop). A document's own `shader` blocks in Loom shader are drawn as well, full Metal is not.

## Particles

LoomDesktop runs the programmatic `Particles(engine: "spritekit")` element in a portable simulation. Archived `.sks` files still require SpriteKit. Set `playing: false` to stop new births while live particles finish. Resuming an explicit finite `count` starts a new burst. Moving the emitter changes the origin of new particles and the field center. Hiding the element or deactivating the window suspends its clock.

The desktop simulation uses deterministic birth times and random ranges. Fields approximate SpriteKit, including smooth procedural noise and turbulence. A particle lives for at most 600 seconds. The renderer keeps up to 1,500 live particles per emitter (300 in untrusted documents) and accepts up to 64 keys per track. Textures use the requested square `size`. Additive blending and rotated bitmaps use GPUI effects when available.

All other particles use the emitter, as in LoomUI, also `.particles(engine: "spritekit")` on a view. Moving the emitter changes the origin of new particles only. Deactivating the window suspends emitters and spoiler dust. An emitter draws up to 1,500 particles and keeps the last 64 bursts and the last 1,500 positions. Spinning bitmaps with the same image, color and size step share one picture. These pictures use up to 1,048,576 device pixels per frame, and bitmaps over this limit are drawn upright, as are all bitmaps when the host has no GPU effects.

## 3D scenes

`Scene3D` is drawn on the CPU on every system, with four samples per pixel and the camera, light and fog formulas of the Metal renderer. `Mesh`, `Voxels`, `Model` and `Terrain` cast and receive [directional shadows](../../docs/loom3d.md#loomdesktop). Skinned models also cast contact shadows under ambient and point lights. Moving `cloudShadows` shade the sunlit parts of the scene and `mist` blends low surfaces toward the fog colour. The renderer skips `Particles3D`, tilt-shift and `Panel3D(.layers)`. Shader materials written in Loom shader run for every pixel, those in full Metal draw as `lambert`, `idleFps` is ignored, and a picture is at most 2048 px on its longest side. Ordinary non-linear scenes support `vignette`: a corner-darkening multiply that preserves alpha and does not request frames at rest. A scene at rest asks for no frames, a removed or hidden one gives back its buffers, and a scene that takes long to draw runs at 30, 20, 10 or fewer frames a second.

For `.ascii`, LoomDesktop renders a grid of cells with its monospaced font. See the [ASCII farm](../../Sources/LoomGalleryDemos/GalleryAscii.swift) for sky, water, grass and daylight controls. Font metrics and glyph coverage depend on the platform.

`GlyphGrass` uses the host's monospaced font. The seeded cards follow the wind and bend around pushers. Only the ink writes depth, so the background and sprites show through gaps. See the [limits](../../docs/loom3d.md#loomdesktop) for dense fields.

For `Model("hero.glb")`, pass `--models models.json` with `{"hero.glb":"hero.tgm3"}`. The keys are exact model names. File paths are relative to the manifest. Each file contains a [LoomModelPayload](../../docs/3d-models.md#pipeline) prepared by the host's importer outside the renderer. The manifest can list up to 64 models with a combined budget of 128 MiB, counting the larger of each file and its decoded asset. Sibling screens share the manifest. A clip can send markers to `on animationEvent(name, id, clip)`. The last two parameters are optional.

`Panel3D(.texture)` draws its views into a picture on a quad of the first scene. Meshes and panels hide each other, a clear part shows what is behind, and light, fog, shadows, `bevel` and `shade` work as in LoomUI. In an `.ascii` scene a panel is turned into glyphs with the meshes. A linear scene skips panels, as with Metal. The picture is drawn again when what it shows changes, for as long as the views in it move, and a panel at rest asks for no frames. Taps, hover, scrolling and drags reach the views through the projection. The nearest panel under the pointer comes first, and its solid parts cover the panels behind it. Glass, blurred backdrops, inner shadows and wallpaper patterns are left out of a panel, and a view with a blend mode is drawn without it. A focus ring, a caret menu or a tooltip is drawn over the window, not in the scene.

`Scene3D(linear: true)` lights `.gloss(...)` and every other surface in linear light. For `Emitter3D` and the pictures of `.gloss` in an app document, supply the image through the host or map its name to a local file in the `--media` file. A paused scene redraws when the host supplies a new image. Reusing the same image leaves the scene idle. [Image and draw limits](../../docs/loom3d.md) apply per scene.

`Scene3D` runs rigid bodies, joints and motors on the same fixed steps as in LoomUI. In [Pebble Mill](../../Tests/Fixtures/demos/games/pebblemill.loom), press Space to throw the ball and R to reset the bodies. The options of the follow camera, `g3d.setCamera`, `g3d.cameraShake` and navigation with `on arrive3d` work as well. See [Loom3D](../../docs/loom3d.md#loomdesktop) for the available events and `g3d` operations.

## Mouse look

On Windows and in an X11 session on Linux, a click on a view with [`onLook`](../../Sources/LoomCompiler/Docs/input.md#onlook) hides the cursor, keeps it inside the window and gives the way of the mouse to the document once per frame, by the rules of LoomUI. The cursor waits in the middle of the window, so a turn never ends at the edge of the screen, and returns to the place of the click. Esc, a right click, a shortcut with the Windows key or Super, a menu, a card, another page, a focused field and a window that loses focus end it. Shortcuts with Ctrl don't, because games use that key. Esc then goes to `on key("escape")` only and closes nothing. The notice comes from `PointerLock.hint`, and without a text the pointer never locks. In a Wayland session and on macOS a click on such a view does nothing.

With a private X server, `GPUI_TEST_ISOLATED_DISPLAY=$DISPLAY cargo test --features capture pointer_lock -- --ignored` in `Devkit/gpui` moves the mouse of that server against the edges of a locked window.

## Bent edge

`.bendsBottom()` curves the last 21 points of a vertical `ScrollView` away from the viewer and fades the rows at the bottom. Scrolling, layout and hit testing stay the same.

Horizontal scroll views, pagers, small views and views inside a blurred one keep a flat edge. The edge also stays flat while a blurred or shaded row crosses it or if its contents cannot be drawn into a bitmap. Use `.bendsBottom(false)` to turn the effect off.

## Lazy lists

A `List` or `LazyGrid` creates rows half a viewport ahead and behind. `meta lazyMargin` and `meta lazyGridMargin` set another distance, by the rules of LoomUI. The least is a quarter of the viewport.

## Views beside rows

`.rowPin(...)` keeps a view of an embedded screen beside its rows in the list of another one, with LoomUI's rules and names: `overlay.pinRows(to: list)` names the list, and `holdRowPins()` and `releaseRowPins(duration:timing:)` go around a change that moves rows. With Reduce Motion the views jump. The handlers hear of a fling while it runs; only `scroll` actions report their whole way at the start.

`overlay.passesThroughNonInteractive = true` leaves clicks, hover, wheel, menus, pinches and dropped files to the screen below, except over the overlay's own controls. It is off by default. A wheel that the overlay doesn't use goes to the screen below even over a control. With `paintsBackground = false` the overlay does not cover the list with its background.

## Parts of a text

`Text(value).glyphRange(from, to)` draws only the letters of a UTF-16 range. Measuring, wrapping, alignment and hit testing use the whole text, and the letters keep their ligatures, kerning and joined forms because the text is not shaped again. A cluster belongs to the range that contains its first unit, and the ellipsis of a shortened text has the index `-1`.

`Text(value).alongPath(rect:, radius:, offset:, speed:, inset:, anchor:, tracking:, repeat:)` sets the shaped clusters on the edge of a rounded rectangle with the geometry LoomUI uses, so ligatures, joined letters, emoji and right-to-left runs keep their shapes and advances. Each letter is drawn once and then only [turned](#turned-views) and moved. `speed` runs on the view's own clock; the text stands still with Reduce Motion, in an inactive window and in a fixture picture, and frames are asked for only while a letter is on screen. A new colour or size keeps the distance travelled, and a new argument starts again from `offset`. A text with inline images, spoilers, quotes or filled spans stays on its line.

`replicate(count:, x:, y:, rotation:, scale:, delay:, opacity:)` repeats the content of a view, each copy moved, turned, scaled and faded from the previous one around the middle of the view. `delay` shows the keyframes, transitions, spinners and shimmers of a copy that much later. An untrusted document gets at most 64 copies and any other document 1000.

Empty ranges draw nothing. Bounds that are not whole numbers or lie outside ±1,048,576 are ignored, and so is the range of a text with span backgrounds, spoilers, images or quotes.

## Legacy strikethrough

`.strikeStyle("legacy")` draws the strikethrough of a text as a line of one point in the color of each run, half a cap height above the baseline and rounded outwards to whole points, by the rule LoomUI uses. In a shortened line it stops at the visible text and leaves out the ellipsis.

## Keyframes

`.keyframes(text:)` draws each string in the laid-out box of the `Text`, without a new layout, and the text itself again when the timeline ends. `sampled: true` with a `timeline:` above it, `copies:` and `fall:` show the strings, offsets and opacities LoomUI shows. With Reduce Motion the text stands still.

## Transitions

`.transition(...)` plays every kind, curve and offset with the timing of LoomUI, also with Reduce Motion. A removed view is drawn in its old place, or on its way out, until its exit ends, without taking input or space in the layout.

Not played: sides with `blur` or `below`, and views in lazy lists. They appear and go at once. An animated update doesn't fade views without a transition.

## Telegram screens

`fixtures` has the screens and mock data. The prelude, contracts, icons, theme and strings are private, so they are not in this repository and public packages don't have them. Make them from a Telegram for macOS checkout:

```sh
python3 sync-fixtures.py <telegram checkout>
```

This fills `assets`. With Telegram's `TelegramLibraries.json` beside the prelude, a `TextField` without a background has no plate, like in Telegram (`nativeControls`). To see the Telegram screens in a downloaded package, copy `assets` next to the program.

## Your own components and screens

On Linux and Windows `--overrides folder` shows a screen with the changes in this folder, by the rules in [overrides](../../docs/overrides.md):

```sh
swift run LoomDesktop screens/settings.loom --overrides ~/my-loom
```

`components.loom` changes constants and components of the prelude for every screen, for example `let pageInset = 24`. `<screen>.loom` replaces one screen and must keep its state slots. If a file can't be used, LoomDesktop shows the screen as it is and says why. A screen with `meta sensitive` never changes. Screens opened with `emit("open", …)` use the same folder. The files are read when a screen opens, and with `--watch` again after every save.

## App screens

A Swift package that opens its screens with `LoomView`, `LoomScreenHost` and `LoomNavigationHost` runs on Linux and Windows with the same code as on macOS. `LoomNavigationHost` lives in a `LoomViewWindow`, and `DesktopStage` shows that window here:

```swift
DesktopStage.install()
let window = LoomViewWindow(size: CGSize(width: 420, height: 720))
let navigation = LoomNavigationHost(root, window)
navigation._frameRect = window.root.bounds
navigation.view.autoresizingMask = [.width, .height]
window.root.addSubview(navigation.view)
navigation.viewDidAppear(false)
try DesktopStage(window, title: "App").show()
```

A program on Linux or Windows links the kit as the library product `LoomDesktopHost` of this package and `libloom_gpui` beside it, instead of copying these files. `LoomHostProgram` reads the window options, installs the platform services, the sounds and the speller, and keeps the main queue running while the window waits:

```swift
import LoomDesktop

let program = try LoomHostProgram(Array(CommandLine.arguments.dropFirst()), size: CGSize(width: 900, height: 640))
let window = LoomViewWindow(size: program.size)
exit(try program.run(window, title: "App") ? 0 : 1)
```

It takes the options `--shot`, `--click`, `--key`, `--wait` and the others that act on a window, and refuses a screen file.

Services that the program put into `Platform.current` before `LoomHostProgram` stay in use. The window adds those that it has itself, such as the clipboard, dialogs and notifications, and takes the others from the program: the sound of `PlatformAudio`, speech, encoders, film editing or protection from screen capture. `HostServices` lists them. On Windows the helper programs beside the `.exe` always answer `isolatedService`.

Every `LoomView` is a LoomDesktop screen, so it draws and takes input like a document opened on its own. Escape and a horizontal trackpad swipe go back. A pinch that no `onMagnify` takes goes to `LoomView.onHostMagnify`, and from there to the views around it. Names handled by `LoomView.images` use that source for drawing and measurement, even while a picture is pending. Other names use `theme.images` and then `theme.icons`, as on macOS. Native controls that are not Loom views are not drawn yet.

## Backdrops

`.backdrop(blur:, saturation:, brightness:)`, the materials and `variableBlur` blur what is drawn below the view. `window`, `hudWindow`, `titlebar`, `popover` and `light` use the values in the `effect-metrics` topic. The tones of `dark`, `ultraDark`, `menu` and `selection` come from the system on macOS, so here they are approximate. `variableBlur` fades between the blurred and the sharp picture. `behindWindow` blurs within the window, and `followsWindow` has no inactive look. A turned view gets a panel instead, or nothing with `variableBlur`.

On a renderer without effects the host draws what is below the view into a small bitmap, blurs it and keeps it while nothing in it changes. A larger blur uses a smaller bitmap, as on the GPU.

## Media

When `Screen.draw` handles a span's image or emoji, `canvas.inlineInk` gives the colour of that run, including its link or inherited text colour. Ordinary pictures get `nil`. A host can pass the colour as the `tint` of `canvas.image` for a template and keep the original colours of other pictures. The canvas already applies opacity and spoiler reveal.

`--media media.json` maps the names of `Media` to files. A name with [playback flags](../../Sources/LoomCompiler/Docs/hosting.md#runtime-media-data), such as `Media("lottie:duck:once")`, uses the file of `lottie:duck`. The flags pick what plays: `paused`, `still`, `once`, `manual`, `from=N`, `to=N`, `play=<token>` and `at=N`. The element's `onChange` gets the `load`, `frame`, `loop` and `end` events. `tint` paints the picture in the `.color(...)` of the element, as in `Media("lottie:duck:tint").color(.accent)`; without a colour it keeps its own. A name without flags loops. In a window that is not active everything stands still and goes on at the same frame later.

A still picture from a file is kept at the size it is shown at, not at the size of the file. The file is read again when a view shows the picture larger, and the smaller copy stays on screen until that is done. If the file is gone or was replaced, the smaller copy stays. Pictures under 256 KB, animations and pictures that an app hands over itself are kept as they are.

`holdsFirst()` keeps a copy of the first picture the host's picture source returns for a name, so the host can close that picture or reuse it. It doesn't apply to pictures the host paints itself in `Screen.draw`.

## Effects and flights

`effects.play` and `effects.fly` draw a picture above the document, by the rules in [overlays](../../Sources/LoomCompiler/Docs/overlays.md#one-shot-effects-and-flights). The name is looked up like the name of an `Image`: in `--media`, then in `--icons`. An animated picture starts at its first frame and `effects.play` ends with its last one. A name without a picture draws nothing, and `then:` still runs.

## Flights between documents

A view with `flightSource("id")` flies to the new views with `flightTarget("id")` in the documents of the same window, cards included, by the rules in [animation](../../Sources/LoomCompiler/Docs/animation.md#flightsource-flighttarget-onflight). A document starts it with an event:

```loom
Image(photo).flightSource("photo").onTap { emit("launchFlight", "photo", ["parks": true]); emit("open", "viewer") }
```

`parks`, `timeout` and `conceals` are optional. Launch before the change that shows the target and before `emit("open", …)`, because the opened document covers the one with the source. Launch before `emit("close")` too, a closed document starts no flight. Swift code calls `launchFlight` and `cancelFlight` on the `Screen` that has the source. There `drop`, `anchors` and `snapshotFrame` can be given too. All of them mean the same as in LoomUI, and `onFlight` gets the same `landing`.

- The snapshot is a picture of the source at the launch, with the documents inside it. Glass and backdrops are drawn as a panel in it, and a `.blend(...)` mixes with what the source draws.
- Some sources fly without a snapshot: one with an inner shadow, a wallpaper pattern or more than 4096 parts, and one with a path, text or shadow that the rounded corner of a `clip()` cuts. A view with `preventsCapture`, around the source or inside it, also means no snapshot. Then `landing.ghost` is null and nothing is parked.
- The picture is released when the flight is over. After that `Image(landing.ghost)` draws nothing.
- A view in the air is drawn above every document, but a click goes to what lies at its place without the flight.
- A document that isn't drawn, such as one in a hidden view or a view with `opacity(0)`, catches nothing, and a flight that has landed in it ends.
- A view that flies into an opening card or page is at its final place at once, while the card or page still moves there, as in LoomUI. A card or page that closes ends the flights to its views and catches no new ones.
- A view in the air keeps its own `transform(matrix:)` and those of the views and documents around it, so it looks the same when it lands. In LoomUI it keeps only its own while it flies.
- Each window has its own flights. A view never flies into another window, and a window that closes ends its flights.
- A flight ends with a frame. In a window that draws none, such as a minimized one, it stays until the next frame. There is no notification that a flight has changed.

## Shared elements

A view with `.matchedGeometry("id")` moves out of the view with the same id that the update removed: its place, size and corners start from what was on the screen and follow the view's `.animation(...)`, or the curve of the update. A move that is interrupted goes on from where it is. A view that moves this way plays no enter transition, and the old one no exit. Clicks and screen readers use the new place at once, and Reduce Motion shows it there. For a view that goes to another document, see [flights](#flights-between-documents).

## Blending

`.blend(...)` mixes a view with what is drawn below it. A box with a color or a linear gradient of up to 16 stops is mixed directly. A box with another gradient, and a view with text, a picture, a path, a shader or children is mixed as one picture. A turned or blurred view is turned and blurred first. On Linux and Windows this includes nested blends. Children mix with what has already been drawn inside the view, then the whole result mixes with what is behind the view.

`plusL`, `plusD` and names ending in `BlendMode` use display colors. The other color blends use linear light. `destinationOut`, `sourceOut` and `copy` cut into the group they are drawn in, as in LoomUI.

Radial and conic gradients are mixed as the view's picture. If a view contains glass or a backdrop, only its fill is mixed. A renderer without effects mixes boxes, views and wallpaper patterns on the CPU, up to 4,194,304 pixels for each.

Inside a view that is drawn into a picture first (a blur, a layer effect, a flight), blends are mixed in software by the same formulas, only with what that view draws, and kept while nothing in it changes. A picture with more than 2 million mixed pixels isn't made: the view stays as it is without the effect. For `hue`, `saturation`, `color`, `luminosity` and gradients the limit is an eighth of that.

## Build

```sh
./package.sh
```

The result is `dist/LoomDesktop`, with a `.tar.gz` beside it on macOS and Linux. It needs Rust, Swift 6.2, Python 3 and, on macOS, Xcode's Metal toolchain. `LOOM_HOST_CAPTURE=0` leaves out `--shot`. In a build with `--shot`, the environment variable `LOOM_HOST_EFFECTS=0` turns the effects of the renderer off when a program runs, so the software path can be tested on every system: `LOOM_HOST_EFFECTS=0 swift test`.

The Rust crates are optimized together (thin LTO). After a change in Rust that takes about a minute more, and `CARGO_PROFILE_RELEASE_LTO=false ./package.sh` leaves it out. On Linux with glibc 2.36 or newer the program has packed relocations and needs at least that glibc to run.

On Linux x86_64 the package has the host library twice: for every processor, and in `glibc-hwcaps/x86-64-v3` for those with AVX2, which most have since 2013 (Intel) and 2015 (AMD). glibc 2.33 and newer loads the right one by itself, an older one takes the first. The second one takes as long to build as the first, and `LOOM_HOST_AVX2=0 ./package.sh` leaves it out. To try the first one on a processor with AVX2, start the program with `GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX2`.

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

`--tree out.json` also saves what the screen consists of after the last step: a list with the kind, id, text, frame, clipping, colors and layout of every element, by the rules of LoomUI's inspector. Hidden elements are in it, and the text of secure fields is not. In a window of `LoomHostProgram` the list also has the elements of its views. It needs `--shot`.

`--mouse-down x,y`, `--mouse-drag x,y` and `--mouse-up x,y` hold the button across steps, so a picture can be taken with a control held.

`--key name` presses a key by the names that `key("…")` has in [document tests](../../Sources/LoomCompiler/Docs/testing.md), such as `return`, `shift+left` or `cmd+a`. So `delete` removes the character before the caret and `forwardDelete` the one after it. GPUI's own keystrokes, such as `backspace` and `ctrl-c`, work too. `menu` is the Menu key: it opens the menu of the focused view or field, and so does `shift-f10` on Linux and Windows.

`--key-down name` holds a key and `--key-up name` lets it go. While a `Physics` or `Scene3D` runs, `--wait` draws 60 frames for every second, so `--key-down right --wait 1` lets a character walk for a second.

Games hear held keys by the [rules](../../Sources/LoomCompiler/Docs/physics.md) of LoomUI. Unlike LoomUI, LoomDesktop lets go of them when the window loses focus, when a field or a card takes the keyboard, and when an embedded document leaves the screen. A key with Ctrl, Alt or Command stays a shortcut.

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

A window follows `time.tick`, `time.now` and `await` while nothing else moves. This opens one and counts, on Linux with a display:

```sh
python3 Tests/clock/check.py dist/LoomDesktop
```

`--swipe x,y,dx` moves two fingers sideways on a trackpad over the point and lifts them, so a row with `.reveal` opens or runs its option. `--scroll` alone leaves the fingers down.

`--bench` plays one scene of [LoomLayoutBench](../../Benchmarks/LoomLayoutBench/README.md) in a window and saves the time of every frame, the processor time and the peak memory. The [perf arena](../../tools/arena/README.md) uses it on Linux and Windows:

```sh
./LoomDesktop --bench chat-fling-live --frames 240 --json out.json
```

`--size 1280x720` plays the scene in a window no larger than that. The clicks and the pointer move along. `stages` in the result says what every frame spent on the main thread, in processor time (`cpuMs`) and in time on the clock (`wallMs`), in the order of `names`. A stage inside another one takes only its own time. `frame` is what the host does around the document, `idle` everything else, for now also GPUI and its renderer, and `bench` the pictures that the bench makes itself. `switches` times `switchMs` is what the measuring cost. `graphics` names the graphics card and its driver.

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

## Spelling

On Linux and Windows a `TextField` with several lines puts red dots under misspelled words, by the rules of LoomUI's text editor. The word that you type gets its dots when the caret leaves it. The menu of a marked word offers up to eight corrections, Ignore Spelling and Learn Spelling. The corrections are found in the background, and the menu appears when they are ready. A correction is one undo step. Learned words are kept in `LoomDesktop/spelling.txt` in the data folder of the user, or by the [spell checker of Windows](#the-spell-checker-of-windows), ignored ones until the program ends. Only the words around an edit are checked again, and only the lines that can be seen: the others wait until they are scrolled into view.

`--spell` checks a text without a window and prints every misspelled word with its corrections. The exit status is 1 if it found one, and 2 without a dictionary that it can read or an answer from Windows:

```sh
./LoomDesktop --spell "I cannot beleive it"
beleive: believe, believed, believer, believes, beehive
```

`LoomSpelling` reads Hunspell dictionaries, a `.dic` and an `.aff` file with the same name. LoomDesktop has none of its own, and on Windows it needs none. It looks in the folders of `DICPATH`, and on Linux also in `hunspell` and `myspell` of the system's data folders, where packages like `hunspell-en-us` and `hunspell-ru` install them. A field loads a dictionary in the background when the first word in its script is typed. `LANGUAGE`, `LC_ALL`, `LC_MESSAGES` and `LANG` choose the languages, and English words are always right in Latin letters if their dictionary is installed. If the first of your languages in a script, English aside, has no dictionary, the script is not checked at all, because another dictionary would mark your whole text. For a script that none of the languages uses, up to three installed ones count together. Words in a script without a dictionary are left out, and so are Thai, Lao, Khmer, Burmese, Chinese and Japanese, which put no spaces between words. `--verbose` prints the names of the dictionaries that `--spell` used.

Links, addresses, paths, names with `@`, tags, more than 256 letters without a space, words with digits and capital abbreviations of up to five letters are not checked, and neither are secure and secret fields. `--shot` marks words only when `DICPATH` is set (on Windows, a folder without dictionaries there makes it ask Windows), `--fixture` and `--bench` never do. A host sets `Screen.speller` to a `LoomSpellingChecker`. Without one no field is checked.

Not read are `PHONE` tables, `COMPLEXPREFIXES`, the replacement in `CHECKCOMPOUNDPATTERN`, the Hungarian rules in `SYLLABLENUM`, and the ISCII encoding. There is no grammar check and no automatic correction.

### The spell checker of Windows

On Windows a field asks the spell checker that Windows has for every program (`ISpellChecker`), so it works without any setup. It knows the languages in the Settings of Windows whose basic typing is installed. The rules above stay the same: which words are checked, which languages count for a script, and that a script is left alone when the first language in it is missing. If Windows lists German first and has no German spell checker, no word in Latin letters is marked.

- **Dictionaries first.** A dictionary in `DICPATH` that fits the script wins over Windows, because someone has put it there on purpose. The other scripts still go to Windows.
- **Learn Spelling** adds the word to the user's dictionary of Windows, in the first of the languages of its script. All programs that use this spell checker know it from then on. If Windows can't add it, it goes to `spelling.txt`. **Ignore Spelling** stays in LoomDesktop and never reaches Windows.
- **Nothing waits.** Words count as right until Windows answers. New words are collected for 40 ms and asked together in the background, at most 256 at a time. The answers of a text that is still being checked arrive together at its end. Corrections that take longer than 4 seconds are left out, and the menu opens without them.
- **Languages and settings.** They are read again with the first new word after a minute, and if they have changed, the texts are checked again. When "Highlight misspelled words" is off in the typing settings of Windows, nothing is marked.
- **Failures.** All calls into the spell checker run on one thread, `loom-spelling`, which ends after a minute without work and frees the dictionaries. If a call fails, the checker is opened once more. If it doesn't return within 5 seconds, the thread is left behind and the next question starts another. With three threads left behind, no more are started. After a failure Windows is not asked for 30 seconds, and the words are asked again when their text is checked the next time.

`windows_shell/src/spelling.rs` calls Windows, `SystemSpelling.swift` collects the words, and `LoomSpellingService` in `LoomSpelling` is the protocol between them. `cargo test -p loom_win32_shell spelling -- --include-ignored` in `Devkit/gpui` also asks the real spell checker, in English. With `LOOM_SPELLING_SMOKE` set, `SystemSpellingTests` do the same through the whole path. Neither adds a word to the user's dictionary.

## Input methods

Text fields take composition from the system: `zwp_text_input_v3` on Wayland, IMM32 on Windows, NSTextInputClient on macOS. Every offset that crosses `loom_host.h` counts UTF-16 units and never splits a character's surrogates. Each focus starts a new session number and edits from an older session are dropped. Blur keeps the marked text, Escape removes it, and one composition is one undo step. A secure field turns the input method off and never passes its text to the system.

`KeyEntry` draws nothing. The document applies each edit record and draws the text, caret and selection. The input method is off for it, its text goes neither to the system nor to the `--verbose` field and copy lines, and it keeps the keyboard while disabled or busy. A `CodeField` takes digits key by key like LoomUI, so the input method is off for it too and it keeps the keyboard in the same cases.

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

While assistive technology is connected, every frame describes the screen to it: roles, labels, values and actions, by the rules in [accessibility](../../Sources/LoomCompiler/Docs/accessibility.md). Without it the tree is not built. The text of a secure field is never described, except for the digits of a `CodeField`, which are read cell by cell like in LoomUI.

The text of a `TextField`, `SearchField` and `TokenField` can be read by characters, words and lines. The field that has the focus also gives its caret, its selection and the places of its visible lines, and a screen reader can set the caret and the selection. A secure or secret field gives none of this. A view that is `busy` is announced with `Loading` after 0.25 s and with `Done` at the end, as in LoomUI.

A text with `accessibility(role: "sensitive")` and the text of `secretText` are in the tree only while the system says that a screen reader runs: `ScreenReaderEnabled` of `org.a11y.Status` on Linux, the screen reader flag of the system on Windows and VoiceOver on macOS. Another program that reads the tree doesn't get them, and they leave the tree when the screen reader stops, also in a window that is out of sight. NVDA and JAWS set the flag on Windows, but Narrator doesn't, so it doesn't read these texts.

The frame of a view is cut by the window, by the scroll views around it and by clips. A view that is out of sight stays in the tree with an empty frame, so a screen reader can still press it or scroll to it. In an app document `accessibilityUnclippedFrame` gives the whole frame of a view that is partly visible, and the buttons of `Segments` always have their whole frames, as in LoomUI.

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

Windows publishes Unicode text, UniformResourceLocatorW with a plain text fallback, ordered wide CF_HDROP paths and the registered PNG format. The limits are 4 MiB each for text and file lists, 4,096 paths, 128 KiB for URLs and 16 MiB for PNG. Readers choose the first usable type in their own preference order. A sequence change invalidates an in-progress read or incremental write. Each copy starts a new offer. Use `setData(_:forType: .png)` for encoded bytes. A picture that another program offers only as a bitmap (CF_DIB) is read as PNG. The host cannot render clipboard images without an isolated decoder.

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

LoomDesktop installs the native open and save dialogs as `Platform.current.filePanels`. Each dialog runs on its own thread, so the window keeps drawing, and the result arrives on the main thread. A sheet is modal if its window is a `WindowsParentWindow`, and fails if that window is gone or belongs to another process. Other dialogs have no owner and leave the window usable. `cancel()` also closes a question on top of the dialog, such as the one about replacing a file. A variable in the suggested name, such as `%TEMP%`, becomes `_TEMP_`, because Windows would put its value there. Any other `%` stays.

Set `LOOM_DIALOG_SMOKE=1` to run `FileDialogTests` against real dialogs. They open and close by themselves on an unlocked desktop, so leave it alone until the tests finish.

## Windows share window

`Platform.current.sharing` opens the share window of Windows over the program's window with the text, the first web link and the files. Other links are added to the text. The title is the name of the first file, the first line of the text or the link. The window has to be in front, because Windows ignores the request otherwise. The completion gets true when the chosen app reports that it is done, and false when the share window or the program's window closes after Windows has taken the content, when another share starts, or when a file can't be read. A share that starts while Windows is still opening the previous one gets false at once.

`LOOM_SHARE_SMOKE=1` lets `ShareTests` open the share window four times and close it again on an unlocked desktop. Nothing is shared.

## Windows media keys

LoomDesktop installs the system media transport controls as `Platform.current.mediaControls`. The media panel shows the published track, and media keys, panel buttons and seeking arrive on the main thread. The Rust host opens the controls on its own thread with the first track, so that track appears a moment later. The cover comes from `WindowsMediaControls` as a PNG with sides of up to 512 pixels. A track without a cover, or with one that can't be read, is shown without it. If Windows can't open the controls, the panel stays empty until the next start.

`cargo test --manifest-path ../gpui/Cargo.toml --features capture --locked transport -- --ignored` reads the panel back from Windows and presses its buttons. `LOOM_MEDIA_SMOKE=1` lets `MediaControlsTests` press real media keys, so stop other players first.

## Windows global shortcuts

`Platform.current.input.monitorGlobalShortcuts` hears the keys and the middle and side mouse buttons while another app has focus. The first listener starts a thread with a message-only window that registers the keyboard and the mouse for Raw Input, and the last one ends it. Every event still reaches the program it was meant for, and nothing is kept or logged. Windows allows one such registration per process, so only one monitor listens at a time and nothing else in LoomDesktop may register these devices. While a program that runs as administrator is in front, Windows doesn't tell whether a key is down, so a held key ends with `interrupted`, even if it is still down. No screen uses it yet.

`LOOM_KEYBOARD_SMOKE=1` lets `ShortcutTests` press F18, the up arrow, both Shift keys, Num Lock, 7 on the number pad and the middle and side mouse buttons.

## Windows keyboard languages

`Platform.current.input.keyboardLanguages` lists the languages of the installed keyboard layouts, and `keyboardLanguage` is the one of the active layout. They are read at startup and when the layout of the window changes, and `keyboardSelectionDidChange` is posted on the main thread. A layout added in the settings appears with the next change. `--verbose` prints the languages at startup and after each change.

`LOOM_KEYBOARD_SMOKE=1` lets `KeyboardTests` open a window and switch it to the Russian layout, which is unloaded at the end unless it was installed before.

## Idle time

LoomDesktop answers `Platform.current.input.idleTime` on Linux and Windows. The Rust host asks Mutter's `IdleMonitor` or the X11 screen saver extension on Linux and `GetLastInputInfo` on Windows, and `LinuxIdleTime` and `WindowsIdleTime` turn the readings into seconds. A Wayland session never uses the X11 reading. Without an answer from the system, the time since the last key, click, scroll or pointer move in the window is used.

`LOOM_IDLE_SMOKE` turns on the native test on Windows. It moves the pointer.

## Network state

LoomDesktop reports the connection that Windows uses for the internet as `Platform.current.network`: whether there is one, and whether it is metered, which includes roaming and going over the data limit. In a window, `--verbose` prints the state at startup and after each change, for example after turning on "Metered connection" in the Windows settings.

On Linux the state comes from the NetworkMonitor portal over the connection of the file panels. There the state also holds the local address that the system would use for the internet, so the app notices another network while the system says "connected" the whole time. Asking for the address sends nothing.

## Windows appearance

`Platform.current.application` reports the light or dark mode for apps and the accent color of Windows. `Platform.current.accessibility` reports reduced motion when "Animation effects" is off, and reduced transparency when "Transparency effects" is off. The Rust host reads them from `UISettings`, and a change in the Windows settings arrives on the main thread. If Windows doesn't answer, the appearance is light, without an accent color or reduced effects. `voiceOverEnabled` reports a running screen reader from `SPI_GETSCREENREADER` and active UI Automation access, updates on `WM_SETTINGCHANGE` and access state changes, and `announce(_:)` speaks through `UiaRaiseNotificationEvent` on the app's own window.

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

`Platform.current.sounds` plays files, data and the sounds in `Windows\Media` by name, each up to 16 MiB. A sound of up to ten seconds that [`LoomAudioPayload.decodeFile`](../../docs/audio.md) reads, such as WAV, MP3, FLAC, M4A and AAC, is decoded in the background and mixed into one output stream, at the sample rate of the device. The last sounds stay decoded, 3.84 MB in all, so a sound that plays again starts at once. At most 32 sounds and 96 MB of samples are decoded here at a time: `play()` returns false for one more sound, and one that would exceed the 96 MB stays silent. When another device becomes the default, the sounds go on there where they were. The stream closes one to two seconds after the last sound. `MediaPlayer` plays everything else: longer files, compressed files over 512 KiB, WAV over 4 MiB, more than two channels and formats that only Windows reads. CAF stays silent in `MediaPlayer`, so it is always decoded here, up to three minutes. A repeating sound, such as the tone of a call, goes on without a gap. It is always decoded here too, up to three minutes long, and stays silent if it can't be.

A sound plays to its end even if the caller releases it. The Mac name `Glass` maps to the default Windows notification sound. `isAudible` is false when there is no output device, when it is muted or when its volume is zero, and Windows has one such device for both kinds of output.

`cargo test --features capture --lib sound -- --ignored` in `Devkit/gpui` plays silent sounds on the default audio device.

## Windows battery, memory and display

With PlatformServices, `Platform.current.power` reports the battery level and `Platform.current.memoryPressure` a shortage of memory, so the app can empty its caches. Windows tells the host when the level or the power source changes and when physical memory is low. The memory that Windows can still commit is also read every 10 seconds. The first subscriber starts a watch, and cancelling the last subscription stops it. A window with `--verbose` prints the level at startup and when it changes, or `battery: absent` when there is no battery.

`Platform.current.application.keepDisplayAwake(reason:)` keeps the computer and the display on until it is cancelled, through `WindowsDisplayAwake.system` of PlatformServices. Closing the lid or choosing Sleep still puts the computer to sleep. `powercfg /requests` lists the program for an administrator.

## Linux battery level

With PlatformServices, `Platform.current.power` follows UPower's display device on the system bus. The first subscriber starts the watch. Cancelling the last subscription stops it. A window with `--verbose` prints the level at startup and when it changes, or `battery: absent` when there is no battery. If UPower is missing or restarts, subscribers wait for the next valid reading. If the system bus is unavailable, the host retries in the background with a delay that doubles from 250 ms to a maximum of 30 seconds.

Run `/usr/bin/python3 Tests/power/linux.py swift test --filter PowerTests` in this folder for a private bus and a simulated UPower service. It needs `dbus-run-session`, `gdbus`, `python3-dbus` and `python3-gi`. Set `LOOM_PLATFORM_SERVICES` to the package path for a separate checkout and `LOOM_HOST_LIBRARY` to the folder containing `libloom_gpui.so` if built outside `../gpui/target/release`.

## Linux sleep and screen lock

`Platform.current.workspace.observe` reports sleep, wake, screen lock, a switch to another session and display sleep. The Rust host follows logind on the system bus. On the session bus it follows the screen saver, `org.gnome.ScreenSaver` or else `org.freedesktop.ScreenSaver`, and `PowerSaveMode` of Mutter. It listens only to the owner of each name and never starts a service. `LinuxSessionBus` of PlatformServices turns the signals into events.

logind holds the sleep back until the observers of `willSleep` have run, for at most its `InhibitDelayMaxSec`. Without a session bus at start the installed workspace stays in place, and the host reports none of these events. If a service or the system bus is missing, only its own events are missing. A service that starts later or restarts is read again. A missing system bus, or a bus that is lost later, is tried again after 250 ms and then less often, down to once in 30 seconds.

Run `/usr/bin/python3 Tests/session/linux.py swift test --filter SessionTests` in this folder for two private buses with simulated services. It needs `dbus-daemon`, `gdbus`, `python3-dbus` and `python3-gi`.

## Linux sounds

`Platform.current.sounds` plays files, data and named sounds through the default output device, each up to 16 MiB and three minutes. WAV and the formats that [`LoomAudioPayload.decodeFile`](../../docs/audio.md) reads, such as MP3, FLAC, M4A, AAC, CAF, AIFF and Ogg Vorbis, are decoded in Swift and need no other program. Everything else, such as Opus and HE-AAC, needs `ffmpeg`. Up to 32 sounds play at once, and a sound plays to its end even if the caller releases it. The host keeps the last sounds it decoded, up to 3.84 MB, so one that plays again starts without `ffmpeg`. Names and the beep come from the `freedesktop` sound theme in the XDG data folders, other themes are not read. Without the theme the beep is silent. The Mac name `Glass` maps to `complete`. `isAudible` is false when there is no output device. A muted device counts as audible.

`LOOM_SOUND_SMOKE=1` makes `swift test --filter SoundTests` play the beep and `Glass` on the default audio device. It needs `ffmpeg` and the theme.

## Linux video files

`Platform.current.makeVideoEncoder` writes an MP4 with the `ffmpeg` program, H.264 through libx264 or libopenh264 and HEVC through libx265. The host writes two black pictures to a temporary file first. The encoder is `nil` if that takes more than 10 seconds or fails, because `ffmpeg` or the encoder is missing or doesn't take the size, or because `ffmpeg` is older than 6.1 and gives the last picture a wrong length. Width and height must be even.

Each picture keeps the time that `next` gives it, also when the steps differ, and the last one stays until the time of `finished`. `next` is called on the queue of the caller, one picture ahead of the encoder, and the answer comes on the same queue once the file is closed. A cancelled or failed export ends `ffmpeg` and removes its file. A file that is already at the path stays as it is, and the export fails. The export also fails if `ffmpeg` takes nothing for 15 to 30 seconds or needs more than two minutes after the last picture. `swift test --filter VideoEncoderTests` needs `ffmpeg` with libx264 and libx265.

## Windows links, files and sleep

`Platform.current.workspace` opens links and files with the program Windows has for them, shows files in Explorer and names the default browser. Links open only for `http`, `https`, `mailto` and `tel`. If no app is set for a link, Windows asks for one. A file that Windows can't open or that lies on a network share returns false. After a second without an answer from Windows the call returns true. Showing files in Explorer does not wait for it, and if they are gone their folder opens. `recycle` only moves files to the Recycle Bin. A file that is too big for it or lies on a network drive stays where it is and the call reports an error, while the other files of the same call still move. `willSleep` and `didWake` come from the power events of Windows. `willSleep` may arrive only after the computer is back on, but always before `didWake`. Locking the session and turning the display off are not reported. `WindowsPlatform.install(program:)` with the path of the program lets `becomeDefaultApplication(toOpenURLsWithScheme:)` register it for a link scheme. A packaged program is registered by its manifest instead.

`frontmostApplication` and `runningApplication(processIdentifier:)` find the program in front and a program by its process ID, with the name from its version information. `activate()` restores a minimized window and brings it to the front. Windows allows that only while LoomDesktop is in front itself. A program that has ended stays ended, even if its ID is used again. `bundleIdentifier` is the app user model ID of a packaged program or of the window in front. Other programs have none.

`LOOM_PROGRAMS_SMOKE=1` lets `ProcessTests` open the Windows settings on an unlocked desktop and read their window and app user model ID.

## Windows file icons and thumbnails

`Platform.current.workspace.thumbnail` returns the picture in the thumbnail cache of Windows, or lets Windows make one of a photo, a video or a document. A cached picture that is smaller than asked is made again, unless the file is still in the cloud. Two threads take the requests from one queue, and at most 256 wait. A file whose picture takes more than 10 seconds gets none and no longer holds up the others. Shortcuts and files on network drives have no thumbnail.

`workspace.iconImage` takes icons of 48 and 256 pixels from the image lists of Windows instead of stretching the one of 32 pixels. A program that has only small icons gets the 48 pixel one instead of 256.

## Windows secrets

`Platform.current.secrets` keeps each secret in a file of its own under `%LOCALAPPDATA%\<app>\Secrets`, where `<app>` is the ID given to `WindowsPlatform.install(app:name:)`. Windows encrypts it for the signed-in user through `DataProtectionProvider`. A file copied to another user or renamed to another service or account doesn't open. The names of services and accounts are not encrypted.

## Windows location, camera and microphone

`Platform.current.location` finds one place through `Geolocator`. A request asks Windows for access first, and cancelling it stops the search. An altitude, heading or speed that Windows doesn't know is left out. `Platform.current.capturePermissions` reads and asks for access to the camera and the microphone through `AppCapability`. When this Windows can't answer, the access counts as granted, as `WindowsCapturePermissions` decides. LoomDesktop doesn't open the camera itself.

## Windows microphone

`Platform.current.captureDevices.startMicrophone` records the chosen device, or the default one, through WASAPI in shared mode. The sound arrives as 16-bit mono samples at the rate of the first device, on the queue of the caller. Without a chosen device the recording follows the default one: `routeChanged` comes before the first sound of the new device, and its sound is converted to the first rate. A chosen device is never replaced by another. An unplugged device has two seconds to come back or, if it was the default one, to be replaced. After that, or when Windows takes the access away, `lost` comes once, after the last sound. Two devices with the same name can't be told apart, so choosing one of them fails. At most eight recordings run at once, and one more throws `unavailable`. A recording keeps up to 30 seconds of sound that the queue of the caller has not taken yet, less above 96 kHz, and more than that ends it with `lost`. An app that passes its own `microphone` to `WindowsPlatform.install` records through that one instead.

`cargo test --features capture microphone -- --ignored` in `Devkit/gpui` records ten seconds of a quiet tone on the default output and ten seconds of the default microphone. `LOOM_MICROPHONE_SMOKE=1` lets `MicrophoneTests` record ten seconds through the whole platform. All of them keep only the length and the loudness.

## Windows dictation

`Platform.current.speech` turns speech into text with the desktop dictation engines installed in Windows, so the audio stays on the computer. `supportedLocales` lists their languages. Without such an engine dictation is not supported. Dictation does not train the speech profile of the user. Every recognition runs its own SAPI recognizer on a thread of its own. It hears only the samples that the caller appends, and dictation never opens the microphone. Words arrive on the main thread while the audio comes in, and a pause ends the phrase and makes it final. At most 64 MiB of audio wait for the engine, about 11 minutes at 48 kHz. More than that ends the recognition with an error after the words before it.

`cargo test --features capture speech -- --ignored` in `Devkit/gpui` lets a voice of Windows say a sentence into memory and recognizes it. `LOOM_SPEECH_SMOKE` names a file with raw 16-bit mono samples at 16 kHz in which someone says "good morning", and `SpeechTests` sends it through the whole platform. `cargo test -p loom_win32_shell -- --include-ignored` checks the audio stream and that the recognizer does not adapt to the speaker. None of these tests makes a sound.

## Web pages

`Platform.current.webViews` opens web pages on Windows with the WebView2 runtime, which is part of Windows 11. It is `nil` when the runtime is missing. The rules are in `PlatformWindows`; here is the control behind them: `windows_shell/src/web.rs` holds it, `HostWebViews.swift` passes its events on, and `WebPane.swift` is the view that gives it a place in the window.

A page keeps its data in the `Web` folder of the app. A private one uses InPrivate mode. Pages with an own scheme have a folder of their own, because WebView2 fixes the schemes for each folder. Saved passwords, autofill, downloads, sign-in dialogs of servers and links into other programs are off. A page asks again for the camera and the microphone each time.

A click or Tab gives the keys to the page. Tab goes into the page when nothing in Loom has the focus, and comes back after the last field of the page. A press beside the page takes the keys back, and a page that had them gets them again when the window becomes active.

The handlers of the window hear a press anywhere in the page, also in a frame. On Windows it comes from `WM_PARENTNOTIFY`, so a script can't fake one.

The page is a child window, so it lies above everything Loom draws in its place, menus too. It has square corners. A page in a frame inside another frame can't send messages.

`WebViewTests` run the control with local pages from an own scheme and need no network.

On Linux the pages come from WebKitGTK in a program of its own, `loom-webkit` from `Devkit/webkit`. LoomDesktop starts it on the first use of `webViews` and talks to it over a socket pair, so it doesn't link GTK. The rules are in `PlatformLinux`, and `HostWebPage.swift` passes the events on. The program lies next to `LoomDesktop`, or `LOOM_WEBKIT` names it. Without it, or without WebKitGTK 4.1, `webViews` is `nil`. `package.sh` adds it when the WebKitGTK headers are there.

```sh
sudo apt-get install libwebkit2gtk-4.1-dev
cd Devkit/webkit && cargo build --release
```

The program draws a page off screen and sends the changed pixels. `gpui/src/desktop/webkit.rs` keeps the picture of each page, and `DesktopStage` draws it in the place of the `WebPane`, so Loom can draw over a page and clip it. The pointer, the wheel and the keys go back as events. When the program ends, its pages fail with an error, and the next page starts it again. A page keeps its data in `web` in the data folder of the app.

The popup of a `<select>` is a Loom menu with the chosen row over the field. Input methods and dead keys work as in Loom's own fields: the helper reports the caret of the focused field, the unfinished text is drawn there, and only the finished text goes to the page, so a page gets no `compositionupdate` events.

Pages run only in the sandbox of WebKit, which needs `bwrap` and `xdg-dbus-proxy` and a system that lets `bwrap` make user namespaces. Without them `loom-webkit` says so on standard error and ends, `webViews` is `nil`, and everything else works. Ubuntu 24.04 forbids user namespaces for programs without an AppArmor profile. To allow them for the pages, put this into `/etc/apparmor.d/loom-webkit`, with the path of your copy, and run `sudo apparmor_parser -r /etc/apparmor.d/loom-webkit`:

```
abi <abi/4.0>,
include <tunables/global>
profile loom-webkit /opt/LoomDesktop/loom-webkit flags=(unconfined) {
  userns,
}
```

Not there yet: Tab leaving the page after its last field, touch, files and pictures from the clipboard. A navigation in a frame is reported as one of the page. A page made with `enableLockdown` loads nothing, because WebKitGTK can't hold it to those rules.

`WebViewTests` in `LinuxPortalTests` need `LOOM_WEBKIT`, a display and the sandbox, `cargo test` in `Devkit/webkit` needs a display and the sandbox.

## Windows video and sound encoders

`Platform.current.makeH264Encoder` and `makeAACEncoder` use the encoders that are part of Windows. The Rust host loads Media Foundation from the system folder on first use, so the program also starts on an edition of Windows without it, where both encoders are not available. Frames are I420 pictures in a `WindowsVideoSample`, sound is float samples in a `PlatformAudioSample`. Nothing is written to disk.

Video is H.264 High without reordered frames, from 48 to 4096 pixels a side, with even sizes. It always runs on the processor. Windows does not write the color matrix into the stream, so `WindowsH264Stream` adds it to the decoder configuration. All frames of one encoder need the same colors. Sound comes out at 32, 44.1 or 48 kHz with one or two channels, from any rate between 8 and 192 kHz. It is always AAC-LC with 1024 frames in a packet. The lowest bit rate is 64 kbit/s, or 96 kbit/s for two channels at 44.1 and 48 kHz, where Windows would change to HE-AAC below that. Windows damages the first packet of a recording, so 1024 silent frames go before the sound and `primingFrames` tells the player to skip them.

`cargo test -p loom_win32_shell encoders` in `Devkit/gpui` encodes generated pictures and tones and decodes them with the decoders of Windows. `EncoderTests` go the same way through the whole platform.

## Text in pictures on Windows

`HostTextReader` reads text with the recognition that is part of Windows (`Windows.Media.Ocr`), for the `WindowsTextReader` of `PlatformWindows`. It gets grey pixels that are already decoded and never opens a file. It knows only the languages whose recognition is installed in the settings of Windows, the one of the user first, and reads nothing without one. Windows sometimes takes a small l for a capital I, or misses a picture with a single word. The picture stays on the computer.

`cargo test -p loom_win32_shell text` in `Devkit/gpui` draws words and reads them. `TextReaderTests` go the same way through `WindowsTextReader`. A language that is not installed is skipped.

## Windows Hello

`Platform.current.userVerification` installs `WindowsUserVerification`, and `Platform.current.biometricsAvailable` reads its current biometry availability. The Rust host reads availability from WinRT `UserConsentVerifier` and reads installed and enrolled biometric factors from the Windows Biometric Framework (`winbio.dll`). Verification prompts attach to the app's own foreground window through `IUserConsentVerifierInterop`, cancel through the underlying `IAsyncOperation`, and refuse to show over another program's window. All callbacks arrive on the main thread.

## Creating passkeys on Windows

`Platform.current.passkeys` installs `WindowsPasskeys`, and `register` opens the Windows passkey dialog (`webauthn.dll`) over the app's own foreground window. It never shows over another program's window. Cancelling answers the app at once and asks Windows to close the dialog. Windows 11 25H2 can leave it open until the person closes it, and the next request starts only after that. Signing in with a passkey is not connected yet, so `isAvailable` stays false. All callbacks arrive on the main thread.

## Windows notifications

LoomDesktop installs `WindowsNotificationCenter` as `Platform.current.notifications`. The Rust host shows, lists and removes toasts through WinRT. `WindowsPlatform.install(app:name:)` writes the app ID and its display name to `HKCU\Software\Classes\AppUserModelId`, so a program without an installer can show toasts under its own name. Clicks, buttons and replies arrive on the main thread while the program runs, from the popup and from the notification center. Windows hides a popup that is replaced on screen and does not show an unchanged toast again, so the host removes the old toast before it shows the new one.

Set `LOOM_NOTIFICATION_SMOKE=1` to run `NotificationTests` against real toasts on an unlocked Windows 11 desktop. The test posts them and answers through UI Automation, without keys or the mouse. It also opens the notification center, so leave the desktop alone until it finishes. `LOOM_NOTIFICATION_SHOT` names a PNG file for a picture of the first toast.

## Windows file previews

`Platform.current.filePreviews` installs `WindowsFilePreviews` backed by installed Windows Shell preview handlers (`IPreviewHandler`). The Rust host resolves a file's handler through `AssocQueryStringW` and starts it strictly out-of-process (`CLSCTX_LOCAL_SERVER`, through `prevhost.exe`) on a dedicated STA window thread, refusing directories, reparse points, UNC paths, alternate data streams and non-regular files and opening streams read-only. Like Explorer, it also refuses files that Windows marks as downloaded from the internet, because a preview of them can leak the user's NTLM hash. Escape or closing the preview window unloads the handler and ends the preview. When no preview handler is available, `WindowsFilePreviews` reveals the file in Explorer.

## Linux file panels and notifications

With the same PlatformServices package, LoomDesktop on Linux installs file panels backed by the FileChooser portal. The Rust host owns the D-Bus connection and checks every reply: the sender must own the portal's name, and a selection holds at most 4,096 `file://` URIs of up to 32 KiB each. Swift receives only the result. Without a session bus the installed panels stay in place.

System dialogs that don't name a window belong to the app window: file panels, opening links and files, location, shortcuts, keeping the display awake and previews. The host gets the name of the window when it opens, `x11:` with its number on X11 and `wayland:` with a handle from xdg-foreign on Wayland. A compositor without xdg-foreign shows them as separate windows.

`swift test --filter LinuxPortalTests` skips the native test by default. In a disposable X session with a portal, set `LOOM_PORTAL_SMOKE` to a program that operates the dialog. It receives the step name and the folder.

`Platform.current.application.keepDisplayAwake` asks the Inhibit portal to keep the session from going idle and closes that request when it is cancelled. If the portal restarts, the request is sent again.

Notifications go through `org.freedesktop.Notifications` in the same way. The host accepts signals only from the owner of that name, with at most 64 KiB of text each. `LOOM_NOTIFICATION_SMOKE` names a program that clicks, counts and replies to alerts for the native test.

Each alert names the desktop file of the app in the `desktop-entry` hint. After a click the server may send an `ActivationToken` first. The host keeps the token for 5 seconds, and the next `activate()` uses it up. On X11 the window manager gets the time of the click from it, on Wayland the compositor gets the token through `xdg_activation_v1`. Without it the desktop leaves the window behind the others and only marks it.

## Linux window activation

Tokens also come from the status icon (`ProvideXdgActivationToken`) and from the GlobalShortcuts portal (`activation_token`). GNOME Shell sends none to a search provider. A token of more than 1,024 bytes or with control characters is dropped.

In the other direction the host asks the Wayland compositor for a token when the app opens a link, a file, a folder or a preview, so that the other program can come to the front. The token names the last click or key press of the user in a window of the app, at most 5 seconds old. A compositor that doesn't answer within half a second is not waited for, and the link opens without a token.

`wayland_window` in `Devkit/gpui` holds the two calls that need the raw pointers of the window. The native test needs a session bus and a headless sway with `focus_on_window_activation focus`:

```sh
GPUI_TEST_ISOLATED_DISPLAY=$WAYLAND_DISPLAY dbus-run-session -- cargo test --features capture sway_tests -- --ignored
```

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

## Linux microphone

`Platform.current.captureDevices.startMicrophone` records 16-bit mono sound at 48 kHz through the PulseAudio protocol, which PipeWire answers too (`pipewire-pulse`). Only without such a server is the ALSA device opened directly. A server that refuses the program counts as a denial. The monitor of the speakers is never taken for a microphone, and a recording ends when its device goes away or the server moves it to another one. `PULSE_SERVER` may name local sockets, other addresses are skipped.

With `LOOM_MICROPHONE_SMOKE=/tmp/recording.raw` `MicrophoneTests` records ten seconds from the default microphone into that file.

## Windows camera

The desktop platform lists cameras through `WindowsCaptureDevices`. On start, a camera session resolves the selection to its original device link and opens a shared, video-only MediaCapture reader. The UI thread starts initialization. A worker waits for the result and reads CPU NV12 frames. Both desktop hosts deliver I420 planes, colour information, rotation and a monotonic timestamp to the session. Virtual cameras such as the one of OBS Studio are registered the old way, without such a link. For them the worker connects the camera's own DirectShow filter to a small sink, which keeps the newest NV12, I420, YV12 or YUY2 picture. Stopping a session drops its subscription even when called inside a frame callback.

`Platform.current.makeStoryCamera` and `cameraVideoRecorder` take photos and record stories from these sessions, with the rules of `PortableStoryCamera` and `PortableCameraRecorder`. `HostMovieWriter` writes an MP4 with the H.264 and AAC encoders of Windows. Every frame keeps its time, its color matrix and its range, and a turned camera gives an upright film. Width and height must be even. While 128 MB of frames wait for the encoder, further ones are skipped. A cancelled or failed film leaves no file. `videoMessageMovies` records round video messages through the same writer, and `HostMovieJoin` joins and trims their parts. Their sound comes from the same microphone as `startMicrophone`, and a film without a microphone is silent. `CameraLayer` shows the live picture as the `previewLayer`.

## Windows video files

`Platform.current.makeVideoEncoder` writes an MP4 with the H.264 or HEVC encoder of Windows, on the graphics card when that takes the size. Without a graphics card that encodes HEVC, an HEVC export fails. The frame rate is the step between the first two frames. A longer step repeats a frame, and frames that come faster are dropped. Width and height must be even.

`Platform.current.makeVideoEditSession` and `makeVideoFileExport` trim and crop a video for an avatar with the decoder and encoder of Windows. The session shows a video upright, so its `transform` is always the identity. `composition` takes a transform that moves, scales, mirrors or turns by quarters and keeps to the picture, and is `nil` for any other. `thumbnail` draws the frame at the exact time through the same transform. The export writes H.264 without sound, at the frame rate of the video and at most 30 frames per second. If the file is larger than `maximumBytes`, it is written again with a lower bit rate, and the export fails when that isn't enough. Frames and films keep the color standard and the range of the video. That is why both are made without the graphics card: Windows changes BT.709 colors when the card shrinks a picture. `play` reports the time without a picture, because `playbackLayer` is `nil`.

`next` is called on the queue of the caller, one picture ahead of the encoder. The answer comes on the same queue once the file is closed. A cancelled or failed export removes its file, and a file that is already at the path stays as it is.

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

## Linux fingerprint reader

LoomDesktop on Linux also installs fingerprint checks through [fprintd](https://fprint.freedesktop.org) as `Platform.current.userVerification`. Without a system bus, fprintd, a reader or an enrolled finger no biometrics are offered.

A result counts only if the owner of fprintd's name sends it for the reader that is being checked, after it accepted the start of this check and before the check is stopped. A match from another process or from an earlier check is dropped. Every call is answered once: by fprintd, at once when fprintd ends, or as refused after 10 seconds. A reader that is claimed only after that, or that reports `verify-disconnected`, is released, so that other programs can use it.

For the native test, set `LOOM_FPRINT_SMOKE` to a program that operates a reader with one enrolled finger. libfprint's virtual device is enough. The program receives `match`, `wrong`, `retry`, `error` or `unplug` and does it when the reader waits for a finger. `restart` ends fprintd and starts it again. `reader` prints `free` when the reader can be claimed, or `gone` without a reader.

## Linux displays

LoomDesktop also installs the monitors of the session as `Platform.current.screens`. The Rust host reads them from `wl_output` and `xdg_output` on Wayland and from RandR 1.5 on X11, and `LinuxDisplayLayout` maps them to screens. A fractional Wayland scale comes from the logical size. X11 has one scale for all monitors, chosen the way GPUI chooses it. Its work areas come from `_GTK_WORKAREAS_D<n>`, or from `_NET_WORKAREA` with a single monitor. Wayland reports no work area and no primary monitor.

`observeParameters` reports a burst of changes once, after 100 ms, and only if the screens differ. `--verbose` prints the screens at startup and after each change. For the native test, set `LOOM_MONITORS_SMOKE` to the expected monitors, such as `DP-1 0,0 2560x1440 @1.5 60`.
