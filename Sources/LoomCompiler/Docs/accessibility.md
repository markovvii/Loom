# Accessibility

What VoiceOver reads and does: labels, values, roles, custom actions and rows. Read it before you ship a screen with controls whose meaning is not their visible text.

[Rules](#rules) · [Modifiers](#modifiers) · [VoiceOver for rows](#voiceover-for-rows)

## Rules

1. Label every control whose meaning is not its visible text: toggles, sliders, text fields and image-only buttons.
2. A tappable view is one VoiceOver element. Its label is its first text, the other texts are its value, and Press runs its `onTap`.
3. Give a value that changes (a slider, a progress bar) an `accessibilityValue` in words.
4. Actions that need a gesture (swipe actions, reorder, a menu) need a VoiceOver path too: `onMenu` is "show menu", `.reveal` and `.onMove` add their own actions, anything else takes `accessibilityAction`.
5. `accessibility(role: "none")` hides decoration from VoiceOver.

```loom
state alerts = true
state volume = 40

VStack(spacing: 12) {
    HStack { Text("Alerts"); Spacer(); Toggle(isOn: $alerts).accessibilityLabel("Alerts") }
    Slider(value: $volume, min: 0, max: 100).accessibilityLabel("Volume").accessibilityValue("\(round(volume)) percent")
    Button { Image("trash") }.onTap { emit("delete") }.accessibilityLabel("Delete")
}.padding(16)
```

## Display settings

### env.reduceMotion and env.reduceTransparency

`env.reduceMotion` and `env.reduceTransparency` are true while the system's Reduce motion and Reduce transparency display settings are on. Like `env.rtl` they are ordinary state slots, declared only in a document that reads them, and every `LoomView` and `LoomLayerHost` keeps them up to date, so views and `onChange(of: env.reduceMotion)` follow a change while the screen is open:

```loom
Circle().fill(.accent).frame(width: 24, height: 24)
    .opacity(env.reduceTransparency ? 1 : 0.6)
    .animation(duration: env.reduceMotion ? 0 : 0.3)
```

For animations the host drives itself, read the document slots (for example, `runtime.value(of: "env.reduceMotion")`) instead of observing the system separately.
Loom reads `LoomAccessibilityDisplay.reduceMotion` and `.reduceTransparency`. Tests can replace these providers and call `LoomAccessibilityDisplay.refresh()`. `loom test` runs with both settings off regardless of system preferences. To test reduced motion or transparency, set the state the document derives from those settings.

## Modifiers

### accessibility

`accessibility("label", role:, value:, help:, selected:, unclippedFrame:)` (also `accessibilityLabel`, `label`; `accessibilityRole`, `accessibilityValue`, `accessibilityHelp`, `accessibilitySelected`)

Sets what VoiceOver reads. `role` is `"button"`, `"checkBox"`, `"radioButton"`, `"staticText"`, `"link"`, `"image"`, `"slider"`, `"levelIndicator"`, `"progressIndicator"`, `"group"`, `"groupWithChildren"` (a named group with its children), `"sensitive"` (text shown to accessibility only while VoiceOver runs, for secrets) or `"none"` (hides the view and its subtree).
Child queries for named groups reuse the current accessibility tree within the same render. Loom refreshes it after edits, scrolling, or changes to its native accessibility context.
`selected` exposes the selected state separately from the value.
An app-trusted element can set `unclippedFrame: true` (`accessibilityUnclippedFrame`) to report its whole frame while partly visible.

### accessibilityAction

`accessibilityAction("Name") { actions }` (`onAccessibilityAction`): a VoiceOver custom action. A list of names adds one action per name, and the block gets `action`, the index of the chosen name: `.accessibilityAction([l10n("Common.Previous"), l10n("Common.Next")]) { step(action == 0 ? -1 : 1) }`.

### accessibilityAdjustable

`accessibilityAdjustable(increment: { actions }, decrement: { actions })` makes any view adjustable with VoiceOver, as the built-in `Slider` is: VoiceOver's increment (VO-Up) runs the first block and decrement (VO-Down) the second, then the view updates and VoiceOver announces its new value. Give the value with `accessibility(…, value:)` so there is something to announce.

    state size = 0.5
    Rect().frame(width: 30, height: 240)
        .onDrag { size = max(0, min(1, 1 - (y + dy) / 240)) }
        .accessibility("Brush size", value: "\(round(size * 100))%")
        .accessibilityAdjustable(increment: { size = min(1, size + 0.1) }, decrement: { size = max(0, size - 0.1) })

Both blocks are required; the compiler joins them into one `onAccessibilityAdjust` action. Without an explicit `role` the view reads as a slider; an explicit role, `onTap` (a button) or `role: "none"` wins.
A disabled view refuses increment and decrement. The modifier adds no Tab stop and no keyboard handling: arrow keys reach the document through `on key`. Views without it expose increment and decrement only on `Slider`, as before.

### onAccessibilityPress

`onAccessibilityPress { actions }` sets the default press action of an app-trusted element when it differs from `onTap`.

## VoiceOver for rows

A tappable view is one element: its label is the first text inside (or its own label), the other texts are its value, a descendant's `help:` is its help. It is a check box or radio button with a 0/1 value when it holds a `Toggle` or a view with that role, and `disabled(true)` reports it disabled. Press runs `onTap`, show menu runs `onMenu`.
While a control inside it has the keyboard focus, that control is an element of its own with its own name, role and Press.
Two rows with the same label get the preceding header as a prefix; trailing chevrons are dropped. A markdown text that is one link is a link; other links are its children. Movable rows get Move Up and Move Down actions.
