# Input

Pointer actions, feedback, key routing, focus, text input, list selection and drag and drop.

[Rules](#rules) · [Pointer actions](#pointer-actions) · [Pointer feedback](#pointer-feedback) · [Keys](#keys) · [Focus](#focus) · [Text input](#text-input) · [Keyboard selection in a list](lists.md#keyboard-selection-in-a-list) · [Drag and drop](#drag-and-drop)

## Rules

1. Action modifiers run a block: `.onTap { … }`, `.onDoubleTap`, `.onLongPress`, `.onHover`, `.onDrag`, `.onMagnify`, `.onRotate`, `.onPress`, `.onScroll`, `.onSwipe`, `.onMenu`, `.onLink`, `.onChange`, `.onDrop`. Blocks read the table values as plain names.
2. The deepest view with a handler under the pointer gets the event; `.disabled(true)` turns a view's handlers off (see `disabled`).
3. Keys go to the focused control first (Space and Return activate it, arrows move a slider), then to a focused text field, then to the document's `on key(name, modifiers)`.
4. `on key` receives keys only when no text field has focus. Use `on fieldKey` for keys typed into fields in the app's screens and add-ons.
5. Tab and Shift-Tab traverse buttons, tappable views, toggles, sliders and text fields in document order. Escape clears focus. Each enclosing scroll view reveals a focused button.
6. A text field writes its binding on every edit and runs `.onChange`; Return runs its `.onTap`.
7. Drag updates render without animation to follow the pointer. The release update animates with the view's curve.
8. Tests drive taps, menus, keys, focus, typing, scrolling and swipes. They cannot drag, hover or drop. Put that work in a `func` or `on` handler and test it with `handle`.

| Action | Runs | Values |
|---|---|---|
| `onTap` (`action`) | on mouse up, Space or Return when focused | `x`, `y` in the view, `rootX`, `rootY` in the document, and `modifiers` from the activating mouse event when the block reads them |
| `onDoubleTap` | on the second click's mouse up | `x`, `y` in the view |
| `onLongPress` | after a 0.35 s hold without moving | none |
| `onHover` | when the pointer enters and leaves, and on each move when the block reads `x`, `y` | `hovering`, `x`, `y` |
| `onAppear`, `onDisappear` | after the update that creates the view, and after the one that removes it; in a lazy list once per realised key | none |
| `onDrag` | while dragging (after 3 pt) and once on release | `dx`, `dy` since mouse down, `ended`, `x`, `y` of the mouse-down point, `vx`, `vy` velocity, `began` on the first call, `modifiers` held |
| `onPress` | on mouse down (`pressed` true) and on mouse up or cancel (`pressed` false) | `pressed`, `x`, `y` in the view |
| `onScroll` | on every trackpad or wheel scroll event over the view | `dx`, `dy`, `phase`, `momentum`, `x`, `y` in the view, `t`, `precise`, `modifiers` |
| `onMagnify` | on every trackpad pinch event over the view | `magnification` (change since the last event), `ended`, `x`, `y` in the view, `cancelled` |
| `onRotate` | on every trackpad rotation event over the view | `degrees` (change since the last event, counterclockwise positive), `ended`, `x`, `y` in the view, `cancelled` |
| `onSwipe` | at the end of a horizontal trackpad swipe over 50 pt | `direction`: 1 next, -1 previous |
| `onMenu` | on right click, Control-click, VoiceOver "show menu" | `x`, `y` in the view, `rootX`, `rootY` in the document |
| `onLink` | on a click on a `markdown()` link | `url` |
| `onTextAction` | on a host text action range or hotspot, or when a click reveals a spoiler | `phase`, `id`, `payload`, `x`, `y`, `width`, `height` |
| `onChange` | when a control or a written slot changes | `newValue` |
| `onDropHover`, `onDrop` | while a drag hovers, on drop | `hovering`, `kinds`, `files`, `text` |

## Pointer actions

### onTap

`onTap { actions }` (alias `action`)

Runs on mouse up over the view or on Space or Return when focused. Drags never tap. Controls also run their own action. `TextField` taps on Return and `Toggle(value:)` taps only without `.onChange`.

Clicks supply `modifiers` as in `on key`, otherwise the list is empty. Read `x`, `y` for view coordinates and `rootX`, `rootY` for document coordinates. Document names take precedence. Keyboard, VoiceOver and `tap("id")` use the view centre. Text fields and `Segments` supply values without coordinates.

### onDoubleTap

`onDoubleTap { actions }` runs on double-click mouse up with the click point `x`, `y` in the view. `onTap` still runs on each click.

### onLongPress

`onLongPress { actions }` runs after a 0.35 s hold with at most 2 pt of movement. The following mouse up never taps.

`onLongPress(delay: seconds) { actions }` (or adjacent `.longPressDelay(seconds)`) overrides the 0.35 s default (`LoomView.longPressDelay`). A shorter click still taps.

`.windowPointerPress()` uses the window's hit test at release for taps and long presses. Releasing over a sheet, native view or window above the view does nothing. Moving the window cancels the press.

With `delay:` and `onDrag` on the view or an ancestor, the long press starts the drag. Later moves run `onDrag`, and release runs it with `ended`:

    Tile(item).onLongPress(delay: 0.25) { lifted = item.id }
        .onDrag { if ended { drop(item.id, dx, dy); lifted = "" } else { liftOffset = [dx, dy] } }

### tapOnPress

`tapOnPress()`: runs `onTap` on mouse down with the modifiers held at that point.

### onHover

`onHover { actions }` gets `hovering` true on pointer entry and false on exit, as in `.onHover { playing = hovering }`.
Reading `x` or `y` also triggers the block on each move over the view, including a press, with view coordinates. Exit passes `hovering` false and the last point: `.onHover { picker.hover(hovering, x, y) }`.

### onAppear, onDisappear

`onAppear { actions }` runs once after the update that creates the view. `onDisappear { actions }` runs once after the update that removes it. Lazy lists follow the row key (the `lists` topic): `Tile(it).onAppear { emit("load", it.id) }`.

### onDrag

`onDrag { actions }`

    state pos = 0
    Circle().fill(.accent).frame(width: 40, height: 40).offset(x: pos)
        .onDrag { if ended { withAnimation(0.3) { pos = 0 } } else { pos = dx } }

Runs during a drag over the view after 3 pt of movement (see `dragThreshold`). `dx`, `dy` give translation since mouse down, `ended` is true once on release, and `x`, `y` give the mouse-down point in the view. Use state to follow the pointer and settle on `ended`. A drag never taps.

`modifiers` lists held keys as in `on key` (`"shift"`, `"cmd"`, `"option"`, `"ctrl"`), so Shift can unlock an aspect ratio. `vx`, `vy` give the `NSPanGestureRecognizer` velocity estimate in points per second over the last 80 ms of moves. `vx` follows reading direction like `dx`.
Release reports 0 velocity after more than 80 ms at rest. `began` is true only on the first call, even if that call is the release. Use velocity to fling on release:

    .onDrag { if ended { withAnimation(.spring) { pos = abs(vx) > 600 ? (vx > 0 ? 160 : -160) : 0 } } else { pos = dx } }


In lazy lists, drag and `onPress` follow the row key. After recycling, moves, the single `ended` and `onPress(false)` reach the view for that key or the original view's block if the key is gone. `dx`, `dy` still use the mouse-down point.
### dragThreshold

`dragThreshold(points)` sets how far the pointer must move from mouse down to start `onDrag`. `dragThreshold(0)` starts it on the first move, even by 1 pt or 2 pt. At this threshold, releasing elsewhere without a drag event runs the block once with `ended`. A release without movement still taps.

    state size = 0.5
    Rect().frame(width: 30, height: 240)
        .onDrag { size = max(0, min(1, 1 - (y + dy) / 240)) }
        .dragThreshold(0)

The default is `LoomView.dragThreshold` (3 pt). The threshold applies to that drag and, when the view with `onDrag` is under the mouse-down point, to the taps it covers, like `LoomView.dragThreshold`. Other views keep their own slop, so a tap that moves 1 pt and releases inside still taps there. Negative values count as 0.

### onPress

`onPress { actions }` runs with `pressed` true on mouse down and once with `pressed` false on mouse up or cancellation. Leaving the window or starting another press cancels it.
`x`, `y` give view coordinates. Cancellation reports the last point the view saw.
The false call follows a drag on the same view, a long press or release outside. Control-click opens the context menu instead. If something swallows mouse up, another press or the view leaving the window ends the press.
Runs alongside `onTap`, `onDrag` and `onLongPress` on the same view without changing them. The deepest handler under the pointer wins. `disabled` turns it off.
`loomc test` cannot press. Put the work in a `func` or `on` handler and test it with `handle`.

### onScroll

`onScroll { actions }` consumes every trackpad or wheel scroll event over the view, preventing scrolling below it.
`dx`, `dy` give the event's `scrollingDeltaX` and `scrollingDeltaY` in points when `precise` is true (trackpad) and lines for a mouse wheel. `x`, `y` give view coordinates. `t` is the timestamp in seconds, and `modifiers` lists held keys as in `on key` (`"shift"`, `"cmd"`, `"option"`, `"ctrl"`).
`inverted` is true for deltas inverted from the device (natural scrolling). `inverted ? dx : -dx` follows the fingers in either setting.
Trackpad `phase` is "began", "changed", "ended" or "cancelled". A plain wheel passes "". `momentum` is true during inertia after a finger lift. `momentumPhase` is then "began", "changed", "ended" or "cancelled" ("" otherwise), so a view can settle when inertia stops.
The deepest handler under the pointer at "began" gets the whole gesture and its momentum, even if the pointer leaves. After the gesture ends, momentum events are swallowed until inertia stops, even if the view is gone. Leaving the window ends a live gesture with phase "cancelled". A plain wheel checks the view under the pointer on every event.
Gestures that start over no handler and their momentum scroll normally. Documents without `onScroll` behave as before.
`loomc test` cannot scroll this way. Put the work in a `func` or `on` handler and test it with `handle`.

### onMagnify, onRotate

`onMagnify { actions }` and `onRotate { actions }` route every event of a trackpad pinch or rotation to the deepest handler under the pointer at the start.
During a view's `onDrag` or `onPress`, pinches or rotations anywhere in the window go to its own `onMagnify` or `onRotate`, so a lifted item can scale mid-drag.
`onMagnify` gets `magnification` (change since the previous event, as `NSEvent.magnification`: scale by `1 + magnification`) and `ended`.
`onRotate` gets `degrees` (change since the previous event, counterclockwise positive) and `ended`. `ended` is true on the final event.
Both get `x`, `y` in view coordinates and `cancelled`, true on the final event if the system cancelled it or the view left its window (`ended` is also true).
Both are opt-in, run alongside `onDrag` on the same view, never tap and update without animation.
`loomc test` cannot send these gestures. Put the work in a `func` or `on` handler and test it with `handle`.

### onLook

`onLook { actions }` enables mouse look for games (pointer lock). Clicking the view locks the pointer, focuses the document and hides the cursor in place.
Moves and drags run the block at most once per frame with `dx`, `dy` (points since the last call, positive `dy` is down) and `locked` true. The locking click runs nothing else. Later clicks run `onTap` and `onPress` at the lock point, so a game can shoot.
The block runs once at lock start with `dx`, `dy` 0 and `locked` true, and once at the end with `locked` false, so a game can pause or show "click to play".
Lock ends on Esc (the document still gets `on key("escape")`), loss of document keyboard focus, the window ceasing to be key or visible, a sheet, menu or modal opening, app deactivation,
right click, Control-click, a Command shortcut, or the view or handler's view leaving the screen or becoming disabled.
During lock, scroll, swipe, pinch and rotation go to the document's `onScroll`, `onSwipe`, `onMagnify` and `onRotate` without scrolling anything else.
Only an unmodified click on the view in the active app's key window starts the lock. Timers, actions and keys cannot. A control above the view at that point takes the click instead. The host shows "Press Esc to exit" when locking.
`loomc test` cannot lock the pointer. Put the look math in a `func` or `on` handler and test it with `handle`.

### yieldsToControls

`yieldsToControls()` (or `yieldsToControls(cond)`) makes `onDrag`, `onPress`, `onMenu`, `onScroll`, `onMagnify` or `onRotate` yield to a control drawn above the view at the pointer.
Controls include buttons, views with `onTap`, `onLongPress` or `onPress`, sliders, segmented controls, toggles, text fields, scroll views and lists. Controls inside the view do not count.
Drags, presses, pinches and rotations that start over such a control leave tracking to it. Right click or Control-click there skips the view's `onMenu`. A control with its own `onMenu` opens that menu. For `onScroll` only scroll views and lists above the view count, and they scroll normally.
"Above" means later in document order. Depth-ordered containers honour `zIndex`. Document order still applies in a `belowNatives()` plane.
A disabled control without onTap does not count; a disabled view with onTap, a text field, a scroll view or a list still does.
Without the modifier, the handler claims the gesture regardless of what draws above it.

### takesFocus

`takesFocus(false)` keeps a click on the view from making the `LoomView` first responder, preserving focus in a text field elsewhere. A control above the view still takes focus if clicked.
`takesFocus(true)` is the default. Documents without the modifier do no extra work on click.

### busy

`busy(cond)` marks a control waiting for its own action, such as a server write.
While `cond` is true, clicks, Return, Space, VoiceOver presses and custom accessibility actions do nothing on the view or its contents. Hover and press effects stay off.
The control keeps its colours and size, so a spinner can show its status. `disabled` dims it.

    Row { RowTitle(text: "Revoke Link"); Spacer(); if revoking { InfiniteProgress(nil, lineWidth: 1.5).frame(width: 16, height: 16) } }
        .onTap { revoke() }
        .busy(revoking)

VoiceOver reads `Loading` after the control's value, announces `Loading` once the wait exceeds 0.25 s and `Done` when the last busy view in the document ends, unless an alert or sheet took focus.
Waits under 0.25 s announce nothing. Hosts set the words with `LoomView.busyLoadingText` and `LoomView.busyDoneText` or receive them with `busyAnnouncer`.
Pair with `exclusive on` (the `state` topic) so the handler ignores a second run. Documents without the modifier do no extra work.

### focusedField

`focusedField` is the id of the focused `TextField`, `SearchField`, `TokenField` or `CodeField` (or the nearest ancestor id), or `""` when none has focus. It is read-only and updates on focus changes, including `focus("id")` in tests. Use it for field chrome:
`FieldChrome(focused: focusedField == "search") { SearchField("Search", text: $query, chrome: false).id("search") }`.

### focusable

`focusable(false)` (or `focusable(cond)` with a false value) excludes the view and its controls from Tab and Shift-Tab traversal, including tappable swatches, buttons, sliders and fields. Mouse input, `onTap`, `onDrag`, VoiceOver actions and `ui.focus(id)` still reach it.

    Rect().fill(color).frame(width: 32, height: 32)
        .onTap { picked = color }
        .focusable(false)

`focusable()` and `focusable(true)` are the default. Documents without the modifier keep their Tab order.

### onSwipe

`onSwipe { actions }` runs when a horizontal trackpad swipe over the view ends after more than 50 pt. `direction` is 1 (content moved left, next) or -1. Vertical gestures and mouse wheels scroll normally.

### onMenu

`onMenu { actions }` runs on right click, Control-click and VoiceOver "show menu". The nearest handler wins. Control-click never taps. `x`, `y` give view coordinates and `rootX`, `rootY` document coordinates for opening a document menu at the pointer (the `overlays` topic). On `Segments`, `segment` is the index under the pointer (-1 outside the segments).
Document-defined names such as state `x` keep their meaning. Tests use `menu("id")` at the centre or `menu("id", x: 30, y: 10)`. In a host, `ui.menu` opens at the click.

### onLink

`onLink { actions }` receives `url` when a link in `markdown()` text inside the view is clicked: `onLink { emit("link", url) }`. Without this modifier the document's `on link(url)` handler runs.

### onTextAction

`onTextAction { actions }` handles host text action ranges and hotspots inside the view (the `hosting-surfaces` topic). It receives `phase` (`tap`, `menu`, `enter`, `exit`), `id`, `payload` and the action rect in text view coordinates `x`, `y`, `width`, `height`: `onTextAction { if phase == "tap" { emit("open", id, payload) } }`.
A click that reveals a spoiler in a `Text` inside the view runs the handler once with `phase` `reveal`, `id` `spoiler`, a nil `payload` and the text bounds. To remember the reveal, use `state shown = false` and apply `Span(code).spoiler()` only while `!shown`.

### onScrub

`onScrub { actions }` on a `Slider(lineWidth:)` receives `phase` (`"start"`, `"move"`, `"end"`, `"hover"`) and `value` while the bar is pressed, dragged or hovered (the `metrics` topic, Slider).

### disabled

`disabled(cond)`: dims a control and turns its handlers off. Only `onTap` still runs, so a screen can say why it is off, but not on a `Button`. Tests read `element(id).disabled`.

### hitThrough

`hitThrough()` (or `hitThrough(cond)`) passes clicks to native views below a raised overlay (the `hosting` topic). Taps, hover and menus of Loom views are unaffected.

### blocksPaging, swallowsScroll

`blocksPaging()` (or `blocksPaging(cond)`) on a view drawn over a `Pager`: a horizontal swipe that starts over it
(or over anything inside it) does not page the `Pager` under it, so a tab strip over the pages keeps its own wheel handling.
Put it on the strip itself, not on a wider container, so margins around the strip still page.
The flag counts only when the topmost drawn view under the pointer is the flagged view or inside it;
a drawn decoration above it (even a `hitThrough` one) hides the flag there. Other documents behave as before (`lists`, Pager).

`swallowsScroll()` (or `swallowsScroll(cond)`) on the root view of an overlay that covers other content, such as the `ZStack` of a preview card.
While the topmost drawn view under the pointer is that root or anything inside it, the wheel and trackpad scroll stop there.
Scroll views, `Segments` strips, reveal rows and pagers below do not move.
A sibling drawn over a flagged rect hides it, so flag the root that contains the fill-size content, not one background rect.
The decision is made for each event, not latched for a gesture. A gesture already paging a `Pager` finishes first.

### reveal edge

A row with swipe actions inside a `Pager` blocks the pager's swipe over its whole width, so tabs of rows could not be swiped.
`.reveal(leading: […], trailing: […], edge: 60) { … }` lets the row claim a horizontal swipe only within 60 pt of its leading or trailing side (the `metrics` topic, Swipe action options).
A swipe that starts farther in pages the `Pager`; while a row with `edge` is open the `Pager` waits. `edge` may be state; without it nothing changes. Outside a `Pager` it still limits where a swipe starts the reveal.

## Pointer feedback


### hoverColor, pressColor

`hoverColor(.token)` and `pressColor(.token)` set the background while hovered and while pressed (rows use `.highlight`). A palette-only theme switch refreshes the active fill in place. With `animation(s)`, pointer-driven fill changes animate.

### ripple

`ripple(.token)` grows a circle of that colour from the press point to the farthest corner while the view is pressed (0.65 s, ease-out), clipped to the view's bounds and corners, above its background and below its children; release fades it out in 0.2 s while it keeps growing. A view with a ripple doesn't dim on press. Pair it with `hoverColor` for rows and flat buttons.

### pressOpacity, pressScale

`pressOpacity(x)`: the opacity a pressed view dims to (default 0.6; `1` gives no feedback). `pressScale(s)`: the view springs to scale `s` while pressed instead of dimming (`0.97` shrinks).

### hoverImage, pressImage

`hoverImage("name")` and `pressImage("name")` on an `Image`: the image shown while the enclosing button is hovered or pressed; `hoverTint(.token)` and `pressTint(.token)` tint an image (as a template, like `tint`, replacing the image's own `tint` while the state lasts) or colour a text instead.

### cursor

`cursor("pointingHand")`: the pointer shape over the view: `arrow`, `pointingHand`, `iBeam`, `crosshair`, `openHand`, `closedHand`, `resizeLeftRight`, `resizeUpDown`, `operationNotAllowed`, `dragCopy`, `contextualMenu` and the other `NSCursor` names. The deepest view with a cursor wins.

### tooltip

`tooltip("Full name.pdf")` (alias `help`): the system help tag shown after the hover delay.

### haptic

`import haptic`, then call it from an action. `haptic.tap(kind)` plays one Force Touch trackpad tap: `"generic"` (the default), `"alignment"` (a snap into place) or `"levelChange"` (a step to a new level, the strongest).
`haptic.tap(kind, "drawCompleted")` waits for the window's next display pass, so the tap lands with the frame that shows the change.
`haptic.pattern(steps)` plays a rhythm: strings are taps, numbers are pauses in milliseconds (taps stay at least 20 ms apart), and a new pattern replaces the one playing.

```loom
import haptic
state level = 1
VStack(spacing: 8) {
    Text("Level \(level)")
    Button("Level up") { level += 1; haptic.tap("levelChange") }
    Button("Combo") { haptic.pattern(["generic", 60, "generic", 120, "levelChange"]) }
}
```

Taps supplement visible feedback. They require a finger on a Force Touch trackpad and do nothing on a mouse or a Mac without one.
Nothing plays while the view is hidden, occluded or minimised or the app is in the background.
Untrusted and user documents (Telegram add-ons) feel it only as the result of a user action: within 2 s of a click, key or command the view handled, so an awaited reply or an `on arrive` right after the click still counts.
They get at most 4 calls per action, 8 taps a second and patterns of 8 taps within 1 s. App documents have no action rule, 30 taps a second and patterns of 16 taps within 2 s.
Hosts apply add-on rules with `view.hapticBudget = .plugin`. Tests substitute a recording `LoomHaptics.performer`.

## Keys

### on key

`on key(name, modifiers, repeated) { actions }`

    on key(name, modifiers) {
        if name == "escape" && open { withAnimation(0.2) { open = false } }
        else if name == "down" && contains(modifiers, "shift") { extendTo(sel + 1) }
        else if name == "down" { sel = min(sel + 1, count(rows)) }
    }

- Names: `"left"`, `"right"`, `"up"`, `"down"`, `"escape"`, `"pageUp"`, `"pageDown"`, `"home"`, `"end"`, `"return"`, `"delete"`, `"forwardDelete"` and `"space"`; `modifiers` (optional) is a list of `"shift"`, `"cmd"`, `"option"`, `"ctrl"`.
- `on key(name, modifiers, repeated)` passes `repeated` true on held-key auto-repeat. A stepper that moves once per press acts only `if !repeated`.
- The app's screen host adds `"search"` (Cmd+F), `"tab"`, `"cmd0"`…`"cmd9"` (Cmd+0…9), `"cmdR"` (Cmd+R) and `"cmdT"` (Cmd+T). Other keys, letters and shortcuts are the host's.
- **Shortcut keys.** A `LoomView` with both `routesKeys` and `routesShortcutKeys` (every add-on view except overlays) also gives `on key` `"tab"` and the Control and Command letter and digit shortcuts that no menu item took.
- They are named by the lowercase letter or digit with its modifiers: Control+L arrives as `("l", ["ctrl"])`. Option and Shift alone never make a shortcut, so typing is never routed. A key press routed this way counts as a direct user action, as a click does, while its handler runs.
- **Order.** A key goes first to the focused control (Space, Return and Escape on a focused control, Left and Right on a focused slider), then to a focused text field, then to `on key`. `loomc`, the editor and a `LoomView` with `routesKeys` route keys this way; the app's screen host routes them with its own priorities (before `meta done` and before a focused text field).
- **Passing.** The host screen consumes every key `on key` receives unless the handler calls `ui.pass()`. Pass unhandled keys so Backspace still edits fields.
- **Tests.** `key("down")`, `key("shift+down")`, `key("shift+tab")` send a key as the user would; after `focus("id")` the focused control gets it first.

### on fieldKey, on paste

`on fieldKey(name, id, send, modifiers)` runs before `on key` while one of the screen's text fields has focus, with the field's `id`, `send` true when Return matches the user's send key, and the `modifiers` list as in `on key`.

`on paste(id, text)` runs on a paste into a field (host only). Each takes the key or paste unless it calls `ui.pass()` (`plugin.passKey()` in an add-on). Tests call them with `handle("fieldKey", args: ["return", "composer", true])`.

In the app's screens the host decides which keys reach it. In a `LoomView` with `routesShortcutKeys` (add-ons) the engine routes the keys typed into the document's own fields: `"up"`, `"down"`, `"tab"` (Shift+Tab has `"shift"` in `modifiers`), `"escape"`, `"pageUp"`, `"pageDown"` and the Control and Command letter and digit shortcuts.

Return still runs the field's `.onTap`, as a direct user action. Characters, editing keys and paste stay with the field, a `.secretField` never routes, and keys typed into another view (the app's composer, another window) never arrive. A command history and Tab completion for a prompt:

    state line = ""
    state history = []
    state back = 0
    TextField("Command", text: $line).id("prompt").onTap { history = history + [line]; back = 0; line = "" }
    on fieldKey(name, id, send, modifiers) {
        if id != "prompt" { plugin.passKey() }
        else if name == "up" && back < count(history) { back += 1; line = history[count(history) - back] }
        else if name == "down" && back > 0 { back -= 1; line = back == 0 ? "" : history[count(history) - back] }
        else if name == "tab" { line = complete(line) }
        else if name == "l" && contains(modifiers, "ctrl") { history = [] }
        else { plugin.passKey() }
    }

With `.secretField` focused, `on paste` gets empty `text`. The host reads the clipboard.

### on swipe

Host only. `on swipe(direction)` runs on a three-finger swipe anywhere in the window (`direction` -1 previous, 1 next); two-finger swipes reach `onSwipe` instead.

## Focus

Tab and Shift-Tab move focus through buttons, tappable views, toggles, sliders and enabled text fields in document order, with a focus ring; Space or Return activates the focused control, the arrows move a focused slider, and Escape clears focus. A host can focus a field with `ui.focus(id)`; tests use `focus("id")`.

A tappable view is one stop, followed by the controls inside it in document order; a `Button` is one stop with its contents. Shift-Tab visits the same stops in reverse. Disabled views and views under `accessibility(role: "none")` are not stops, except text fields.
Tab and Shift-Tab visit only the chosen `ViewThatFits` alternative or selected `Pager` page.
Switching alternatives or pages clears focus from controls in the outgoing one.
`focusable(false)` excludes the view and its contents, like native controls outside the key-view order. See `focusable`.

## Text input

`TextField("placeholder", text: $slot)`, `SearchField`, `TokenField`, `CodeField` (the `controls` topic)

    TextField("Message", text: $draft).lineLimit(5).fillWidth().onTap { sendDraft() }.id("composer")

- Each edit writes the binding and runs `.onChange` with `newValue`. Return runs `.onTap`. A slot correction in `onChange` replaces the field's text and moves the caret to the end.
- `.lineLimit(n)` with n ≥ 2 wraps and grows the field up to n lines; Shift-Return and Option-Return add a line.
- `.allow("[0-9.,]")` rejects edits that don't match, `.secure()` hides the text, `.limit(n)` caps its length.
- `.secretField("name")` keeps a password or code out of state: no `text:` / `code:` binding, `onChange` gets only `kind` and `length`, `onTap` no arguments, and the host receives the text through `LoomView.bindSecretField` (the `controls` topic).
- Tests type with `type("id", "text")` (appends), and press Return with `focus("id")` then `key("return")`.

## Drag and drop

### dropKinds

`dropKinds("files,image,text")` sets accepted kinds for a view with `onDropHover` or `onDrop` (default all three).

### onDropHover

`onDropHover { actions }` gets `hovering` true when a drag of an accepted kind enters and false on exit or drop. Every accepting view under the pointer reacts, including a screen-wide target and its hovered card. `kinds` lists the drag's contents. Below `app` trust, `files` and `text` stay empty until the drop.

### onDrop

`onDrop { actions }` runs on the innermost accepting view under the pointer with `kinds`, `files` (paths), `text` and `pasteboard` (the drag pasteboard's name, for a library).
Native text fields take drags over themselves unless an accepting `.aboveNatives()` view covers them. Its frame takes every drag of an accepted kind, as a screen-wide drop overlay would. Other drags reach the fields. Put drop cards inside the overlay so it stays targeted as the pointer crosses them.

### Host drop targets

To accept a host pasteboard type, such as a chat dragged onto a folder tab, assign a `LoomHostDropTarget` to `LoomView.hostDrop` without wrapping the view in an `NSView` subclass. The view registers `dropTypes`, sends matching drags to `update`, `perform` and `exit`, and routes other drags to the document. It holds the target weakly.
