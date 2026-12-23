# Surfaces and effects

Corners, borders, shadows, gradients, blur, masks, shaders, transforms, blend modes, backdrops, glass, particles and replicas. Read it when a view needs more than a background colour; colour tokens are in the `theme` topic.

[Rules](#rules) · [Corners, borders and shadows](#corners-borders-and-shadows) · [Gradients](#gradients) · [Blur, masks and shaders](#blur-masks-and-shaders) · [Transforms and blending](#transforms-and-blending) · [Backdrops and glass](#backdrops-and-glass) · [Emitters and replicas](#emitters-and-replicas)

## Rules

1. `background` fills the view's frame, padding included; `cornerRadius` rounds the fill, the border and the shadow; `clip()` also clips the children.
2. Effects apply to the view and its children together; they do not change layout.
3. Every effect animates with the view's `.animation` or an animated update, like any other property (the `animation` topic).
4. Colours are theme tokens or literals with `opacity:`, `light:` and `dark:` (the `theme` topic).
5. Native views (text fields, hosted media) are not part of a view's rendered content: shaders, masks and blur do not reach them.
6. Exact formulas of these effects are in the `effect-metrics` topic, host hooks in the `hosting` topic.

```loom
VStack(spacing: 12) {
    Text("Card").padding(16).fillWidth().background(.card).cornerRadius(12).shadow(color: .black, radius: 8, y: 2, opacity: 0.12)
    HStack { Text("12").font(.caption).bold().color(.white) }.padding(h: 6, v: 1).background(.red).cornerRadius(9, curve: "drawn")
    Rect().gradient(colors: ["accent", "purple"], angle: 90).frame(height: 60).cornerRadius(12)
    Spacer()
}.padding(16).background(.groupedBackground)
```

## Corners, borders and shadows

### cornerRadius, clip

`cornerRadius(n)` (`radius`, `corner`) rounds the view; `clip()` clips its children to the rounded bounds.
- `cornerRadius(topLeading: 6, topTrailing: 6)` rounds only some corners (`topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`; the others take the plain radius, else 0): `.cornerRadius(18).cornerRadius(bottomLeading: 4)` is a bubble with a tail corner. The labelled form is the `corners` property.
- `curve: "continuous"` uses the continuous (squircle) corner curve.
- `curve: "drawn"` draws the filled box as a bitmap whose edges match a filled Core Graphics path, for count badges. Put the background and the drawn corner on a container around the text, as in the example above: on a `Text` itself the fill is not drawn.
- `curve: "path"` rounds with a path even when the radii are equal; its radii are scaled down together only when two corners of one side need more than the side.

### border, borderColor, borderWidth

`border(.token, width)`, or `borderColor`/`borderWidth`; `border()` alone is 1 px in `separator`. Per side: `border(.blue, leading: 4)`, `border(.separator, top: 1, bottom: 1)` (the `borderSides` property), drawn inside the frame. Dashed: `border(.separator, 1, dash: [4, 2])`, following `cornerRadius`.

### shadow, opacity

`shadow(radius)` (`shadow()` is 6) and `opacity(0…1)`. `shadow(color:, radius:, x:, y:, opacity:)` sets the whole shadow (`shadowStyle`; defaults black, radius 6, y radius / 3, opacity 0.18). The shadow follows the rounded rect; `path: false` follows the content's shape instead (a glow).

## Gradients

### gradient

`gradient(colors: ["accent", "purple"], angle: 90, stops: [0, 1], type: "linear" | "radial" | "conic")`

Fills the background with a gradient, following `cornerRadius`. `angle` is in degrees (0 = left to right, 90 = top to bottom); `start: [x, y], end: [x, y]` give the axis in unit coordinates instead (`start: [0, 1], end: [1, 0]` runs corner to corner whatever the aspect ratio). `locations:` is an alias of `stops`.
- `type: "radial"` centres the ellipse on `start: [x, y]` (default `[0.5, 0.5]`) and reaches the last colour at `end: [x, y]` (default `[1, 1]`), with Core Animation radial semantics: the radii are `end - start` on each axis in unit coordinates, so `start: [0.46, 0.43], end: [0.98, 0.94]` is an off-centre glow.
- `type: "conic"` turns around `center: [x, y]` from `startAngle` (radians).
- `type: "shimmer"` with `colors: [base, shine]` is a loading shimmer: a band sweeps across the view, in step with every other shimmer; `within: [w, h], at: [x, y]` lets separate skeleton blocks share one sweep.
- `type: "wallpaper"` with four colours and `phase:` is an animated wallpaper gradient that morphs when `phase` changes.
- `space: "name"` samples colours a host supplies (the `hosting` topic).
- Colours, stops and the conic angle animate with the `gradientColors`, `gradientStops` and `startAngle` keyframe tracks (the `animation` topic).

## Blur, masks and shaders

### blur

`blur(radius)` blurs the view and its content. A changed radius animates with the view's `animation(…)`, springs included: `.opacity(on ? 1 : 0).blur(on ? 0 : 5).animation(.smooth)`.

### mask

`mask("circle")`, `mask("capsule")`, `mask(image: "name")` keeps only the inside of the shape or the image's alpha; `mask("")` removes it.
- `mask(path: d, stroke: w, cap: "round")` keeps an SVG path in the view's own points (not fitted to the frame), stroked or filled; `fillRule: "evenOdd"` with an outer rect cuts a hole. Its path and width animate with the `path` and `lineWidth` keyframe tracks.
- `mask(path: d, outline: [2.8, 1.3], join: "round", cap: "round", fillRule: "evenOdd")` fills the outlines of the path stroked at each width, as one shape: with even-odd the two widths leave the ring between them. It replaces `stroke`.
- `mask("shimmer")` sweeps a bright band over text ("thinking"); `mask("thinking")` and `mask("pending")` are softer sweeps for pending values.

### mask (subtree)

`mask { views }` masks the view with the alpha of a whole subtree laid out in the view's frame; modifiers after it apply to the masked result.

### shader

`shader("name", a, b, …, animated: true)` (also `colorEffect`, `distortionEffect`, `layerEffect`) runs a Metal function over the view's rendered content. Up to 8 arguments: numbers, colour tokens or lists of up to 4 numbers; a change redraws without layout.
Built-ins: `identity`, `grayscale(amount)`, `tint(color, amount)`, `shimmer(color, width, period)`, `wave(amplitude, wavelength, speed)`, `ripple([x, y, 1], amplitude, frequency, decay, speed, period)`, `pixellate(cell)`, `mosaic([columns, rows], step, [coarse, fine], [x, y])` (a cell-by-cell staged reveal, the `shaders` topic), `glow(color, radius, strength)`, `noise(amount)`.
`scatter(…)` is built in too: blocks that fly off in a sweeping front ("Scattering blocks" below).
`animated: true` gives the function a running `time`. App documents can write their own (the `shaders` topic). Without Metal the plain view shows.

### stroke

`stroke(start: 0, end: 1)` draws only that part of a `Path`'s stroke (animate `end` to draw a line); `dash([on, off])`, `lineCap("butt"/"round"/"square")`, `lineJoin("miter"/"round"/"bevel")` and `fillRule("nonZero"/"evenOdd")` style it. With an animation a new path of the same commands morphs into place.

### rasterize

`rasterize(true)` draws an `Svg` as one cached bitmap, `rasterize(false)` as shape layers; by default small solid drawings are layers and the rest bitmaps.

### pathData

`pathData` is the path of a `Path`, set by its first argument; `svg` is the compiled drawing of an `Svg`.

## Transforms and blending

### transform

`transform(matrix: [a, b, c, d, tx, ty])` (affine) or 16 numbers (a 4×4 matrix, row by row) applies a matrix before offset, scale and rotation. `anchor(x: 0…1, y: 0…1)` or `anchor(.leading/.top/.topLeading/…)` is the point scale and rotation happen around.

### alphaMorphology

`.alphaMorphology(radius: 3, blur: 1, threshold: 0.5, softness: 0.05, color: "white")` turns the composited alpha of the element and its children into a coloured silhouette.

- `radius`: points; positive dilates, negative erodes.
- `blur`: Gaussian radius in points, applied after the radius.
- `threshold` (optional) and `softness`: the coverage cut and the width of its linear ramp (default one 8-bit level).
- `invert: true` reverses the coverage within the filtered extent.
- The element is rasterized: Core Animation keeps the filtered silhouette as a bitmap while only transforms change (its own or an ancestor's, as a pointer tilt or parallax), and redraws it when something inside changes.
- Leave padding around the artwork for the growing edge, and place the original artwork above the silhouette for a selection outline. `.shadow(..., path: false)` adds an alpha-derived shadow.

```loom
ZStack { Circle().frame(width: 24, height: 24).fill("red") }
    .frame(width: 48, height: 48)
    .alphaMorphology(radius: 3, blur: 1, threshold: 0.5, softness: 0.05, color: "white")
    .shadow(color: "black", radius: 2, y: 1, path: false)
```

### pointerTransform

`.pointerTransform` moves layers with the pointer at display rate, without layout or document updates.

- `reference`: the ID of an enclosing element whose bounds map the pointer to -1…1; without it the element uses its own bounds.
- `pitch`, `yaw`: rotation in degrees at the edges. `perspective`: eye distance in points.
- `translateZ`, `scale`: values reached at full hover. `parallaxX`, `parallaxY`: per-layer translation in points.
- `shaderArgument`: writes (horizontal, vertical, hover, roll) into one of the element's eight shader arguments.
- `shaderFps`: at most this many shader argument writes, and so redraws, a second while the pose moves, for a shader whose look changes little between display frames; the settled pose is always written. Without it the argument follows every display frame.
- `colors: [c0, c1, …]` with `colorAxis: 0` (horizontal, the default) or `1` (vertical): sets the element's background to the entry that the pointer position picks along that axis, -1 the first and 1 the last, rounded to the nearest.
  - A flat colour that follows the pointer needs no shader and no document update.
  - The colours resolve when the table is bound; an entry that is not a colour turns the table off.
  - Leave `.background` off the element: the table owns it.
- `origin: [x, y]`: the point the perspective converges on, in unit coordinates of the element (default the centre). `[0, 0]` projects from the top-leading corner, as a layer whose anchor is its corner does.
- `fit: true`: scales the posed element about its centre so its projected corners stay within its own width.
- `thickness`: the depth of a card in points. Its back edge shifts by the rotated depth; `fit` keeps the shifted edge inside the width too. `shift: true` moves the element by that shift (the visible edge under the face), and `shiftOpacity: px` shows it only while the shift is longer than `px` device pixels.
- `rotate`: degrees about the view axis at the horizontal edge. `raw: true` drives `rotate`, the parallax and `shaderArgument` with the pointer position before the hover ramp; pitch and yaw always follow the ramp.
- `roll: radians`, `suspended: bool` and `frozen: bool` are driven by state, and changing them keeps the pose and its motion:
  `.pointerTransform(reference: "card", pitch: 6, yaw: 6, perspective: 800, roll: sway, suspended: selected != nil, frozen: offscreen)`.
  - `roll` adds to the yaw of an element with a `yaw` and turns its perspective on fully; it is added to a roll the host sets, and the sum stays within ±π.
  - `suspended: true` lets the element return to rest and ignore the pointer until it is false again.
  - `frozen: true` holds the pose where it is and asks for no frames; the roll still applies. Setting it back moves the element toward the latest pointer.
  - They act on the element they are written on, so give every layer of one card the same values.
- A host adds a roll to every binding whose `reference` has an ID with `LoomView.setPointerRoll(radians, reference: id)`: the roll adds to the yaw of bindings with a yaw and turns their perspective on fully, as a spinning object on a card sways it.
  - While pointer frames run, a new roll is applied once with the next frame, together with the pose and under the `shaderFps` cap; at rest it is applied at once.
  - `LoomView.pointerState(of: id)` reads the applied pitch, yaw, hover and roll, and `observePointer` runs after every pointer frame.
  - `LoomView.suspendsPointerTransforms = true` lets every binding return to rest and ignore the pointer until it is set back, for a host that drags something over the card.
  - `LoomView.freezesPointerTransforms = true` holds every pose where it is and stops the frames. The pointer is still recorded, and setting it back moves every binding toward the latest pointer, for a card that scrolls fully out of view.
  - A native view that follows ancestor transforms is projected flat (its transform has no z), so it keeps its place among its siblings. The rounded clip of an ancestor is cut from the ancestor's unposed frame, which the native's transform then carries.
- A `.transform(matrix: …)` on the same element composes after the pointer transform.
- A hosted `Media` view whose control sets `followsAncestorTransforms` takes the 3D transforms of its ancestors, pointer frames included, so native content tilts with the Loom card around it; put `.pointerTransform` parallax on a container around the `Media`.

```loom
ZStack {
    Rect().fill("blue").frame(width: 100, height: 64)
        .pointerTransform(reference: "tile", pitch: 6, yaw: 6, perspective: 800)
    Text("Title").pointerTransform(reference: "tile", parallaxX: 4, parallaxY: 4)
}.frame(width: 100, height: 64).id("tile")
```

While hovering, the pose follows the pointer by 20% per 60 Hz frame. On exit a critically damped spring returns it to rest; `returnSpring` sets its response in seconds, and 0 selects an exponential return of 10% per 60 Hz frame. The driver stops at rest. Reduce Motion turns the pointer contribution off; the element's own transform still applies.

### hitShape

`hitShape("circle")` makes a view take the pointer only inside the circle inscribed in its frame (centred, as wide as the shorter side), for the cursor, hover, taps, presses, drags, menus and click routing to native views. A point in a corner reaches what lies below the view.

    Rect().frame(width: 84, height: 84).hitShape("circle").cursor("openHand").onDrag { move(dx, dy) }

It shapes only the view it is written on: children keep their own hit areas, and a hosted native view keeps its own. `"rect"` is the default, so the shape can follow state: `hitShape(round ? "circle" : "rect")`. A `Media` element whose hosted layer adopts `LoomHostedHitShape` takes the pointer only where the layer's `takesPointer(at:)` says (the `hosting-windows` topic).

### rotation3D

`rotation3D(angle, axis: "x"/"y"/"z", perspective: 500)` rotates in 3D after offset, scale and `rotation`; `perspective` is the eye distance in points (0 = none).

### backface

`backface(false)` hides the view when it is turned away (the faces of a flipped card or a cube); `backface(true)` shows the mirrored back.

### cube

`cube(progress: p, direction: "right"/"left", settle: true)` on a container with two children (the outgoing face, then the incoming one, each with `backface(false)`) turns a cube between them; `progress` 0…1 follows a drag, and with `settle` a change to 0 or 1 animates.
`box: [x, y, w, h]` (in the container's points) turns the cube about that box instead of the container: faces larger than the cube, such as full-window pages around a centred card, turn about the card. A face that is a hosted `Media` turns with the cube too: its native view takes the face's projection, opacity and settle on its own layer and keeps its unturned slot frame.

### blend

`blend("multiply")` composites the view onto what is behind it: `multiply`, `screen`, `overlay`, `darken`, `lighten`, `colorDodge`, `colorBurn`, `softLight`, `hardLight`, `difference`, `exclusion`, `hue`, `saturation`, `color`, `luminosity`, `linearBurn`, `linearDodge`, `plusL`, `subtract`, `divide`, `sourceAtop`, `sourceIn`, `sourceOut`, `sourceOver`.

In a `LoomContextInk` bitmap, `.blend("destinationOut")` erases earlier pixels with the alpha of a `Path` fill or stroke, or a solid `Circle` or `Rect`. A round stroke follows the pointer and later marks paint normally. `.blend("copy")` on a `Path` replaces what is under the mark instead of blending with it, so a translucent pen never darkens where it crosses earlier paint.

```loom
Path("M4 4 Q12 8 20 4").contentMode("original").border("#000000", width: 4)
    .lineCap("round").frame(width: 24, height: 16).blend("destinationOut")
```

For incremental painting, prepare only the new marks with the same canvas bounds. Call `ink.renderedImage(scale: scale, over: previous)` outside the frame commit. Pass nil for the first frame. The result is a new bitmap and the previous image stays available for undo. A pixel size mismatch returns nil. Replay the full drawing after changing scale or size.

`.blend("plusL")` applies Core Animation's plus-lighter operation to colour and alpha. Use it for additive light over a translucent background.

Core Animation's own operations are `plusL`, `plusD` and the `BlendMode` names (`screenBlendMode`, `multiplyBlendMode` and the other modes above except the `source` ones). They blend gamma-encoded colour like native AppKit layers and `CGContext`, and reach everything drawn behind the view through plain containers.
The short names use Core Image: they blend in linear light, and their container renders as a group, so they blend only with what is inside that container.

```loom
ZStack {
    Rect().fill("#267FA0").frame(width: 120, height: 80)
    Circle().fill("#FF9944").opacity(0.45).frame(width: 40, height: 40).blend("plusL")
}
```


### hardEdges

`hardEdges()` turns edge antialiasing off for the view's own layer, so a view that slides to a fractional position keeps hard edges.

### preventsCapture

`preventsCapture()` (or `preventsCapture(cond)`) hides the view from screenshots, screen recordings and window captures while it looks the same on screen, for protected content.

## Backdrops and glass

### backdrop

`backdrop(blur: 20, saturation: 1.8, brightness: 0)` blurs and tints what is behind the view, inside its bounds. `backdrop(material: "window", tint: "#00000040")` uses a system material instead: `"window"`, `"hudWindow"`, `"titlebar"`, `"menu"`, `"popover"`, `"selection"`, `"light"`, `"dark"`, `"ultraDark"`.
`followsWindow: true` shows the flat inactive look while the window is not key (see the `effect-metrics` topic).
`backdrop(material: "menu", blending: "behindWindow")` blurs what is behind the window (the desktop, other apps) instead of the window's own content: the material is cloned from a `.behindWindow` `NSVisualEffectView` with its whole layer group (the window-server-aware backdrop and its tone layers), and `tint` defaults to clear.
The host window must be non-opaque with a clear background (a borderless transparent panel) and the view a clear `backgroundToken`. It combines with `cornerRadius`, `.mask { … }` (a bar plus a tail circle), `tint` and `shadow`; `followsWindow` and reduced transparency apply. Without a behind-window backdrop to clone the within-window one is used. The default `blending` is `"withinWindow"`.

`backdrop(material: "variableBlur", blur: 1, fade: "bottom", edgeSize: 80)` blurs fully and fades to none over the last `edgeSize` points (a bar over scrolling content).

### glass

`glass(radius: 20, tint: "accent@0.3", appearance: "dark", shadow: true, border: true, interactive: true, clip: true)` puts liquid glass behind the view's children.
On macOS the host chooses who draws it, once, at setup. The markup and the look stay the same.
- By default it is the system's glass, where the system has one.
- `LoomGlassSetup.use(.metal)` draws Loom's own glass with Metal. The environment variable `TG_LOOM_GLASS_BACKEND=metal` (or `TG_LOOM_METAL_GLASS=1`) does the same.
- `LoomGlassSetup.use(.gpui)` draws Loom's own glass with GPUI, as `TG_LOOM_GLASS_BACKEND=gpui` does. It needs `LoomGPUI.bundle` in the app's `PlugIns` folder, or pass one: `use(.gpui, gpui: bundle)`. Build it with `bash Devkit/gpui/build.sh release`.
- Call `use(.gpui)` when the app launches: Loom then compiles the shaders on a background queue, so the first glass does not wait for them. With the environment variable alone the bundle loads at the first glass, which compiles them itself.
- `LoomGlassSetup.activeBackend` tells which one draws. Without the bundle that is `.metal`, and the log says so.

"The Metal glass" below means Loom's own glass, with either backend.
- `radius: 999` is a capsule. `tint` replaces the default tint; `appearance` forces `"light"`, `"dark"` or `"chrome"`.
- `interactive: true` springs and stretches the glass toward the pointer while pressed; `ancestorPress: true` lets a larger tappable parent drive it. With the Metal glass (`TG_LOOM_METAL_GLASS=1`) it presses as on macOS instead: the glass scales by about 2.5 pt with a spring and a glow follows the pointer, with no stretch.
- A glass view never clips its children; `clip: true` clips the glass itself.
- With the Metal glass a `Path` glass gets a distance field, so its rim, refraction, highlight and shadow follow the path.
- `contentLensing: true` (Metal glass) refracts the view's own children at the rim, as `glassForeground` does natively: they are drawn into the glass and clipped to its shape.
- On a `Path`, the glass takes the path's shape: a bubble with a tail is one glass shape, `.border` strokes its outline and `.shadow` follows it. A changed path animates with the view's `animation(…)`: the shape animates and the glass under it keeps the larger size until the animation ends instead of resizing every frame.
- `look: "baked"` draws a static bitmap instead of live glass, for many small shapes (pills, badges).
- The host draws the glass; without one (in tests and shots) it is drawn in software.

### glassGroup

`glassGroup(spacing: 0)` hosts the `.glass` views inside one shared glass container, one backdrop pass for all of them. `spacing: 0` keeps the shapes separate; a positive spacing lets nearby shapes blend and merge. Members must be free of clipping, masks, transforms and opacity between them and the group (the `hosting` topic has the full rules).

## Emitters and replicas

### particles

`particles(birthRate:, lifetime:, velocity:, direction: -90, emissionRange:, scale:, alphaSpeed:, color:, image:, size: 8, x: 0.5, y: 0.5, shape: "point" | "line" | "rectangle" | "circle", cells: [[…], …])` emits particles from the view (angles in degrees, `x`/`y` as fractions of the frame, no `image` = a soft dot);
`cells` gives several particle kinds. The other `CAEmitterCell` names (`lifetimeRange`, `velocityRange`, `spin`, `spinRange`, `scaleRange`, `scaleSpeed`, `alphaRange`, `xAcceleration`, `yAcceleration`, `colorRange`, `width`, `height`, `mode`, `renderMode`) are accepted too.
`playing: false` sets the birth rate to 0 without rebuilding cells. Live particles finish their lifetimes and fade out. `playing: true` resumes emission. A one-shot emitter bursts again for its `duration`. Changing only `playing` never restarts the emitter.
Changing only `x`, `y`, `width` or `height` moves the origin of new particles without moving existing ones. This lets an emitter follow a playhead every frame.
`particles(style: "spoiler", revealed: r)` is hidden-media dust that fades out when `revealed`. Untrusted documents keep at most 300 live particles. A native host shows the same dust with the public `LoomMediaDustLayer`: `layout(in:particles:)`, `cut(_:)` for holes, `setRevealed(_:animated:)` and `windowFrozen`.

### replicate

`replicate(count:, x:, y:, rotation:, scale:, delay:, opacity:)` repeats the view's content `count` times, each copy moved, rotated and scaled from the previous one; `delay` offsets each copy's animations (spinners, waves).

## Scattering blocks

`layerEffect("scatter", …, animated: true)` splits the view into square blocks and moves each block on its own path: a front sweeps over the view, and each block it reaches leaves its place, flies with a push, a wind and drag, sways, shrinks or grows and fades. Before the front a block stays in place, so at 0 s the view looks plain.

It draws only the blocks with content, and nothing outside the view's bounds: give the view room around the content for the blocks to fly into.

Every argument is a list; a missing value or 0 takes the default.

| # | Argument | Meaning |
|---|---|---|
| 1 | `[block, seed, most]` | Block side in points (2). The seed picks the random paths (0: one from the grid). At most `most` blocks (65,536, or 1,048,576 in app documents); past it the blocks get larger. |
| 2 | `[sweep, ragged, jitter, sway]` | Seconds the front takes to cross the view (0: every block leaves at once). `ragged` bends the front with noise and `jitter` spreads single blocks, both as shares of the crossing. `sway` is a wobble in points that grows over a block's life. |
| 3 | `[dx, dy]` or `[x, y, 1]` | The front's direction ([1, 0]: left to right), or its origin in points for a front that grows from that point. |
| 4 | `[kick, floor, bx, by]` | The push in points per second in a random direction, at least `floor` (0…1) of it, plus `[bx, by]` times the push. From an origin, `bx` pushes outwards. |
| 5 | `[wx, wy, spread, drag]` | Wind in points per second², varied by `spread` (0.8: 0.6…1.4 times). From an origin, `wx` blows outwards. With `drag` a block reaches the wind's speed divided by `drag` instead of speeding up for ever. |
| 6 | `[shortest, longest, fade, ease]` | Life in seconds (0.5), random between the two. The block fades from `fade` (0…1) of its life to the end. With `ease` a block speeds up from rest over that many seconds. |
| 7 | `[from, to, glow, until]` | The block's scale at the start and end of its life (1 and 1), and a brightening `glow` that fades by `until` of its life. |
| 8 | `[specks, seconds]` | The share of blocks that only shrink and fade in place, within about `seconds`. |

```loom
state since = 0.0
ZStack { Image("card").frame(width: 280, height: 120) }.padding(60)
    .layerEffect("scatter", [1], [0.8], [1, 0], [60, 0.5], [0, -240], [0.35, 0.75, 0.75, 0.35], animated: true, clock: ["since": since])
```

A block's path is a formula of the time, so a frame costs the same at any moment and a clock with `since` can start or skip anywhere. Swap the effect for nothing when the last block's life is over: the shader keeps asking for frames while it is shown.
