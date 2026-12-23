# Shaders

Metal fragment functions that run over a view (`.shader`, `.colorEffect`, `.distortionEffect`, `.layerEffect`) or generate one (`MetalView`). Arguments bind to state: a change redraws the shader and never relayouts.

```swift
Text("Sale").padding(8).background(.accent).cornerRadius(8).colorEffect("shimmer", "#FFFFFF", 40, 2, animated: true)
MetalView("aurora", "accent", "#FF2D55", "#34C759", 0.5, animated: true).frame(width: 240, height: 120).cornerRadius(16)
```

## Trust

| Document trust | Shaders it may use | Numeric arguments | GPU budget per frame |
|---|---|---|---|
| `app` (screens the host ships, or a folder the host runs at app trust) | The 17 built-ins, its own `shader` blocks in Loom shader or full Metal, and shaders the host registers from a package | Not clamped | 8 ms |
| `user` (overrides, agent documents) and `untrusted` (third-party widgets) | The 17 built-ins and its own `shader` blocks written in Loom shader | Clamped to ±64 | 2 ms |

- A `shader` block is written in **Loom shader**, a safe subset of Metal Shading Language (below), or in full Metal. The compiler tries Loom shader first. A block outside it needs `app` trust; below it the block is a compile error at the first construct outside the subset.
- Full Metal needs `app` trust at compile time and at render time, and so does a call to a name that is neither a built-in nor a block of the document.
- A shader that goes over its budget three frames in a row is switched off and the plain view is shown.
- With no Metal device, or an unknown name at run time, the view is drawn plain. The exception is `.layerEffect("identity", passes:)` with only `blur` passes: without Metal it is blurred on the CPU off the main thread, with the same `within`, `edge` and `linear` results.
- On LoomDesktop (Linux and Windows) a `MetalView` whose block is Loom shader is drawn on the CPU from the same program: at most 384 pixels on its longer side, or 128 while it animates, scaled up to the view. A `LOOM_MATERIAL` in Loom shader shades the CPU scene renderer once per vertex and the colours are blended across each triangle, so keep the colour detail in the geometry there. Effects (`.colorEffect`, `.layerEffect`, `.distortionEffect`) of your own are not drawn on LoomDesktop yet.

## Built-in shaders

| Name | Use with | Arguments |
|---|---|---|
| `identity` | `.shader` | none |
| `grayscale` | `.colorEffect` | amount 0…1 |
| `tint` | `.colorEffect` | colour, amount |
| `shimmer` | `.colorEffect`, `animated: true` | highlight colour, width, period |
| `noise` | `.colorEffect` | amount |
| `wave` | `.distortionEffect`, `animated: true` | amplitude, wavelength, speed |
| `ripple` | `.layerEffect`, `animated: true` | `[x, y, 1]` origin, amplitude, frequency, decay, speed, period |
| `pixellate` | `.layerEffect` | cell size |
| `mosaic` | `.layerEffect`, `animated: true` | `[columns, rows]`, stage seconds, `[coarse, fine]` divisors, `[x, y]` block offset (below) |
| `glow` | `.layerEffect` | colour, radius, strength |
| `scatter` | `.layerEffect`, `animated: true` | blocks that leave in a sweeping front and fly by a formula (below) |
| `aurora` | `MetalView`, `animated: true` | three colours, speed |
| `gradient` | `MetalView` | two colours, angle in degrees |
| `meshGradient` | `MetalView`, `animated: true` | four colours, phase offset, `[brightness, saturation, white]`, `[x, y, w, h]` canvas (below) |
| `blob` | `MetalView`, `animated: true` | colour, `[seed, points, radius, wave]`, `[layers, inset, alpha]` (below) |
| `atlas` | `MetalView(instances:)` | optional tint colour |
| `quad` | `MetalView(instances:)` | colour |

## Writing your own

Put a `shader` block at the top level of the file, next to components. Write the function with one macro, named like the block:

```
shader glowPulse """
LOOM_COLOR_EFFECT(glowPulse) {
    half4 tint = loom_color(u.args[0]);
    return color + tint * half(0.3 + 0.2 * sin(u.time * 3)) * color.a;
}
"""

Text("Premium").padding(8).background("accent").cornerRadius(8).colorEffect("glowPulse", "#FFD60A", animated: true)
```

