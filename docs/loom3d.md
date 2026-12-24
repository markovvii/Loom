# Loom3D

How the Loom3D Metal engine runs `Scene3D { … }`: installation, the node model, the renderer, the clock and input, composite transforms, `Panel3D`, terrain and the trust limits.
Read it when a 3D document renders, costs or reacts differently than expected, or when you embed Loom3D in a host. The syntax (`Scene3D`, `Mesh`, `Light`, `Voxels`, `Terrain`, `Panel3D`, `g3d.*`) is in the [scene3d](../Sources/LoomCompiler/Docs/scene3d.md) topic (`loomc docs scene3d`).

Related pages: [Loom3D physics](loom3d-physics.md) (`.body3d`, `.joint3d` and the solver), [3D models](3d-models.md) (`Model`, skeletal animation, glTF), [Game core](game-core.md) (fixed-step loop, collision layers, follow camera rig, navmesh, custom physics), [Physics in Loom](physics.md) (deformables, fields, events).

## Example

```swift
voxels hopper(palette: ["w": "#f4efe6", "o": "#ff9f43", "k": "#222222"], size: [3, 3, 2], data: """
www www
wkw www
.o. .o.
""", scale: 0.2)

import g3d
state x = 0
on key(code) { if code == "right" { x += 1 } }
on tick(dt) { if g3d.hit("hero", "car") != nil { x = 0 } }

Scene3D(camera: .follow("hero", offset: [1, 7, 6], smoothing: 0.15), background: "#a8dcff", fog: [12, 30]) {
    Light(.ambient, intensity: 0.5)
    Light(.directional, intensity: 0.8, direction: [-0.4, -1, -0.5])
    Mesh(.plane).size([40, 1, 40]).color("#7bc96f")
    Voxels("hopper").position([x, 0, 0]).animation(0.12).id("hero")
    for i in range(6) key i {
        Mesh(.box).size([1.6, 0.8, 0.9]).position([i * 4, 0.4, -2]).move([3, 0, 0], wrap: [-12, 12]).color("#e5484d").tag("car")
    }
}.frame(height: 480)
```

The cars move with `.move` on the scene clock, so the document does no work per frame except the `g3d.hit` check in `on tick`.

## Installation and isolation

- `Loom3D` is its own SwiftPM target in this package. It depends on LoomCore, LoomUI, Loom3DPhysics, LoomModelPayload, LoomDeformables and LoomGame; among the library targets only LoomFuzz (the model fuzz targets of `loomc fuzz`) depends on it. A host that wants 3D links it and calls `Loom3D.install()` once at launch; it plugs in through the same `LoomPlugins.register` point as Loom2D. A scene creates a physics world only when a node has `.body3d`.
- LoomCore knows only data: `PropKey.scene3d` (the camera, background and fog record of a `Scene3D(camera:)`) and `PropKey.node3d` (one record per node), stored in `Style`'s rare effects box; the `g3d` library declaration, whose pure functions forward to `LoomStandardLibrary.pluginQueries` (empty until Loom3D installs them); and a `voxels` top-level declaration in the compiler. Documents without 3D decode and run exactly as before.
- Layout and the renderer stop at a `Scene3D`: layout gives it the proposed size and doesn't visit its children, and the renderer doesn't walk them, so 3D nodes are elements without frames or layers. The cost for other documents is one node-kind comparison in each.
- `.name(args)` (an enum case with arguments) compiles to a record `["case": "name", "_0": first positional, label: value…]`, which cameras, materials and terrain sources use.

## Nodes

