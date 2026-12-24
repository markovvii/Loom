# Physics (Loom2D)

Rigid bodies, joints, fields, letters, confetti, physics events and queries in a `Physics` container. Read it for anything that falls, bounces or is dragged by physics; games build on it in the `game` topic.

`Physics(fields:, seed:)` and `Scene3D(fields:, seed:)` take force regions (`.gravity`, `.wind`, `.magnet`, `.vortex`, `.drag`, `.buoyancy`) and a replay seed. `.body(.soft, pressure:, compressibility:, minArea:, stiffness:, particles:, drag:)` creates a deformable ring. `.body3d(.soft, …)` uses `minVolume:` and a closed surface mesh.
Both accept `.rope`, `.chain` and `.cloth` with `pinned:` and `tear:`. In 2D, `.fluid` and `.particles` create capped droplets and grains. `.sensor`, `.breakable`, `category:`, `mask:`, `material:` and `breakImpulse:` extend rigid bodies, and `oneWay:` makes a horizontal 2D platform passable from below.
The [physics reference](../../../docs/physics.md) covers constraints, fields, event contracts, queries and limits.

```loom
import p2d
state cards = [["id": "a", "x": 30], ["id": "b", "x": 160]]
state hits = 0
state rests = 0
on collide(a, b, speed) { if speed > 400 { hits += 1 } }
on settle() { rests += 1 }

Physics(gravity: [0, 1600]) {
    for c in slice(cards, 0, 50) key c.id {
        Text(c.id).padding(14).frame(width: 150, height: 86).background(.accent).cornerRadius(16)
            .offset(x: c.x, y: 20).body(.dynamic, restitution: 0.25, drag: true).id(c.id)
    }
    Circle().frame(width: 44, height: 44).offset(x: 300, y: 300).body(.static)
}.frame(height: 560).fillWidth()
Button("Shake") { p2d.shake(900) }
```

### Physics