| Macro | Body parameters | Returns | Use with |
|---|---|---|---|
| `LOOM_COLOR_EFFECT(name)` | `position`, `color` (the content pixel), `u` | `half4` | `.shader`, `.colorEffect` |
| `LOOM_DISTORTION_EFFECT(name)` | `position`, `u` | `float2`: where to sample the content | `.shader`, `.distortionEffect` |
| `LOOM_LAYER_EFFECT(name)` | `position`, `layer` (`layer.sample(p)`), `u` | `half4` | `.shader`, `.layerEffect` |
| `LOOM_FILL(name)` | `position`, `u` | `half4` | `MetalView` |

- `position` is in points from the top-left corner. `u.size` is the view size in points, `u.time` the seconds since the shader started (it advances only with `animated: true`), `u.scale` the backing scale.
- `u.args[i]` is argument `i` as a `float4`: a number is `(v, 0, 0, 0)`, a list `(a, b, c, d)`, and a colour token is straight RGBA. `loom_color(u.args[i])` premultiplies it. `loom_arg(u, i, fallback)` reads a number, using the fallback for 0.
- Return premultiplied colours. A block may hold helper functions and several macros; only the one named like the block is callable from Loom.
- A host can also register shaders from a `.metal` file in a Swift package (`LoomShaders.register(bundle: .module)`), written with the same macros from `LoomShaderHeader.metal`. They work in documents rendered at app trust.

## Loom shader

Loom shader is the part of Metal Shading Language that also compiles to WGSL (GPUI on Linux) and can be checked to be safe, so a document of any trust may carry it and it draws the same on every renderer. The examples above are all Loom shader. The compiler checks it and generates the Metal and WGSL itself; it never passes the text through.

| Allowed | Notes |
|---|---|
| `float`, `half`, `int`, `uint`, `bool`, their 2–4 vectors, `float2x2`/`float3x3`/`float4x4` | `half` types compute as `float` |
| Local and `constant` arrays of up to 256 values: `const float stops[3] = {0, 0.5, 1};` | Indexes are clamped to the array |
| Helper functions declared before use, taking values and returning one | No recursion, no `void`, no `&`/`thread`/`device` parameters; a parameter of type `LoomShaderInputs`, `LoomContent`, `LoomInstance`, `LoomSurface` or `constant LoomUniforms &` passes that value through |
| `if`/`else`, `? :`, `for (int i = A; i < B; i++)` with constant `A`, `B` and step, `break`, `continue`, `return` | A loop runs at most 1,024 times and nested loops 65,536 in all; for a bound known only at run time loop to a constant maximum and `break` |
| Arithmetic, comparisons, `&&` `\|\|` `!`, integer `%` `&` `\|` `^` `~` `<<` `>>`, swizzles (`.xyz`, `.rgba`, assigned as `c.rg = …`) | Integer division by zero gives the dividend, shifts use the low 5 bits |
| `abs sign floor ceil round trunc fract sqrt rsqrt exp exp2 log log2 sin cos tan asin acos atan atan2 sinh cosh tanh pow fmod mod min max clamp saturate mix step smoothstep fma length distance dot cross normalize reflect refract faceforward radians degrees transpose determinant fwidth dfdx dfdy select` | `mod` is floor-based like GLSL, `fmod` truncates like C |
| `u.size`, `u.time`, `u.scale`, `u.targetSize`, `u.args[i]`, `loom_color(…)`, `loom_arg(u, i, fallback)`, `inputs.sample0/1(uv[, lod])`, `inputs.source(p)`, `layer.sample(p)`, `instance.…`, `surface.…`, `M_PI_F` | As in the tables above |

Anything else is outside the subset: `#include` and `#define`, pointers and references, `device` and `threadgroup` memory, structs, `while`, `switch`, `discard_fragment`, `as_type`, Metal library calls not in the list, and textures other than the bound inputs. Below `app` trust the compiler names the first one and its line.

## What the compiler checks

- The block defines `LOOM_…(name)` for its own name. A Loom shader block holds exactly that entry, plus helpers and constants.
- The kind matches the call: `MetalView` needs `LOOM_FILL`, `.colorEffect` needs `LOOM_COLOR_EFFECT`, and so on. `.shader` takes any effect.
- A call passes no more arguments than the body reads (`u.args[i]`, `loom_arg(u, i, …)`). A literal number can't go where the body reads `loom_color(u.args[i])`, and a colour can't go where it reads a number.
- Loom shader is type-checked like Metal, with the same implicit conversions; the error names the line in the `.loom` file.
- Full Metal source compiles: `loom_check` and `loomc` report the first Metal error at its `.loom` line.

