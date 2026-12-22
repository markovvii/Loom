# Loom language

The core language: file structure, components and slots, modules, typed records and enums, libraries, expressions, locals, functions, lambdas, and `await`. State, bindings, actions, handlers and timers are in the `state` topic; views, modifiers and the standard library have their own topics.

[Rules](#rules) · [File structure](#file-structure) · [Components and slots](#components-and-slots) · [Document modules](#document-modules) · [Typed records and enums](#typed-records-and-enums) · [Libraries](#libraries) ·
[Expressions](#expressions) · [Locals](#locals) · [Functions](#functions) · [Lambdas](#lambdas) · [Await](#await) · [Closures, generic functions, and enum payloads](#closures-generic-functions-and-enum-payloads)

## Rules

1. One file is one document: optional `title`, `import`s, `type`s, `state` slots, `component`s, `func`s, `on` handlers, then the root views.
2. Components are inlined at compile time; modifiers at the call site apply to the component's root view.
3. Expressions are pure: they read state, locals and parameters and call pure functions. Effects happen only in actions (the `state` topic).
4. Numbers need no casts; `/` is real division.
5. A `let` inside a view block names a value once for the views after it.
6. Lambdas (`x => e`) go to collection functions and `fn` parameters; they cannot be stored.
7. Every expression is bounded: steps, recursion depth and string size have limits, and over a limit the result is `nil`.
8. `await` is allowed only inside actions.

```loom
title "Settings"
state notifications = true
state items = [["id": 1, "title": "One"]]

component Row(title, value = "") {
    HStack { Text(title); Spacer(); Text(value).color(.secondary) }.padding(h: 12, v: 8)
}

VStack(spacing: 12, alignment: .leading) {
    Text("Hello \(count(items))").font(.title)
    Toggle(isOn: $notifications)
    Button("Add") { withAnimation { items.append(["id": 2, "title": "Two"]) } }
    if notifications { Text("On").transition(.fade) } else { Text("Off") }
    for item, i in slice(items, 0, 20) key item.id { Row(title: item.title, value: "#\(i)") }
}.padding(16).background(.surface)
```

## File structure

- `title "…"`: an optional document title.
- `state name = constant` (also `let`/`var` at the top level): a state slot (the `state` topic, Slots).
- `component Name(param, param = default) { … }`: a compile-time component.
- `func`, `on`, `type`, `enum`, `import`, `meta key = constant` (host presentation keys, the `screens` topic).
- Everything else is a root view; several roots are stacked vertically.
- `//` and `/* */` are comments. `;` separates statements on one line.

## Components and slots

`component Name(a, b = default) { views }`

```loom
component MessagePanel(title = "Messages", caption = title + " today", row) {
    VStack(spacing: 8) {
        slot header { Text(caption).bold() }
        content
        slot rowDetails(row)
        slot footer { Text("End of messages").color(.secondary) }
    }
}

MessagePanel(row: ["text": "Hello"]) {
    slot header { Text("Inbox").bold() }
    slot rowDetails(message) { Text(message.text) }
    Text("Today")
}
```

- Parameters are expressions; a default can use an earlier parameter. A parameter can carry a binding: `component Field(text) { TextField(text: text) }` used as `Field(text: $name)`.
- Component names must be unique within a document or module.
- `content` is where the caller's trailing `{ … }` goes. `slot name { fallback }` declares a named slot; a declaration with no block must be supplied by the caller. `slot name(args)` passes arguments to the caller's block, which binds them by position and can read the caller's locals.
- Modifiers at the call site apply to the component's root view after its own, so a call-site `.id("a")` replaces the `.id` the component gives its root. Give each call its own id at the call site.
- Field events are the exception: when a call carries `.onChange` or `.onFocus`, its root is not a field and the component holds exactly one field outside a loop, those two modifiers and the call's `.id` go to that field, and the layout modifiers stay on the root. So a skin can wrap a bare field in its own chrome without breaking the caller's handlers.

## Document modules

Shared views and helpers live in another `.loom` file, for example `components.loom`:

<!-- fragment -->
```loom
let caption = "Inbox"
func displayTitle(text) = trim(text)
component Tile(text = caption) { Text(displayTitle(text)).padding(8) }
```

<!-- fragment -->
```loom
import components from "./components.loom"
VStack {
    components.Tile()
    Text(components.displayTitle(components.caption))
}
```

- `import "./components.loom"` brings the names into scope directly; `import name from "…"` puts them under `name.`.
- A module may declare `type`, `enum`, `component`, pure `func` and constant `let` (optionally `export`). Duplicate names and import cycles are compile errors. A function’s type parameters shadow module types of the same name within that function.
- Paths are relative to the importing file and stay inside the nearest enclosing `Loom` folder (or the input folder). A module has no views, so compiling it alone fails with `no views`; `loomc compile --skip-modules` reports it as a module.
- Imports resolve when compiling; a compiled screen loads without the module files. The compiler reuses the parsed definitions of embedded `loom:` modules across recompiles. File imports are read and parsed for each compilation.
- A host may register its own modules under a scheme of its own, such as `import "telegram:dates"`, with `LoomHostModules.register(path, text:)`. They resolve like `loom:` modules in every document the host compiles, so documents in different `Loom` folders share one module; a registered module's text is part of the screen build identity, so changing it rebuilds the screens.
- A host prelude may declare top-level constant `let`s next to its components, for shared design values such as `let pageInset = 20`. Every document and module compiled with that prelude sees them without an import, and they fold into the bytecode like literals. A document's own state, locals, parameters and module names with the same name win.
- A host prelude may come in families: the core, then sections that each start with a `//@family <name>` line (`LoomPreludeBundle` builds the text). Names stay global, with no import: the compiler parses the core and only the families declaring a name that the document, its modules or an already loaded family mentions.
Each family's parsed definitions are cached per process by their text, so a skin that replaces a component inside one family re-parses only that family. A prelude without family lines compiles as one file.

## Typed records and enums

```loom
type Message { id: string, text: string, date: int? }
enum Tab { all, unread, archived }

state messages: [Message] = [["id": "1", "text": "Hello"]]
state tab: Tab = .unread
func preview(message: Message) -> string = message.text
component MessageRow(message: Message) { Text(preview(message)) }

VStack {
    if tab == Tab.unread { Text("Unread") }
    for message in slice(messages, 0, 50) key message.id { MessageRow(message: message) }
}
```

- Annotations check field names and value types where the compiler knows them, and the editor completes them. `[Message]` is a list, `[string: Message]` a dictionary, `?` optional; a record literal may omit an optional field.
- Annotations flow through function arguments and results, component parameters, loop items and lambda inputs. Locals take them too: `let filtered: [Message] = …`.
- An enum case is its name as a string at run time. `Tab.unread` works anywhere, `.unread` where the type is known. `Enum.allCases` lists the cases, `Enum.from(string)` returns a case or `nil`.
- Records spread: `[...item, "done": true]` or `{ ...item, done: true }`; `mergeRecord(a, b)` merges left to right.
- Values from an untyped host can be used at typed boundaries. `jsonDecode(text, Type)` checks a type at run time (the `stdlib` topic).

`mergeRecord` reuses the base record shape when every patch field already exists in it. A patch that adds keys builds the merged shape.

## Libraries

`import name`, then `name.function(…)` or `name.group.function(…)`

```loom
import format
state cacheSize = 1536
VStack { Text(format.bytes(cacheSize)); Button("Clear") { emit("clear") } }
```

- Pure functions return values and go in expressions; actions go in action blocks; async functions are awaited in actions; sources feed a slot with `from` (the `state` topic, Sources).
- The engine's libraries are `format`, `text`, `time`, `motion`, `scroll`, `p2d`, `g3d`, `audio`, `events` and `journal`. Everything else (`ui`, `store`, app data) comes from the host. `loomc docs libraries` lists every function with its access.
- **Access.** Each function is `public`, `user` or `app`. App-shipped screens run at `app`, overrides and agent documents at `user`, documents from outside (third-party widgets) at `untrusted`, which reaches `public` only. It is checked when compiling, loading and running.

## Expressions

- **Literals:** `true`, `false`, `nil`, numbers, `"strings \(interpolated)"`, raw multi-line strings `"""…"""` (no escapes or interpolation; for inline SVG and shader source), lists `[a, b]` and records `["key": value]`.
  Quoted strings can span lines. A quoted string knows the escapes `\n`, `\t`, `\(…)` and a backslash before any other character keeps that character: `"\u{2009}"` is the text `u{2009}`, not a thin space. Write other characters with `fromCodepoints([8201])`.
  `loomc check` warns when a backslash comes before an ASCII letter or digit other than `n` and `t`, because such an escape is usually carried over from another language.
  Inside `\(…)`, parentheses in nested strings or comments are part of those strings or comments. The editor’s Format command preserves line breaks and indentation inside string literals.
- **Operators:** `+ - * / %`, comparisons, `&& || !`, `a ?? b`, `c ? a : b`, field access `item.title`, `item?.title` (nil when `item` is nil) and indexing `list[i]`.
  `&&`, `||`, `??` and `?:` evaluate the right side or the branch only when it decides the result: `a && b` is `a` when `a` is falsy (`nil`, `false`, `0`, `""`, an empty list or record) and `b` otherwise, `a || b` is `a` when `a` is truthy and `b` otherwise, and `a ?? b` is `a` unless it is `nil`.
  Put the cheap test first: in `ready && expensive(rows)` the call runs only while `ready` holds, and the expression still updates when `ready` changes.
- **Numbers** need no casts: there is no `Double(x)` or `Int(x)`. `7 / 2` is `3.5`; whole results print without a fraction (`40.0` prints as `40`). Use `floor`, `round` or `fixed(n, 0)` for whole numbers and `parseInt` or `parseDouble` for strings.
  Numeric comparisons and collection ordering preserve the distinction between adjacent integers beyond the precision of a double, including when a double is compared to an integer.
- **Records** with the same keys compare and hash by value; keys, `count`, iteration and the text form are in key order. Keep the rows of one list on one key set.
- Built-in functions are in the `stdlib` topic.

## Locals

```loom
state r = 0
state lead = 3
state days = 30

component Day(n, out) { Text(out ? "" : str(n)).frame(width: 32, height: 32) }

HStack(spacing: 0) {
    for c in range(7) key c {
        let n = r * 7 + c - lead + 1
        let out = n < 1 || n > days
        Day(n: n, out: out).opacity(out ? 0.4 : 1)
    }
}
```

- `let name = expr` inside a view block, a component or an action names a value for what follows in the same block. In views it is evaluated once per update and shared by every use, and re-evaluated only when what it reads changes; it adds no layer and no layout.
- At the top level of a file `let` declares a state slot instead.
- A `let` can shadow a parameter, a `for` item or an earlier local. Modifiers on a component call land on the first view after the component's `let`s.

## Functions

```loom
func leap(y) = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
func days(y, m) = [31, leap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m]
func money(n) { return "€" + (floor(n) == n ? str(n) : fixed(n, 2)) }

Text(money(12.5) + ", " + str(days(2024, 1)) + " days")
```

- `func name(a, b) = expr`, or a block of `let`s and one `return`, is a pure function. It may read state slots and call other functions; a call re-evaluates when the state it reads changes. Write conditions as `c ? a : b`.
- A body with an `if`, an assignment or an action call is an action function (the `state` topic, Functions and handlers).
- Calls with constant arguments to functions that read no state are computed when compiling.
- Recursion is allowed up to 32 nested calls; deeper calls return `nil`. A call tree shares the expression's step limit (100,000 steps; 4,000,000 in `app` documents), and strings are limited to 1 MB, so runaway work ends as `nil`.
- A document's own function takes precedence over newer standard library names such as `clamp`; older built-in names are reserved.

## Lambdas

```loom
state lines = [["price": 4, "q": 2], ["price": 10, "q": 1]]
state people = [["id": 1, "name": "Ann", "online": true, "lastSeen": 20], ["id": 2, "name": "Bo", "online": false, "lastSeen": 10]]

VStack(alignment: .leading) {
    let total = sum(lines, l => l.price * l.q)
    let left = reduce(lines, 100, (acc, l) => acc - l.q)
    Text("\(total), \(left) left")
    Text(join(map(filter(people, p => p.online), p => p.name), ", "))
    for p in sortBy(slice(people, 0, 50), p => p.lastSeen) key p.id { Text(p.name) }
}
```

- `x => expr`, or `(x, i) => expr` with the index, is the last argument of `map`, `filter`, `sum`, `sortBy` (ascending, stable), `groupBy`, `any`, `all`, `count`, `first` (`find`), `findIndex` (-1 when none), `minBy`, `maxBy` and `reduce(list, initial, (acc, x, i) => …)`. They also work as methods: `lines.map(l => l.q)`.
- A string instead of a lambda reads that field: `map(people, "name")`, `filter(rows, "enabled")`, `sortBy(rows, "order")`, `sum(list, "field")`.
- A record is iterated as `["key": k, "value": v]` items in key order.
- A lambda reads state, locals and the enclosing `for` item and re-evaluates when they change. Every item counts against the step limit.

## Await

```loom
import time
state status = "Ready"
on load() {
    try {
        let done = await all(time.sleep(100), time.sleep(200))
        status = "Finished \(count(done)) jobs"
    } catch err {
        status = "Failed: \(err)"
    }
}
VStack { Text(status); Button("Load") { emit("load") }; Button("Cancel") { time.cancelAwaits() } }
```

- `await lib.fn(…)` suspends an action on an async library function; `await(timeout: 2) lib.fn(…)` fails with `"timeout"`. A failure goes to the nearest `catch err { … }`; an uncaught one ends the action.
- `await all(a(), b())` waits for two to eight calls and returns their results in order; `await race(a(), b())` returns the first. An error, a race winner, a timeout or closing the screen cancels the rest; `time.cancelAwaits()` cancels every suspended action.
- `events.send(topic, payload)` queues data for `on message(topic, payload)` in documents of the same host scope; `journal.print(value)` appends to that scope's journal.

## Closures, generic functions, and enum payloads

```loom
enum Selection { empty, ticket(string) }
func applyLabel(value, formatLabel: fn) = formatLabel(value)
state selection: Selection = Selection.ticket("Review")
VStack {
    let caption = text => "[" + text + "]"
    Text(match(selection, Selection.ticket, name => applyLabel(name, caption), "No ticket"))
}
```

- A `let` can name a closure in a view or an action; a pure function takes one through a parameter annotated `fn`. Closures cannot be stored in state, returned, emitted or passed to host libraries.
- A pure function can have up to eight type parameters, inferred at the call site: `func identity<T>(x: T) -> T = x`.
- `Enum.case(value)` builds a case with one typed payload, and `match(value, Enum.case, payload => expr, fallback)` reads it.