- `Physics` (its arguments are the container's `physics` property): `Physics(gravity: [x, y], bounds: true, scale: 50, paused: false, substeps: 4, hz: 120, seed: 1, maxBodies: n, inertia: 0) { … }` is a `ZStack` (top-leading by default) that runs a rigid-body simulation over its children.
  Units are points: gravity in points per second squared (default `[0, 1500]`), `scale` in points per metre for the solver. `bounds` puts walls on the container's edges. `paused` stops the clock. The host must link Loom2D (`Loom2D.install()`); without it, it is an ordinary `ZStack`. LoomDesktop on Linux and Windows simulates rigid bodies and joints and shows cameras, sprites and tilemaps.
- `.body(type, shape:, density:, friction:, restitution:, bullet:, sensor:, fixedRotation:, linearDamping:, angularDamping:, gravityScale:, velocity: [vx, vy], spin: degreesPerSecond, drag:, radius:, events:)` makes any element inside the container a body. `type` is `.dynamic` (default), `.static` or `.kinematic` (moves at its `velocity`/`spin`, unaffected by forces).
  `shape` is `.box`, `.circle`, `.capsule` (along the longer side) or `.rounded` (a box rounded by `radius:` or the element's `cornerRadius`); the default is `.circle` for `Circle`, `.rounded` for a view with a corner radius, else `.box`. The body starts at the element's laid-out frame plus its `.offset` and `.rotation`. `drag: true` lets the pointer throw it (a mouse joint).
  `bullet: true` turns on continuous collision against everything for small fast bodies (every dynamic body already has it against static ones). A `sensor` reports overlaps and doesn't collide.
- Bodies move their elements' layers by transform only: no relayout and no repaint per frame, one transaction per frame, a fixed 120 Hz step with interpolation. Layout still runs normally, and a re-render keeps the physics transform. The clock runs only while some body is awake and the view is on screen; a world at rest costs nothing per frame.
- Bodies are ordinary elements: spawn one by appending a row to a list that a `for` draws, remove it by removing the row, and keep the score in a state slot. Element ids (`.id(...)`) name bodies in events and actions.
- Handlers: `on collide(a, b, speed)` when two bodies start touching (ids, `""` for a body without one; speed in points per second along the normal), `on sensor(sensorId, otherId)` when a body enters a sensor, `on settle()` when the world comes to rest, `on tap(x, y)` for a click in the container that no draggable body or interactive view takes (container coordinates;
  a click on a body without `drag:` or `onTap` counts too, also when the document handles `on drag`). Up to 16 events of each kind run per frame. `Physics(eventPairs: [[2, 1]])` limits contact events to bodies whose `category:` bits match a pair (either order). A tap on a body with `onTap` runs it with the usual press states.
- Actions (`import p2d`): `p2d.push(id, dx, dy)` adds velocity, `p2d.velocity(id, vx, vy)`, `p2d.spin(id, degreesPerSecond)`, `p2d.place(id, x, y, angle?)`, `p2d.toss(id)`, `p2d.jump(id, power?, spin?)` (up with random sideways velocity and spin;
  on `.letters` text see Letters), `p2d.shake(strength?)`, `p2d.gravity(x, y)`, `p2d.wake()`, `p2d.reset()` (back to the laid-out frames), `p2d.motor(id, speed)` (the motor speed of the body's revolute and wheel joints in degrees per second, of prismatic joints in points per second).
- `p2d.glide(id, x, y, seconds)` moves a kinematic body to a point over fixed physics steps and runs `on arrive(id)` once when it gets there. A second glide replaces the first; `p2d.velocity`, `push`, `jump`, `toss` or `steer` on the body cancels the glide without `arrive`, and a glide cancels a steer. Gliding to the current position waits on the same visible-only physics clock.
- `p2d.steer(id, x, y, speed, acceleration?)` walks a dynamic or kinematic body to (x, y) on the physics clock: each step it accelerates by at most `acceleration` points per second squared (default 4 × speed) toward a velocity of at most `speed` points per second,
  slows down within its braking distance, stops within 1.5 points of the point and runs `on arrive(id)`. The body keeps colliding on the way (other bodies push it, walls stop it). `y` nil steers only x and leaves the vertical velocity to gravity (a side view).
  A new steer replaces the old one; `speed` 0 stops it. A `Sprite` on a steered body without `clip:` plays its `walk` clip while it moves and `idle` when it stops, and faces the way it goes. The document runs nothing per frame, so walking characters cost no re-render.
- Confetti (`import p2d`): `p2d.burst(x, y, count?, power?, colors?)` throws `count` pieces (default 80) up from (x, y) in container coordinates at up to `power` points per second (default 900), in up to 8 `colors` (theme tokens or hex, such as `["secondary", "#8e8e93"]`; default a bright confetti palette); `p2d.confetti(count?)` rains `count` pieces (default 150) from the top edge.
  Pieces are not bodies: they fall with the container's gravity, flutter, bounce once on the bottom edge when `bounds` is on, fade after 2.4–4 s, and are drawn by one instanced Metal layer over the container (one draw call per frame; a CALayer fallback without Metal).
  A `Physics` container with no bodies is a valid host, so any screen can wrap its content in `Physics { … }` to celebrate: `Button("Subscribe") { premium = true; p2d.burst(196, 330, 160) }`.
  With several containers, `p2d.burst(x, y, count, power, colors, physics)` and `p2d.confetti(count, physics)` name the container by its `.id` (default the first one on screen). Live pieces are capped at 300 in untrusted documents, 2000 in user documents and 6000 in app documents.
  The layer and its buffers are released when the last piece fades, and `on settle()` runs then.

### Joints

- Joints: `.joint(to: "id", kind: .spring, …)` on a body ties it to the body with that `.id` (several `.joint` modifiers per element, at most 16). Kinds:
  - `.spring` (default): `hertz:` 4, `damping:` 0.5, rest `length:` as laid out.
  - `.distance`: a rigid rod; `min:`/`max:` make it a range.
  - `.rope`: at most `max:` long, slack otherwise. With `links: n` (2…64) it is a visible chain: n physical capsule links pinned end to end, drawn as one stroked path (`width:` points, `color:`) behind the bodies.
  - `.revolute`: a pin; `lower:`/`upper:` in degrees, `motor:` in degrees per second, `torque:`.
  - `.weld`: `hertz:` 0 is rigid, more is soft.
  - `.prismatic`: slides along `axis: [x, y]` (default `[1, 0]`); `lower:`/`upper:` in points, `motor:` in points per second.
  - `.wheel`: suspension along `axis:` (default `[0, 1]`, fixed to the chassis), spring `hertz:` 4 / `damping:` 0.7, `motor:` in degrees per second. Declare it on the wheel with `to:` the chassis, or on the chassis with `to:` a round wheel, which is then pinned at its centre.
  - `at: [x, y]` is the point on this body (offset from its centre; the pin of revolute, weld, prismatic and wheel joints) and `anchor: [x, y]` the point on the other body (offset from its centre). `collide: true` lets the two bodies collide.
  - `to:` can name an element that isn't a body (the joint pins to its laid-out centre). Without `to:` the joint holds the body to its own laid-out place (or to `anchor:` in container points) and follows it when layout moves: `.body(.dynamic, gravityScale: 0).joint(kind: .spring, hertz: 3)` is a view on a spring.
    A joint whose `to:` id doesn't exist yet waits for it, and a joint dies with either body.

### Letters

- Letters: `.letters(hertz:, damping:, catchAfter:, gravityScale:, density:, friction:, restitution:, linearDamping:, angularDamping:, collide:)` on a `Text` inside the container makes every letter of its laid-out text a body when an action asks for it. At rest nothing exists (no bodies, layers or frames) and the view is the plain text.
  - `p2d.jump(id, power?, spin?)` throws each letter up (default 520 points per second, random spin up to 540 degrees per second). The letters fly under the container's gravity, and each one is caught by a spring at its own place (`hertz:` 5, `damping:` 0.55, the angle too) when it falls back through its line or after `catchAfter:` seconds (1.2).
    When all are within 1 point and 1 degree they ease the rest of the way in 0.12 s, the plain text is shown again pixel for pixel, and `on settle()` runs. `p2d.push`, `velocity`, `spin` and `toss` with that id act on every letter.
  - A letter is a grapheme cluster as shaped (ligatures, combining marks and emoji sequences stay whole; kerning, RTL and wrapping come from the text's own layout), drawn once into a shared atlas at its exact sub-pixel phase. Letters don't collide with each other; `collide: true` lets them hit the other bodies and the walls.
  - Text with spoilers, inline images, custom emoji, span backgrounds, underline or strikethrough doesn't split (the action does nothing), and a change of the text, its colour or its size ends the letters at once.
  - A bubble that hops on hover: `Text(m.t).padding(h: 12, v: 8).letters().id(m.id).background("#3a8ef6").cornerRadius(18).onHover { if hovering { p2d.jump(m.id) } }`.
- `.body(…, collide: false)` takes the body out of collisions (springs and joints still act); `rolling:` adds rolling resistance. `Physics(inertia: k)` (0…1): when a scroll view around the container scrolls by d, every dynamic body with a joint keeps k·d of its place on screen and its springs pull it back, so rows on springs wobble on fast scrolls.

### Reading physics back and queries

- Reading physics back (`import p2d`, sources): `state ball = [0, 0] from p2d.position("ball", everyMs?)` (centre in container points), `p2d.angle(id, everyMs?)` (degrees), `p2d.positions(everyMs?)` (a record `id: [x, y, angle]` of every body with an id). They update the slot at most every `everyMs` (default 100, 250 for positions;
  0 = every frame, but at least 100 in untrusted documents and 16 in user documents), once more when the world settles, and only when the value changed. Bodies keep moving by transform; only views that read the slot relayout.
- Queries (`import p2d`, pure, for actions); they read the world of the view whose action runs:
  - `p2d.body(id)`: the body at the last step as `["x": x, "y": y, "angle": degrees, "vx": vx, "vy": vy]` (container points, points per second) or nil, so a game reads a velocity without a source.
  - `p2d.pointQuery(x, y)`: the id of the body under the point (`""` for one without an id, nil for none).
  - `p2d.raycast(x1, y1, x2, y2)`: the first hit as `["id": id, "x": x, "y": y, "nx": nx, "ny": ny]` or nil (walls have id `""`).
  - `p2d.shapeCast(radius, x1, y1, x2, y2)`: sweeps a circle of `radius` points along the segment and returns the first rigid body it touches as `["id": id, "x": x, "y": y, "fraction": f]` (the circle centre at contact) or nil, so a game checks whether a ball or character fits through a gap.
- Game queries for controllers written in Loom (`import p2d`, pure, for actions): `p2d.keys()` lists the keys held now (sorted names as in `on key`), so `on fixedTick` can poll input;
  `p2d.boxCast(width, height, x1, y1, x2, y2, layers?, ignore?, oneWay?)` sweeps an axis-aligned box and returns the first solid it touches as `["id", "x", "y" (box centre at contact), "fraction", "nx", "ny" (normal out of the obstacle), "vx", "vy" (the obstacle's velocity), "oneWay"]` or nil; `ignore` skips the mover's own body and `oneWay: true` lands on one-way platforms.
  `g3d.keys()` is the same key list for `Scene3D`.

### Game input

- Game input:
  - `on key(code, down)` runs on key down (`down` true, no repeats) and on key up (`down` false, only when the handler takes two parameters). `code` is `"left"`, `"right"`, `"up"`, `"down"`, `"space"`, `"return"`, `"escape"`, `"tab"`, `"delete"` or the typed character (`"a"`). `on keyUp(code)` is also available. A click in the container focuses the view for keys.
  - `on drag(id, x, y)` runs while the pointer drags a body (`id`) or empty space in the container (`""`); `on drop(id, x, y, vx, vy)` runs when it lets go (the body's velocity, or the pointer's for empty space).
  - `on tick(dt)` runs on the physics clock at most 15 times per second in untrusted documents, 30 in user documents and 60 in app documents (`dt` in seconds since the last call). A document with `on tick` keeps the clock running while the view is visible and not `paused`, so pause it when the game isn't running.
    With `Physics(pauseAnimations: true)` the scene's layer animations also freeze while its view is hidden and resume when it reappears.

### Hit testing, poses and limits

- Hit testing follows bodies: taps, press and hover states of views inside a moved or rotated body land where the body is drawn.
- A body's `.offset` and `.rotation` only seed its pose; its `.scale`, `.rotation3D` and `.transform` stay its own and compose with the body (so `.scale(pressed ? 1.2 : 1).animation(0.2)` pulses a flying card).
- Several `Physics` containers in one document are separate worlds, each with its own coordinates, gravity and clock (up to 16 per view, 4 under an effect budget). Actions and queries that name a body go to the world that holds it.
  `p2d.gravity`, `p2d.shake`, `p2d.wake` and `p2d.reset` act on every world; `p2d.pointQuery`, `raycast`, `shapeCast` and `boxCast` ask the containers on screen in document order and return the first hit; `p2d.positions()` reads every world.
  A container nested in another one is part of the outer world. Under an effect budget all worlds share one cap of bodies and confetti pieces.
- Limits by trust (untrusted / user / app): 200 / 1000 / 4000 bodies and 100 / 1000 / 4000 joints; at most 4 solver steps per frame; untrusted documents run at 30 frames per second. Parameters are clamped (density 0.001…1000, restitution 0…1.5, friction 0…10, speeds ±20000 pt/s). A world over its frame budget (4 / 8 / 12 ms) for 30 frames in a row is paused.

### One-shot runs (plugins)

A host can give a view an effect budget (`LoomView.effectBudget`, `LoomEffectBudget.plugin` for Telegram plugins). Its physics then runs in short one-shot runs instead of continuously:
- A run lasts at most 2 seconds of visible time (also at most 240 solver steps and 240 ms of frame time), then the world freezes where it is: no more steps, confetti released, letters back in their text. Bodies keep their last pose until the document removes them.
- Each run needs a user action: a click, key press, command or drag handled by that view. The first run of a newly shown view is free; after that, a document that shows a `Physics` container, pushes a body or throws confetti from a timer or a source gets no new run (the container stays still). A user action during a run starts a fresh 2 seconds that replaces it.
- At most 300 bodies, 100 joints and 300 confetti pieces, 60 frames per second, a 120 Hz solver with at most 4 substeps and 4 steps per frame, `timeScale` at most 1. Eight frames over 4 ms in a row end the run. Only the first `Physics` container of a view simulates; the clock stops while the view is hidden.
- Design for it: start the effect in the handler of the click or command, keep it under about 1.5 seconds, and remove the container (`if`) when it ends. A world at rest before 2 seconds keeps the rest of its run for wake-ups (a removed support, a push).

### Continuous game worlds (plugins)

A budget with a continuous part (`LoomEffectBudget.pluginGame`, which Telegram gives plugin pages, tabs and emptyChat panes) lets a container marked `Physics(continuous: true)` run as a game world instead of in one-shot runs.
Without that budget (panels, modals, side panels) the same container runs one-shot runs as above; with no budget at all `continuous:` changes nothing.
- It runs while the view is on screen and focused: the clock stops while the view is hidden, minimised or occluded (`LoomFrameClock`), and also while another app is active or another window is key; it resumes by itself when focus comes back.
- It pauses after 60 seconds without a user action (a click, key, command or drag handled by the view) and when it spends more than 40 ms of main-thread time per second (physics, handlers and `on tick` together) for 3 seconds in a row.
  The next user action resumes it. A paused world keeps its bodies where they are. The document can't wake a paused world by itself.
- At most 64 dynamic or kinematic bodies and 256 static ones (all containers together), 60 frames per second, a 60 Hz solver with at most 4 substeps and 2 steps per frame, `timeScale` at most 1, `on tick` at most 30 times a second.
- `on tick(dt)`, `on fixedTick(dt)`, `camera:`, `world:`, `timeScale:` and `tickHz:` work in a continuous container. Prefer `p2d.steer`, `p2d.glide`, `p2d.velocity` and sprite clips to a per-frame integrator in `on tick`: the engine moves the layers without re-rendering the document.
- `LoomPhysicsStats` reports `continuous`, `pause` (`""`, `"idle"`, `"cpu"` or `"focus"`), `cpuMillisecondsLastSecond`, `movingBodies`, `refusedBodies` and `worlds`.