## How it ships

- `loomc` compiles the blocks ahead of time with `xcrun metal` and `metallib` and embeds the library in the `.loomb`, so a document shipped this way compiles nothing at run time.
- A document that carries only source (an app-trust development override) compiles it at load through Metal's out-of-process compiler. The view is plain until the library is ready.
- Each document has its own library, so two documents may use the same shader name.

## Pitfalls

- `u.time` stays at 0 without `animated: true`.
- Shader arguments jump to new values unless the call has `animatesArgs: true`; then, under the view's `.animation`, numbers and colours move along its curve.
- Animated shaders tick only while their window is visible, and pause when occluded, in Low Power Mode and with Reduce Motion.
- Native controls (switches, text fields, hosted media) sit above the layer tree and are never shaded.
- A slow shader is switched off without an error; keep effects well under the budget.

More: [Shaders in the engine docs](../../../docs/shaders.md).

## Independent texture inputs

App documents can pass `textures:` to `MetalView`, `.layerEffect`, `.colorEffect` or `.distortionEffect`. It takes up to two records. The shader reads them with `inputs.sample0(uv)` and `inputs.sample1(uv)`. UVs are normalized and the top-left is (0, 0). The element's own content is still available through the effect macro.

| Source | Fields |
|---|---|
| Image from the host theme's image registry | `"asset": "paper"` |
| Seeded single-channel noise | `"noise": 7, "width": 256, "height": 256`. The seed is an unsigned 32-bit integer. Sample the red channel. |
| Numbers, one per texel | `"values": [0, 0.15, …], "width": 2, "height": 1`. At most 65,536, as many as `width × height`. A 32-bit float texture read with nearest filtering: `inputs.sample0(uv).r` is the number. |
| A layer-backed subtree of this document | `"element": "label"`. The compiler retains referenced stacks as layers. Asynchronous images and text invalidate their capture. Native AppKit views above the document and Metal drawables are outside the layer bitmap. |

Each input has its own `"wrap"` (`"clamp"`, `"repeat"`, `"mirror"`, `"zero"`) and `"filter"` (`"nearest"`, `"linear"`, `"trilinear"`). Defaults are clamp and linear. Missing or protected inputs sample transparent black. Texture dimensions are limited to 2,048 per axis and 1,048,576 pixels per input.

An `"element"` that has an `alphaMorphology` inside it, or is read with `"trilinear"`, is composited by Core Animation itself (filters, shadows, masks and corners as on screen), on a background queue, and its mipmaps are made on the GPU.
It is captured again only when something inside it changes, and the old texture stays until the new one is ready. The texture covers the element's bounds, so leave padding for a shadow or a grown edge. To keep the source itself off screen, put it in a container with `.opacity(0)`; a `hidden` source gives nothing.

```loom
ZStack {
    Image("art").frame(width: 120, height: 120)
        .alphaMorphology(radius: 4, blur: 0.5, threshold: 0.5, softness: 0.05, color: "white")
        .shadow(color: "black", radius: 3, y: 1, opacity: 0.34, path: false)
}.padding(12).id("cut")
```

`"trilinear"` is for an `"asset"` or an `"element"` drawn smaller than its pixels. For an `"asset"` the texture gets mipmaps and is built on the update that mounts the view, so the first frame already has it, and views that name the same image share one texture. The four most recently used stay alive after their last view goes, so a view that remounts with the same image does not rebuild it.
`inputs.sample0(uv, lod)` and `inputs.sample1(uv, lod)` read a chosen mip level, as `log2(texels / pixels)`; the one-argument form lets the GPU pick it.

```loom
shader refract """
LOOM_FILL(refract) {
    float2 uv = position / u.size;
    float offset = float(inputs.sample1(uv * 4).r) * 0.01;
    return inputs.sample0(uv + float2(offset, 0));
}
"""
HStack {
    Text("Glass").id("label")
    MetalView("refract", textures: [
        ["element": "label", "wrap": "zero"],
        ["noise": 7, "width": 32, "height": 32, "wrap": "repeat"]
    ]).frame(width: 80, height: 24)
}
```