- `Mesh`, `Light`, `Voxels` and `Terrain` compile to `rect` nodes and a 3D `Group` to a `zstack` node, each with one `node3d` record built from its arguments and its 3D modifiers (`position`, `rotation`, `scale`, `size`, `material`, `color`, `move`/`wrap`, `spin`, `tag`, `castShadow`, `receiveShadow`, `visible`). Other modifiers (`id`, `animation`, `hidden`, `onTap`) stay ordinary properties. The record is one expression, re-evaluated only when the state or loop item it reads changes.
- `LoomScenePlugin` keeps a `Node3D` per element and a flat array of nodes in depth-first order with parent indices. After every render it visits only the scene's touched children: a changed record is re-applied, and a structural change (new or removed children, a hidden element) rebuilds the array.
- `.animation(d)` on a node tweens position, rotation and scale from the shown value to the new one over `d` seconds (cubic in-out) on the scene clock. `.move(v, wrap:)` and `.spin` are evaluated from the scene clock (`position + v·t`, wrapped), so traffic, logs and trains cost no document work.
- Every frame (or once after a change), `Scene3DModel.update` computes local and world matrices, the instance matrix (world · size) and a world box per drawable node, and unions children's boxes into their groups (for `g3d.hit` on groups).

## Renderer

- One `CAMetalLayer` per scene, added to the scene element's layer. The device, queue, pipelines (main pass with 4x MSAA, shadow pass), depth state and comparison sampler are created once per process, on first use.
- **Batching.** Nodes are grouped by (mesh, material kind) into batches, rebuilt only when a node's mesh or material changes. Per frame, visible nodes are counted per batch, prefix-summed, and written straight into the frame's buffer: 512 bytes of uniforms followed by 80-byte instances (matrix, RGBA8 colour, material and shadow flags, roughness and metalness). One `drawIndexedPrimitives` per batch per pass. Buffers are triple-buffered behind a semaphore that never blocks (a frame with no free buffer is skipped) and grow geometrically, so a steady scene allocates nothing.
- **Culling.** A node's world box is tested against the six frustum planes (with a 2-unit margin while shadows are on, so casters just outside still shadow the view).
- **Model batching.** Visible copies of a model asset share its ordered submesh batches. The renderer counts accepted model nodes once per asset and puts each node's instance at the same offset within each of its submesh batches. A node's tint, material override, and bone matrices are applied per instance.
- **Shading.** Vertex colour (voxel palette, ambient occlusion in alpha) × instance colour. Unlit, lambert (hemisphere ambient, the directional light, up to 4 point lights) and PBR-lite (normalised Blinn-Phong specular from roughness, metalness tints the reflection, Schlick fresnel). Linear distance fog.
- **Shadows.** The first directional light renders a 1024² `depth32Float` map with an orthographic box around the camera's target, sized from the view and snapped to whole texels so it doesn't shimmer when the camera moves; 4 hardware-filtered comparison taps.
- **Memory.** The MSAA colour and depth targets are memoryless on Apple GPUs (private elsewhere). Drawables plus the shadow map are capped by trust (24 / 96 / 256 MB) by lowering the layer's scale.
- **Tilt-shift.** `Scene3D(tiltShift: [focus, band, blur])` is a post pass on the finished frame, after the ASCII pass, so an `.ascii` scene blurs its glyph cells as a lens would. The frame is filtered down into up to six half-size levels (a separable 6-tap binomial, nine bilinear taps), then the levels are blended back up in place, each one taking the coarser level (a 3 × 3 tent) where the row needs more blur, and the last step blends into the drawable outside the sharp band only (scissored rows) with a ±½ LSB dither against banding.
  Each level adds an octave of blur (σ ≈ 2, 4.5, 9, 18, 37, 74 pixels), adjacent levels are mixed by variance, so the radius grows without steps, and the filters move by under 1 % as content moves a pixel, so moving glyphs don't shimmer. The blur is in the stored (gamma) colours with weights that sum to one, so bright points neither glow nor bloom.
  Off, it costs nothing: drawables stay framebuffer-only and nothing is allocated. On, drawables become shader-readable, the levels take 1.3 bytes per drawable pixel (3.9 MB at 2200 × 1400) and are freed with the drawables when the scene is hidden or when it is turned off, and the pass takes 0.2–0.3 ms of GPU time at 2200 × 1400 on an M5 Pro (a glyph scene's whole frame goes from 0.31–0.37 to 0.50 ms). It runs only when the scene draws a frame, and doesn't keep the clock running. Its shaders compile on a background queue the first time a scene turns it on (100–160 ms uncached, under 1 ms from Metal's cache); frames draw without it until they are ready, and snapshots wait for them.
- **Several scenes.** `LoomScenePlugin` is created once per view for the first `Scene3D` in the tree. When the document has more than one `Scene3D` node or a `Scene3D` inside `for` (`LoomScenePlugin.hostsSeveralScenes`), it also binds up to three more scenes after each render, matched to their elements by identity, each a `LoomScenePlugin` of its own with its own `Scene3DModel`, `CAMetalLayer`, drawable relay, tilt-shift pass, clock, physics and hidden-scene release; one that leaves the tree is detached at once. Every other document pays nothing: the scan runs only in such documents. Models resolve through the first scene, so `ModelLibrary` and the loader share one `Model3DAsset` (and its GPU buffers) between scenes. The first scene keeps the view-level duties: `on tick`, `on fixedTick`, `on key`, `Panel3D` placement and the spatial audio listener. Pointer events go to the topmost scene whose element contains the point (the last in tree order); the others see the pointer leave, so `on hover3d` ends on the scene under the pointer. `g3d` calls arrive at the first scene and are passed to the scene that holds the id in their first argument.
- **No Metal.** Without a Metal device (or with `Loom3D.forceNoMetal`) the scene shows "3D needs Metal". `Loom3D.headless = true` runs scenes without a renderer, for tests.

## Clock and input

- The clock is `LoomView.loomFrames`, the shared visible-only display link. It runs while something moves, tweens, a follow camera is catching up, a body is awake, or the document has `on tick`, and stops otherwise; a change then draws one frame at once.
- Per frame: advance the scene clock (`dt` clamped to 0.1 s), update transforms, run `on tick(dt)` (every frame for app documents, at most 60 per second for user documents, 30 for untrusted) whose state changes sync before drawing, move the follow camera (exponential smoothing), draw.
- `on key(code, down)` comes from the view's key events; a document with key handlers takes focus when its scene attaches or is clicked. `on tap3d(id, x, y, z)` comes from a ray through the click: mesh bounds in local space, terrain surface intersections, and the ground plane `y = 0` when nothing is hit.
- **Watchdog.** A scene whose frames take longer than the budget (4 / 8 / 12 ms by trust) 30 times in a row is paused until its `Scene3D` arguments change.

## Composite transforms

Several plugins can run in one view, so a view can be a Loom2D body, sit in a `Panel3D` and run `.animation` at once.

- Each plugin declares `needs` (`.transforms` for layer transforms, `.hitMapping` for taps and hover), a `transformOrder` (Loom2D bodies 100, Loom3D panels 200) and whether it `ownsPose` (a body owns `.offset` and `.rotation`, which only seed it).
- A `LoomTransformComposer` is built only when some plugin needs transforms or hit mapping. Without one, stack culling and the renderer are unchanged; the renderer's only extra cost is one nil check per `applyTransform`.
- The final transform is `local · contribution(order 100) · contribution(order 200) …` (Core Animation concatenation order: local first). `local` is the element's scale, rotation3D and matrix, plus offset and rotation when no contributing plugin owns the pose. Plugins that write transforms every frame call `LoomView.composedTransform(element, from: self, t)`, which substitutes their fresh value and asks the other transform plugins for theirs.
- `.animation` on an element with a contribution is tweened by the composer (matrix entries interpolated with the element's curve: named timings, cubic béziers and springs), not by a Core Animation animation, so per-frame writes keep working.
- Hit testing maps the point through the inverse of the composed transform about the element's centre: affine transforms by the 2×2 inverse, projective ones by solving the plane homography (a point behind the camera misses).

## Panels

`Panel3D(.layers | .texture, width:, depth:)` places ordinary Loom views in a scene.

- It compiles to a `zstack` with a `node3d` record (`kind: "panel"`; only position, rotation, scale, move, spin, tag, visible, shadows and material are taken as 3D modifiers) and a `panel3d` record (mode, width, depth). A `Scene3D` that contains panels is marked, so layout and the renderer look for panels only in those scenes.
- Layout sizes each panel with a proposal of 320 × ∞ and places it at the scene's origin; the renderer walks panels (not other 3D nodes) into the scene's layer.
- After every camera update each panel gets `viewport · viewProj · world · diag(u, −u, u)` (u = world units per point) as a `CATransform3D` about the layer's centre.
- **`.layers`** panels get that transform as their layer transform (composed with their own local transform); a panel with a corner behind the camera is hidden. `depth: .auto` casts a ray from the eye to the panel's centre against the nodes' boxes: a hit before the centre puts the panel under the Metal layer (the Metal clear is made transparent and a backdrop of the scene's background is added); others sit above it, ordered far to near. `.front` and `.back` force a side. Panels under the scene, hidden or occluded refuse taps.
- **`.texture`** panels draw their layers with `CALayer.render(in:)` into one of two `IOSurface`s per panel (ping-pong, so the GPU never reads the one being written), wrapped as `MTLTexture`s without a copy. A panel is redrawn when something inside it changed, and from the presentation tree for 0.45 s after, so toggles and presses animate. Total texture memory is capped (8 / 32 / 64 MB by trust) by lowering the scale. Each panel is one draw of a unit card with the scene's lighting, shadows (it also casts into the shadow map) and fog; `.material(.unlit)` turns lighting off. Taps use the same projective mapping as `.layers` panels.
- A `Physics` container inside a panel is a surface in 3D: body transforms compose under the panel's projection, and pointer input is mapped back through it. A `Scene3D` inside a body moves with its layer, and `tap3d` maps through it the same way.

## Terrain

`Terrain(size: [columns, rows], cell:, height:, style:, step:, colors:, steep:)` is a heightfield grid centred on the node's local XZ plane; the arguments are in the language reference.

- **Samples.** Each instance reads one dense row-major `Float` array including both outer edges. Height sources are `.flat(h)`, authored rows `.grid([[…], …])` and seeded fractal value noise `.noise(seed:, amplitude:, scale:, octaves:)`. Equal source arguments share the initial array copy-on-write. Noise uses single-precision arithmetic and fixed-width wrapping integer operations, so the same seed gives bit-identical heights on arm64 and x86_64.
- **Smooth style.** Indexed vertices per tile, each cell split along the same diagonal as the physics heightfield; colours interpolate between height stops and blend towards `steep:` with slope.
- **Block style.** Each column takes its lower-X, lower-Z sample rounded to a multiple of `step:`. Equal, AO-compatible tops are joined greedily, and a wall is emitted only where a neighbour is lower. Vertex alpha carries four ambient-occlusion levels.
- **Chunks.** Geometry is built per 32×32-cell chunk. Each chunk is culled against the camera individually. Full smooth chunks are packed into shared vertex buffers (10 bytes per vertex) drawn as instances of one triangle strip; on Apple7-family GPUs and later the fragment shader fetches and interpolates the vertices itself, elsewhere the same data goes through the ordinary vertex pipeline with identical output. CPU mesh staging is released after upload.
- **Shadows.** With an unchanged light and shadow map, rigid terrain scenes redraw shadow depth only in the region where casters moved. Geometry, light or shadow-target changes invalidate the cached depth.
- **Sculpting.** `g3d.sculpt(id, x, z, radius, amount)` applies a circular world-XZ brush with smooth falloff. Picking, surface queries and collision see the edit at once; only the chunks whose samples, normals or AO depend on it are rebuilt, over the following frames. Edits survive re-evaluation and transform changes; changing a `Terrain(...)` argument resets the instance.
- **Background preparation.** Noise and authored grids above 4,096 cells fill on a serial background queue; small grids and constant fills are prepared synchronously. Simulation and `on tick` start once all admitted terrain samples and static bodies are ready, and surface queries return `nil` until then. Mesh builds use immutable sample snapshots on at most two concurrent batches of two workers each. Smooth chunks copy contiguous height rows with a clamped border for normal sampling. A scene installs at most 32 chunks per display tick.
- **Physics.** `.body3d()` or `.body3d(.static)` creates one static body with one native heightfield shape per 32×32-cell tile, reading the instance's samples ([Loom3D physics](loom3d-physics.md#narrowphase)). Sculpting refits the tile bounds in place and wakes nearby bodies. Block collision interpolates the quantised samples, so a ball rolls up the visible steps as ramps. Other body types on a terrain produce a compiler warning and use static collision.
- **Queries.** `g3d.height(x, z, id)` returns world Y and `g3d.normal(x, z, id)` the geometric unit normal; both default to the first admitted terrain and return `nil` outside it. Picking traverses the grid in distance order, including visible step walls; `on tap3d` receives the nearest world point, `g3d.pick(x, y, true)` the hit as a record, and `g3d.pick(x, y)` the id.

## Limits

| Trust | Nodes | Triangles drawn | Terrain cells per axis | Drawables + shadow map | Panel textures | Frame budget | `on tick` |
|---|---|---|---|---|---|---|---|
| untrusted | 500 | 100k | 128 | 24 MB | 8 MB | 4 ms | 30/s (and 30 fps) |
| user | 5000 | 1M | 256 | 96 MB | 32 MB | 8 ms | 60/s |
| app | 20000 | 4M | 512 | 256 MB | 64 MB | 12 ms | every frame |

- The combined cell budget across terrains in a scene is the square of the per-axis limit. Terrain chunks count towards the node limit and visible triangles towards the draw limit.
- Terrain inputs: cell spacing and block step 0.01…100, elevations −1024…1024, noise amplitude 0…1024, scale 0.01…65536, octaves 1…8, at most 16 colour stops. Literal sizes and authored grid dimensions are checked at compile time; runtime values clamp to the view's trust, and non-finite inputs use finite defaults.
- Particles: 3000, 8000 or 20000 particles a frame (untrusted, user, app) shared by at most 48 drawn systems (one instanced draw each, up to 3 splash cards per particle on top). `Scene3DModel.rebuildBatches` keeps up to 256 `Particles3D` nodes as candidates; `SceneRenderer.rankParticles` puts camera-following systems first, drops systems whose box plus travel reach is outside the frustum, sorts the rest by distance from the camera to the box with an insertion sort into a reused array (no allocation per frame), and hands out the budget in that order. Plugin engines before 1.9.0 drew the first 16 candidates.
- Emitters: at most 16 `Emitter3D` nodes a scene and 1000, 4000 or 8000 particles together (untrusted, user, app), `warmUp` at most 30 seconds, curves at most 16 keys and 4 fields. `Emitter3D` (`Portable/Emitter3D.swift`) simulates on the CPU in steps of 1/60 s or less from its own seeded generator, so a run is reproducible, and the renderer draws each emitter as one instanced quad draw. Pictures load through `LoomMaterialTextures`, so only app documents get them.
- Linear scenes (`Scene3D(linear: true)`, `LinearScene3D.swift`) use one pass into a `bgra8Unorm_srgb` target and skip the shadow, ground, panel and glyph passes. `SceneRenderer.setLinear` drops the old attachments and drawables when a scene switches. Lights are one directional and at most 4 points.
- Glyphs: glyph strings hold 16 glyphs; ASCII comes from the shared 94-glyph atlas (about 1 MB, three weights), other glyphs from `LoomGlyphScalars` blocks get per-scene codes 128… (`GlyphCodes3D`, at most 64 a scene, scanning at most 256 scalars a string) and a second `texture2d_array` with only those glyphs (`Metal3D.extraGlyphAtlas`, about 10 KB a glyph, built off the main thread, last four sets cached, bound at fragment texture 3). The shader reads `code - 128 + weight × n` from it and leaves codes past its size blank while a larger set builds.
- `Model.materialColors`: at most 32 entries, names cut to 200 characters, resolved per asset material when the asset binds or the record changes (`Node3D.materialTints`); the renderer only swaps the per-batch instance colour and texture flag.
- Voxel models are at most 64 per side and 60 colours, checked by the compiler and again when a model decodes at run time; parameters are clamped and non-finite values ignored. `Loom3DTests.testRandomNodeValuesNeverCrash` fuzzes the node values.

## LoomDesktop

LoomDesktop on Linux and Windows has no Metal: `SceneDriver3D` runs the same scene model and `SceneRaster3D` draws it on the CPU, with four samples per pixel.

- Drawn: `Mesh`, `Voxels`, `Model` and `Terrain` with the `lambert`, `unlit` and `pbr` materials, all lights, fog and the three cameras. `on tick`, `on key`, `on tap3d` and `on hover3d` run.
- The first directional light, or the default sun, casts shadows. The 1024² map uses the same camera fit, normal offset, edge fade and four filtered comparisons as Metal. `shadows`, `shadowStrength`, `shadowAmbient`, the light's `shadow`, `.castShadow` and `.receiveShadow` apply. Linear scenes skip the map.
- The map takes 4 MiB. Visible geometry gets the triangle budget first, then casters up to two units outside the view. If the depth pass exceeds 16 map areas of work (rows plus samples), the frame skips the directional shadow.
- Contact shadows use up to four visible skinned models that cast shadows, nearest to the camera target in the XZ plane. Each model’s vertical capsule darkens nearby ambient light and casts soft shadows from point lights. `.receiveShadow(false)` skips the point shadows but keeps the ambient darkening. Contact shadows work with `shadows: false`. Set `contactShadows: false` to turn them off. Linear scenes skip them.
- Rigid bodies and joints run on the fixed clock. The scene sends `fixedTick`, `collide3d`, `sensor3d` and `settle3d` events. A sleeping world waits for input. A `fixedTick` handler keeps the clock running.
- The first scene keeps the document clock while it stays attached. Adding a scene above it leaves the clock and the bodies in place. When an active 2D `Physics` container already sends the document ticks, the 3D scenes still simulate their bodies without sending another set of ticks.
- `g3d` calls with a node id go to its scene, including the optional third argument of `g3d.height` and `g3d.normal`. The desktop host supports body forces, impulses, velocity, rotation, placement, gravity, motor and vehicle control, walking, jumping, waking and resetting. Queries include body state, contacts, overlap, ray and shape casts, point and region queries, terrain height and normal, position, hit, vehicle state, grounded state, scene time, fixed time and tick budget.
- `g3d.pick(x, y)` reads the nearest hit in the first scene, in scene points. Pass `true` as the third argument for the node id and world coordinates. `g3d.sculpt(id, x, z, radius, amount)` changes the terrain surface and collision immediately, wakes bodies on the edited ground and redraws the affected chunks over the following frames.
- A loaded [model](3d-models.md) accepts `g3d.play`, `g3d.stop`, `g3d.setSpeed` and `g3d.setTime`. Set the speed to zero to pause a clip and restore it to resume. Seeking changes the pose without firing markers along the way. `g3d.clips(id)` and `g3d.joints(id)` list names in asset order, and `g3d.jointPosition(id, joint)` returns world coordinates. A missing model gives empty lists and no joint position.
- The follow camera takes `deadZone`, `lookAhead`, `lookAheadSmoothing`, `bounds`, `shake` and `shakeDecay`. `g3d.setCamera` and `g3d.cameraShake` work with every camera. `g3d.navigate` walks a character and sends `arrive3d`, `g3d.navPath` and `g3d.navNearest` read the navmesh, and `g3d.path`, `g3d.reachable` and `g3d.nearestFree` read a `NavGrid`, with the same limits per trust level as in Metal ([Game core](game-core.md)). The camera asks for frames until it has caught up and its shake has ended.
- `drag: true` of a body does nothing yet.
- `Emitter3D` uses the same seeded simulation as Metal. The CPU renderer draws the particles as textured quads with four coverage samples per pixel. It supports sprite sheets, frame blending, stretch and additive or alpha blending. In a linear scene it blends the sprites in linear light.
- Only app documents can load sprite images. The desktop host reads them from its image provider or the `--media` map. It keeps up to 4,194,304 source pixels per scene, at most 1,048,576 per image and 2048 per side. The sum of clipped sprite bounds per frame is limited to four times the picture area or 65,536 pixels, whichever is larger.
- The `.ascii` pass uses the scene's cell size, depth and normals to choose glyphs. LoomDesktop supplies the masks from its monospaced font. An embedded `SceneDriver3D` needs a `glyphProvider` or `glyphMask` for this pass. Without one it draws the ordinary scene. The pass skips `Emitter3D`, as on Metal. It is off for linear scenes.
- `.glyphs` covers meshes, voxels, terrain and models. LoomDesktop uses the same `glyphProvider` for both passes and draws each requested character and weight once into a 40 × 64 mask with its monospaced font. The CPU samples those masks in scaled local coordinates (bind pose on skinned models), including per-material alphabets, live changes, cutouts and their directional shadows. Letter shapes depend on the installed fonts. Linear and `.ascii` scenes use ordinary diffuse shading for these surfaces.
- `GlyphGrass` shares the scene's card limit across visible fields (20,000, 80,000 or 250,000 by trust level). It samples 40 × 64 glyph masks from the desktop text host, receives directional shadows and skips linear scenes. An embedded driver needs a `glyphProvider` or `glyphMask`. Projected card bounds share a per-frame limit of 16 screen areas, with a minimum of 65,536 pixels.
- `.water` uses the same masks on a drifting grid in world XZ. The sun and point lights reflect in the cells. The surface follows up to four named ripple sources and reads the rain ring density from visible `Particles3D` nodes. Linear and `.ascii` scenes skip the effect.
- `cloudShadows` follow the wind or the specified speed. They dim direct sunlight, the water surface and the reflection of the sun independently of the shadow map. `mist` blends surfaces near the ground towards `fogColor` after distance fog. Water and the minimum brightness of glyph strokes use distance fog alone.
- The renderer skips `Particles3D`, tilt-shift and `Panel3D`.
- Linear scenes (`RasterGloss3D.swift`) follow the shader of `LinearScene3D.swift`: the same lights, clear coat and `fill`, models in their bind pose, no fog, shadows or terrain. The four samples of a pixel are averaged in linear light. In an ordinary scene `.gloss` is `pbr`, as with Metal.
- The pictures of `.gloss` are read like sprite images and count towards the same limits. Wrap, filter, offset, scale and `slide` apply, and `trilinear` blends between reduced copies. A surface is drawn when its pictures are there. A scene with a `slide` keeps asking for frames, as on macOS, and draws only those in which a picture moved.
- A document’s `LOOM_MATERIAL` runs once per vertex on meshes and voxels. App documents can supply two texture inputs from `values`, seeded `noise` or image assets. Assets share the sprite provider and its image limits. `sample0(uv)` and `sample1(uv)` read the full-size image, since a vertex has no derivatives to pick a smaller level; pass a `lod` to read one. Other trust levels, missing inputs, element captures and glyph atlases sample zero. A missing program falls back to `lambert`, and linear scenes ignore the shader, as on Metal.
- `idleFps` is ignored. Ordinary non-linear scenes support `vignette`, with the same corner-darkening formula as Metal and no changes to alpha.
- A picture is at most 2048 px on its longest side.

## Demos and tests

- The Demo gallery ([tools/demo.md](tools/demo.md)) has Loom3D pages including **A 3D scene** (lights, shadows, PBR, a voxel model and a procedural terrain), **Camera controls**, **Lighting and shadows**, **Materials**, **Picking and hit tests in 3D**, **Joints and motors in 3D**, **Text and emoji on 3D panels**, **3D with native views** and **Stress: bodies and nodes**.
- `Tests/Fixtures/demos/games/mossling.loom` is a complete voxel lane-hopping game in one file: six voxel models declared at the top, a 30-row window of lanes generated by pure functions of the row and a seed and streamed as the player advances, and traffic, rafts and trams that are `.move` nodes, so per frame the document only advances the hop and checks `g3d.hit`. `Loom3DTests.testMosslingGameStepIsDeterministic` plays it twice headless with the same keys and compares every state slot.
- `swift test --filter Loom3DTests` runs the engine's scene, panel, terrain, physics-integration and model tests.

## Rules and pitfalls

- The host must call `Loom3D.install()`. Without it, or without a Metal device, a `Scene3D` is an empty view (or shows "3D needs Metal").
- A `Scene3D` needs a size: give it `.frame(...)` or put it where its stack proposes one.
- Children of a `Scene3D` get no layout or layers; 2D modifiers on them (other than `id`, `animation`, `hidden`, `onTap`) have no effect. Put views in a `Panel3D`.
- World units, Y up, the default camera looking towards −z; rotations are in degrees applied x, then y, then z.
- Moving things with `.move` and `.spin` is free; moving them from `on tick` costs a document evaluation per frame. `on tick` keeps the clock running, and it runs at most 30 / 60 times per second below app trust, so scale motion by `dt`. Use `on fixedTick` for deterministic logic ([Game core](game-core.md)).
- At most 4 point lights; only the first directional light casts shadows.
- Limits clamp silently: a scene past its node or triangle budget draws less, oversized drawables and panel textures render at a lower scale, and a scene over its frame budget for 30 frames pauses until its `Scene3D` arguments change.
- `.layers` panels are never cut by a mesh (they are wholly over or under the scene) and take no shadows or fog; use `.texture` when the panel must be depth-tested and lit.
- Terrain surface queries return `nil` until background preparation of a large terrain has finished.

## Shader materials

`.material(.shader(name, args: [...], textures: [...]))` on a `Mesh` or `Voxels` node shades it with a `LOOM_MATERIAL` function from the document or a registered package library (app trust at compile and render time; below it the node draws as lambert). The [shaders topic](../Sources/LoomCompiler/Docs/shaders.md#scene3d-materials) has the syntax.

- **Pipeline.** The fragment function is linked to Scene3D's own vertex stage (`loom3dVertex`) in a pipeline with the main pass's colour format, `depth32Float` and 4× MSAA, so custom surfaces are depth-tested against every other node, resolve with the same antialiasing and still cast shadows (the shadow pass uses only the vertex stage). One pipeline per document library and name, cached on the shared `Metal3D`.
- **Batching.** The shader and its arguments are part of the batch key, so nodes that share a mesh, shader and arguments are one instanced draw. The material's arguments bind at `buffer(4)`, its two texture inputs at `texture(5)`/`texture(6)` with samplers 4 and 5, so nothing the built-in materials bind is disturbed.
- **Inputs.** `textures:` takes the same records as 2D shaders (registry images, noise, glyph atlases, and element captures of the same view's layers, which exclude the scene's own subtree). They're prepared by the same worker and budgets; a finished input redraws the scene once. `surface.screen` (0…1 across the scene, top-left origin) lets a lens sample what is drawn around the scene, such as a label behind a gem, at a point bent by `surface.normal`.
- **Cost.** Scenes without shader materials skip all of this: the plugin checks one flag after a sync and the batch key compares one extra optional. `.ascii` scenes and `Model` nodes draw shader materials as their built-in material.