## Passes

`passes:` runs up to 8 passes after the named shader. Each pass reads the previous output and writes a new texture; the last one is shown.

```loom
state collapsed = 0.0
Image("qr").padding(12).frame(width: 64, height: 64)
    .layerEffect("identity", passes: [["blur": collapsed * 8, "scale": 0.5]])
    .animation(duration: 0.3, curve: "easeOut")
```

| Pass | Fields | Trust |
|---|---|---|
| Built-in Gaussian blur, horizontal then vertical | `"blur"`: σ in points, 0…100, or `[x, y]`; `"edge"`: `"clear"` or `"extend"`; `"within"`: `[x, y, w, h]`; `"linear"`: `true`; `"scale"` | Every document |
| Your own shader | `"shader"`: a name; `"args"`: up to 8 values; `"scale"`; `"pointer"`: an argument slot | `app` only |

- `"scale"` is the pass's resolution, 0.125…1 of the view's pixels (default 1), or `[x, y]` per axis. Large blurs are cheaper at 0.5 or 0.25 and look the same. A custom pass reads its output size in `u.targetSize` (pixels).
- A blur reads transparent black past the view's edges; `"edge": "extend"` repeats the edge pixels instead, so a full-bleed image keeps its edges.
- `"within": [x, y, w, h]` (points in the view) blurs as if only that rectangle were drawn and its edge pixels repeated out to the view's edges: a photo in the middle of a wider, taller view fills the whole view with its own clamped edges before the blur. It implies `"edge": "extend"`.
- `"linear": true` mixes the colours in linear light instead of in sRGB values, so bright areas spread the way light does (a photo backdrop).
- In a custom pass, `color` and `layer.sample(p)` read the previous output and `inputs.source(p)` reads the element's own content before any shader ran. `position` and `u.size` are in points at every resolution.
- `"pointer": n` writes the element's `pointerTransform` `shaderArgument` value into the pass's argument `n` on every pointer frame, without a document update (the `surface` topic).
- Under `.animation`, numeric pass values (blur radius, pass arguments) animate along the curve. Changing the number of passes, a shader name or a scale jumps.
- A `MetalView` that isn't `animated` and has no instances or `textures:` draws its own shader once and reruns only the passes while its arguments and size stay the same, so passes that follow a value (a tilt, a slider) don't pay for an unchanged source.
- Blur reaches transparent black at the element's edges: give the content padding when the blur must spread.
- The whole chain counts towards the shader's GPU budget.

```loom
shader halo """
LOOM_LAYER_EFFECT(halo) {
    half4 glow = layer.sample(position) * half(loom_arg(u, 0, 1));
    half4 sharp = inputs.source(position);
    return sharp + glow * (1.0h - sharp.a);
}
"""
Text("Gram").font(size: 28, weight: "bold").padding(16)
    .layerEffect("identity", passes: [["blur": 6, "scale": 0.5], ["shader": "halo", "args": [0.8]]])
```

## Still MetalViews

`MetalView(name, ..., still: true)` renders the shader once into an image and shows it as plain layer contents instead of keeping a Metal drawable. Views with the same shader, arguments, passes, instances and pixel size share one image, so a mask or texture repeated on every card of a list costs its pixels once.

Use it for output that changes rarely: an argument change renders a new image and waits for the GPU on the main thread (about 0.6 ms of CPU and 1.3 ms in all for a 340 × 214 point view at 2x), so keep per-frame arguments on a normal `MetalView`.

```loom
MetalView("gradient", "#5E5CE6", "#BF5AF2", 45, still: true, passes: [["blur": 4]]).frame(width: 120, height: 80)
```

The shader's `u.time` is 0. `still:` is ignored while `animated: true`.

## Instances

`MetalView(name, instances: list)` draws one quad per record in one GPU draw call. Change the list in state to move them: nothing relayouts.

```loom
state bars = [3, 7, 4, 9, 6]
MetalView("quad", "#34C759", instances: map(bars, (h, i) => ["key": i, "x": 12 + i * 20, "y": 60 - h * 2.5, "width": 14, "height": h * 5]))
    .frame(width: 110, height: 64).animation("snappy")
```

| Field | Meaning | Default |
|---|---|---|
| `"x"`, `"y"` | Centre in points from the top-left | 0 |
| `"width"`, `"height"` | Size in points; 0 and 0 take the atlas cell's size | 0 |
| `"scale"`, `"rotation"` | Scale and rotation in degrees about the centre | 1, 0 |
| `"opacity"` | 0…1 | 1 |
| `"cell"`, `"glyph"` | Atlas cell of texture input 0, by number (`"grid"`) or by glyph | 0 |
| `"args"` | Up to 4 numbers, `instance.args` in the shader; each within ±16,777,216, so a whole number such as a packed 24-bit colour arrives exactly (the other fields stay within ±1,000,000) | none |
| `"key"` | Identity for animation | position in the list |
| `"trail"` | Motion blur: the engine draws weighted copies along the last move (below) | none |

- Built-ins: `quad` fills each instance with its colour argument; `atlas` draws texture input 0 at the instance's cell, tinted by an optional colour argument. Give a texture input `"grid": [columns, rows]` to number its cells.
- Your own (app trust): `LOOM_INSTANCE(name) { … }` with `position`, `instance` (`uv`, `cellUV`, `opacity`, `cell`, `index`, `args`, `cellRect`, `cellBox`), `u` and `inputs`. `cellRect` is the cell's texture rectangle (x, y, width, height in 0…1) and `cellBox` its box in points around the instance's origin (x, y, width, height), so a shader can place and sample a glyph exactly.
- A shader the app registers with `LoomShaders.register(bundle:)` may be named here too: the compiler can't see it and doesn't check its kind.
- Under `.animation`, instances move to their new values; with a spring an instance re-aimed in flight keeps its speed.
- At most 512 instances (16,384 in app documents).
- `"trail"` blurs a moving glyph without a record per copy. Fields: `"move": [dx, dy]` (points moved since the last frame), `"grow"` (scale change), `"spread": [width, change]` (a sideways smear and its change), `"soft"` (smear while still), `"limit"` (longest smear), `"frame"` (frame duration in seconds) and `"width"` (glyph width).
- The engine draws up to 18 copies, as many as the smear needs at 90 frames per second, weighted towards the middle and sharing `"opacity"`; copies at or below 0.008 are skipped and each copy counts towards the limit.
- Each copy moves the centre and `args[0]`, `args[1]` by its offset and adds its scale offset to `args[2]`, so a trail needs those three args as the glyph's x, y and scale; copies keep the record's size, so size it for the largest copy.

## Glyph atlases

A `textures:` record with `"glyphs"` renders those characters with the same fonts as `Text` into an atlas. Instances pick a glyph with `"glyph"` and put its baseline origin at `"x"`, `"y"`:

```loom
state amount = "1250"
MetalView("atlas", "#007AFF", instances: map(split(amount, ""), (c, i) => ["key": i, "glyph": c, "x": 4 + i * 22, "y": 36]),
    textures: [["glyphs": "0123456789.,", "size": 36, "weight": "semibold", "digits": true]])
    .frame(width: 120, height: 48).animation("snappy")
```

| Field | Meaning |
|---|---|
| `"glyphs"` | The characters, at most 256 distinct |
| `"size"`, `"weight"`, `"design"`, `"digits"`, `"features"` | As in `.font(...)`; `"features": ["cv09"]` draws the font's alternate glyphs |
| `"font"` | A named text style, such as `"title"` |
| `"outline"` | `true` draws each glyph from its outline into its own tight cell, centred on its advance, with the ink box in `instance.cellBox`, the way a text field's own glyph renderer rasterises it |

- Glyphs are white with antialiased alpha; tint them with the `atlas` colour argument or in your own `LOOM_INSTANCE` shader (`inputs.sample0(instance.cellUV)`).
- All cells share one size and baseline, so digits line up. Positions come from your layout: fixed steps for tabular digits, or the host's text layout.
- App trust only, like the other texture inputs.

## Scene3D materials

A `LOOM_MATERIAL` shader shades `Mesh` and `Voxels` nodes with depth, 4× MSAA and the scene's shadows. Documents below app trust may name a material block written in Loom shader:

```loom
shader gem """
LOOM_MATERIAL(gem) {
    float facet = abs(dot(surface.normal, normalize(float3(0.3, 0.8, 0.5))));
    half4 behind = inputs.sample0(surface.screen + surface.normal.xy * 0.04);
    half4 tint = loom_color(u.args[0]);
    return mix(behind, tint, half(0.35 + 0.4 * facet));
}
"""
ZStack {
    Text("1,250").font(size: 40, weight: "bold").id("amount")
    Scene3D(camera: .perspective(fov: 35, position: [0, 0, 5], target: [0, 0, 0]), background: "clear", shadows: false) {
        Light(.ambient, intensity: 1)
        Mesh(.sphere).size(1.6).spin([0, 30, 0]).material(.shader("gem", args: ["#7AC8FF"], textures: [["element": "amount"]]))
    }.frame(width: 160, height: 120)
}
```

| In the body | Meaning |
|---|---|
| `surface.world`, `surface.normal` | World position and unit normal |
| `surface.color` | The node's colour (vertex colour × `.color`) |
| `surface.view` | Unit vector from the surface to the camera |
| `surface.screen` | 0…1 across the scene view, top-left origin |
| `surface.local`, `surface.localNormal` | Position and unit normal in the mesh's own coordinates, before the node's transform |
| `surface.localView` | Unit vector from the surface to the camera in the mesh's coordinates |
| `surface.model` | The node's transform without translation, as a `float3x3` from mesh to world coordinates |
| `u.camera`, `u.light` | Camera position; direction towards the directional light (`w`: intensity) |
| `u.time`, `u.scale`, `u.viewport` | Scene clock, backing scale, drawable pixels |
| `u.args[i]`, `loom_arg(u, i, fallback)`, `inputs.sample0/1(uv)` | As in other shaders |

- `.shader(name, args: [...], textures: [...])`: up to 8 arguments and 2 texture inputs. Nodes with the same mesh, shader and arguments draw in one call.
- `Model` nodes and `.ascii` scenes draw their built-in materials instead.
- `Mesh(geometry: ["positions": [x, y, z, …], "normals": [...], "colors": [r, g, b, a, …], "indices": [...]])` draws your own triangles: up to 65,536 vertices and 196,608 indices, colours from 0 to 1 (the material reads them as `surface.color`, so they can carry per-vertex data), normals computed from the triangles when left out, and every three vertices a triangle when `indices` is left out. Equal geometry values share one mesh.

## Staged mosaic reveal

`layerEffect("mosaic", [columns, rows], step, [coarse, fine], [x, y], animated: true)` splits the view into a grid of cells and reveals each cell in three stages: blocks of the cell size divided by `coarse` (default 2), then by `fine` (default 4), then the sharp content, `step` seconds each (default 0.08). Before its start a cell is transparent.
Blocks follow the cell's shape, so a wide cell gets wide blocks. Each block shows the content sampled at its centre, like `CIPixellate`; `[x, y]` shifts the block grid by that fraction of a block (`[0.5, 0.5]` matches `CIPixellate` with its centre at half a block).
Every cell starts at 0 s of the shader's clock unless texture input 0 is a `"values"` texture with one start time per cell (`width: columns, height: rows`, row by row), which needs app trust:

```loom
let starts = map(range(24), (i) => 0.1 + 0.02 * (i % 6) + 0.05 * floor(i / 6))
Image("avatar").frame(width: 60, height: 42).cornerRadius(21).clip()
    .layerEffect("mosaic", [6, 4], 0.08, [2, 4], [0.5, 0.5], textures: [["values": starts, "width": 6, "height": 4]], animated: true)
```

Swap the effect for the plain view when the last cell is sharp, so nothing ticks after the reveal.

## Scattering blocks

`layerEffect("scatter", …, animated: true)` splits the view into square blocks and moves each block on its own path: a front sweeps over the view, and each block it reaches leaves its place, flies with a push, a wind and drag, sways, shrinks or grows and fades. Before the front a block stays in place, so at 0 s the view looks plain. It draws only the blocks with content, and nothing outside the view's bounds: give the view room around the content for the blocks to fly into.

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
Image("card").frame(width: 280, height: 120).padding(60)
    .layerEffect("scatter", [1], [0.8], [1, 0], [60, 0.5], [0, -240], [0.35, 0.75, 0.75, 0.35], animated: true, clock: ["since": since])
```

A block's path is a formula of the time, so a frame costs the same at any moment and a clock with `since` can start or skip anywhere. Swap the effect for nothing when the last block's life is over: the shader keeps asking for frames while it is shown.

## Shader clock and argument animation

`clock: ["speed": 0.5, "boost": 0.5, "boostDuration": 2, "boostCurve": "easeInOut", "key": k]` on an animated shader makes `u.time` a phase that advances `speed` per second instead of the plain seconds.
When `key` changes, the speed is multiplied by `1 + boost` and eases back over `boostDuration` along `boostCurve`, so a state change speeds the motion up without a jump.
A changed `speed` also keeps the phase continuous. Shaders of one view whose clocks share a `"name"` share one phase, so a copy mounted later shows the same frame. It advances only while a shader that uses it draws, by at most 0.1 s a frame, so it pauses with the shader (occluded window, Low Power Mode, Reduce Motion).
`clock: ["since": t]` anchors `u.time` at a moment of the host's media clock (`CACurrentMediaTime()` seconds, like `keyframes(since:)`): it is `from` (default 0) plus the seconds since `t`, computed each frame, so a view mounted later or a document that moved the anchor shows the same frame. Before `t` it holds at `from`; a `since` of 0 or less leaves the plain clock.
With `"to": b, "duration": d, "curve": c` the time goes from `from` to `b` over `d` seconds after `t` along the timing curve `c` (a curve name, `cubicBezier(…)` or a 4-number list; default linear), then runs on in real time from `b`. `[1/3, 0, 2/3, 1]` is exactly smoothstep, `p²(3 − 2p)`. An anchored clock ignores `speed` and `boost`.

```loom
state finishing = false
state openingStart = 0.0
state finishStart = 0.0
state finishFrom = 0.0
let starts = map(range(24), (i) => 0.1 + 0.02 * (i % 6) + 0.05 * floor(i / 6))
func warp() = finishing ? ["since": finishStart, "from": finishFrom, "to": 2.1, "duration": 0.15, "curve": [0.333333, 0, 0.666667, 1]] : ["since": openingStart]
Image("avatar").layerEffect("mosaic", [6, 4], 0.08, [2, 4], [0.5, 0.5], textures: [["values": starts, "width": 6, "height": 4]], animated: true, clock: warp())
```

`animatesArgs: true` lets arguments follow the view's `.animation`: a colour set cross-fades and a number eases instead of jumping. Nothing is computed for shaders without these fields.

## Call backdrop: mesh gradient and blob mask

`meshGradient` is the four-colour wallpaper gradient of the call screen on the GPU. Its argument 4 is added to the phase (`u.time`), which cycles through 8 steps of the colour points. Argument 5 adjusts the result: brightness and saturation factors (0 means 1) and a white overlay amount.
Argument 6 is the gradient's canvas in fractions of the view, `[-0.1, -0.1, 1.2, 1.2]` for a canvas 10 % larger on every side. `blob` draws `layers` wavy discs, each `inset` smaller and `alpha` opaque, whose outline (`points` control points at `radius`, waving by `wave`) moves with `u.time`; the seed picks the waves.

```loom
state stateIndex = 0
state level = 0.0
func colors() = [["#568FD6", "#626ED5", "#A667D5", "#7664DA"], ["#ACBD65", "#459F8D", "#53A4D1", "#3E917A"]][stateIndex % 2]
ZStack {
    MetalView("meshGradient", colors()[0], colors()[1], colors()[2], colors()[3], 0, [1, 1, 0], [-0.1, -0.1, 1.2, 1.2],
              animated: true, animatesArgs: true, clock: ["speed": 0.5, "boost": 0.5, "boostDuration": 2, "key": stateIndex, "name": "call"])
        .animation(duration: 0.3, curve: "easeInOut")
    MetalView("meshGradient", colors()[0], colors()[1], colors()[2], colors()[3], 0, [0.9, 1.1, 0.2], [-0.1, -0.1, 1.2, 1.2],
              animated: true, animatesArgs: true, clock: ["speed": 0.5, "boost": 0.5, "boostDuration": 2, "key": stateIndex, "name": "call"])
        .animation(duration: 0.3, curve: "easeInOut")
        .mask { MetalView("blob", "#FFFFFF", [7], animated: true).frame(width: 170, height: 170).scale(1 + level * 0.1) }
}.frame(width: 300, height: 400)
```

Without a Metal device (old Intel Macs, tests without a GPU) both views stay empty: put the static `gradient(type: "wallpaper", colors: colors())` behind them.
