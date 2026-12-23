import Foundation
import LoomCompiler
@_spi(LoomTools) import LoomCore

@_spi(LoomDesktop) public protocol LoomTestScreen: AnyObject {
    var test: LoomTestState { get }
    var runtime: LoomRuntime { get }
    func update()
    func settle()
    func pinShift(_ element: Element) -> CGFloat
    func isVisible(_ element: Element) -> Bool
    func hiddenReason(_ element: Element) -> String?
    func tapProblem(_ element: Element) -> String?
    func tap(_ element: Element, at local: CGPoint?) -> Bool
    func enter(_ text: String, into element: Element) -> Bool
    func openMenu(of element: Element, at local: CGPoint?) -> Bool
    func focus(on element: Element)
    func press(_ key: String) -> Bool
    func scroll(_ element: Element, by distance: Double)
    func select(_ index: Int, in element: Element) -> Bool
    func move(_ element: Element, to index: Int) -> String?
}

@_spi(LoomDesktop) public final class LoomTestState {
    let scenario: LoomScenario
    let mocks: LoomMockSession
    private(set) var events: [LoomMockSession.Call] = []

    public init(_ scenario: LoomScenario, for document: Document, registry: LoomLibraries, recordCalls: Bool = true) throws {
        self.scenario = scenario
        mocks = LoomMockSession(recordCalls: recordCalls)
        try scenario.validate(document: document, registry: registry)
    }

    public var seconds: Double { mocks.time / 1000 }

    public func libraries(_ registry: LoomLibraries, for document: Document) -> LoomLibraries {
        mocks.libraries(registry, document: document, responses: scenario.libraries)
    }

    public func size(for document: Document) -> CGSize {
        func dimension(_ name: String, _ override: Double?, fallback: Double) -> Double {
            if let override { return override }
            if let value = document.meta[name]?.asDouble, (1...2048).contains(value) { return value }
            return fallback
        }
        return CGSize(width: dimension("width", scenario.width, fallback: 400), height: dimension("height", scenario.height, fallback: 700))
    }

    public func installClocks(on runtime: LoomRuntime) {
        runtime.developerTimerClock = { [weak self] kind, seconds, fire in
            self?.mocks.scheduleTimer(kind, seconds: seconds, fire: fire)
        }
        runtime.developerAwaitClock = { [weak self] seconds, expire in
            self?.mocks.scheduleTimer(.after, seconds: seconds, fire: expire)
        }
    }

    public func record(_ event: String, _ arguments: [Value]) {
        events.append(.init(name: event, arguments: arguments))
    }
}

struct FixtureArgs {
    let name: String
    let positional: [Value]
    let named: [String: Value]

    init(_ name: String, _ positional: [Value] = [], named: [String: Value] = [:]) {
        self.name = name
        self.positional = positional
        self.named = named
    }

    init(_ step: LoomFixtureStep, functions: Set<String> = [], resolve: (String, [Value]) throws -> Value = { name, _ in
        throw LoomToolError("expected a constant, got \(name)")
    }) throws {
        var positional: [Value] = []
        var named: [String: Value] = [:]
        for arg in step.arguments {
            let value = try arg.expression.evaluate(functions: functions, resolve: resolve)
            if let label = arg.label { named[label] = value } else { positional.append(value) }
        }
        self.init(step.name, positional, named: named)
    }

    func validate(_ count: Int, _ labels: Set<String> = []) throws {
        guard positional.count == count, Set(named.keys).isSubset(of: labels) else {
            throw LoomToolError("\(name) expects \(count) positional arguments\(labels.isEmpty ? "" : " and optional " + labels.sorted().joined(separator: ", "))")
        }
    }

    func string(_ index: Int) throws -> String {
        guard positional.indices.contains(index), let value = positional[index].asString else {
            throw LoomToolError("\(name) argument \(index + 1) must be a string")
        }
        return value
    }

    func number(_ index: Int) throws -> Double {
        guard positional.indices.contains(index), let value = positional[index].asDouble, value.isFinite else {
            throw LoomToolError("\(name) argument \(index + 1) must be a finite number")
        }
        return value
    }
}

extension LoomTestScreen {
    @_spi(LoomDesktop) public func playScenario() throws {
        try test.mocks.advance(0, settle: settle)
        for action in test.scenario.actions {
            guard let fields = action.fixtureFields, fields.count == 1, let (name, value) = fields.first else {
                throw LoomToolError("each scenario action must contain one command")
            }
            let args: FixtureArgs
            if name == "expect", case let .string(source) = value {
                args = FixtureArgs(name, [try expectationValue(LoomFixtureExpression.parse(source))])
            } else if name == "set", let values = value.fixtureFields {
                args = FixtureArgs(name, named: values)
            } else if name == "handle", let fields = value.fixtureFields {
                guard let handler = fields["name"], Set(fields.keys).isSubset(of: ["name", "args"]) else {
                    throw LoomToolError("a handle action is {\"handle\": \"name\"} or {\"handle\": {\"name\": \"name\", \"args\": […]}}")
                }
                args = FixtureArgs(name, [handler], named: fields["args"].map { ["args": $0] } ?? [:])
            } else {
                args = FixtureArgs(name, value.asList ?? [value])
            }
            try execute(args)
        }
        try checkRuntime()
    }

    func execute(_ step: LoomFixtureStep) throws {
        if step.name == "expect", step.arguments.count == 1, let argument = step.arguments.first, argument.label == nil {
            try execute(FixtureArgs(step.name, [expectationValue(argument.expression)]))
        } else {
            try execute(FixtureArgs(step, functions: functionNames, resolve: resolve))
        }
    }

    private var functionNames: Set<String> {
        Set((runtime.document.symbols?.documentFunctions ?? [:]).keys)
    }

    private func expectationValue(_ expression: LoomFixtureExpression) throws -> Value {
        let functions = functionNames
        let value = try expression.evaluate(functions: functions, resolve: resolve)
        if !value.isTruthy {
            let reason = (try? expression.failure(functions: functions, resolve: resolve)) ?? "\(expression.source) is \(value.text)"
            throw LoomToolError("expectation failed: \(reason)")
        }
        return value
    }

    private func execute(_ args: FixtureArgs) throws {
        switch args.name {
        case "set":
            try args.validate(0, Set(args.named.keys))
            guard !args.named.isEmpty else { throw LoomToolError("set needs at least one state slot") }
            try set(args.named)
        case "tap":
            try args.validate(1, ["x", "y"])
            let id = try args.string(0)
            let element = try existing(id, "tap")
            if element.kind == .segments { throw LoomToolError("cannot tap #\(id): it is a Segments control, and a tap does not say which segment; use select(\"\(id)\", index)") }
            if let problem = tapProblem(element) { throw LoomToolError("cannot tap #\(id): \(problem)\(duplicates(id))") }
            let location = try coordinates(args)
            guard tap(element, at: location) else { throw LoomToolError("cannot tap #\(id)") }
        case "type":
            try args.validate(2)
            let id = try args.string(0)
            let element = try existing(id, "type into")
            if let hidden = hiddenReason(element) { throw LoomToolError("cannot type into #\(id): \(hidden)\(duplicates(id))") }
            guard element.kind == .textField || element.kind == .searchField || (element.kind == .codeField && !element.style.secretField.isEmpty) else { throw LoomToolError("cannot type into #\(id): it is not a TextField or SearchField") }
            guard !element.style.disabled else { throw LoomToolError("cannot type into #\(id): it is disabled") }
            guard enter(try args.string(1), into: element) else {
                throw LoomToolError("cannot type into #\(id): it has no text: $binding or onChange, or its secret field is not on screen")
            }
        case "menu":
            try args.validate(1, ["x", "y"])
            let id = try args.string(0)
            let element = try existing(id, "open the menu of")
            if let hidden = hiddenReason(element) { throw LoomToolError("cannot open the menu of #\(id): \(hidden)") }
            let location = try coordinates(args)
            guard openMenu(of: element, at: location) else { throw LoomToolError("cannot open the menu of #\(id): neither it nor a view around it has .onMenu { … }") }
        case "focus":
            try args.validate(1)
            let id = try args.string(0)
            let element = try existing(id, "focus")
            if let hidden = hiddenReason(element) { throw LoomToolError("cannot focus #\(id): \(hidden)") }
            focus(on: element)
        case "key":
            try args.validate(1)
            let key = try args.string(0)
            guard press(key) else { throw LoomToolError("unsupported key \(key)") }
        case "scroll":
            let absolute = args.named["to"]
            try args.validate(absolute == nil ? 1 : 0, ["id", "to"])
            let target = args.named["id"]
            let scroll = target == nil ? firstScroll : target?.asString.flatMap(element)
            guard let scroll, scroll.kind.isScroll else {
                throw LoomToolError("no matching scroll element")
            }
            let horizontal = scroll.kind == .hscroll
            let distance: Double
            if let absolute {
                guard let offset = absolute.asDouble, offset.isFinite else { throw LoomToolError("scroll to must be a finite number") }
                distance = offset - Double(horizontal ? scroll.scrollOffset.x : scroll.scrollOffset.y)
            } else {
                distance = try args.number(0)
            }
            self.scroll(scroll, by: distance)
        case "swipe":
            try args.validate(2)
            let id = try args.string(0)
            let option = try args.string(1)
            let found = try existing(id, "swipe")
            var row: Element? = found
            while let candidate = row, candidate.style.onReveal == nil { row = candidate.parent }
            guard let row, let action = row.style.onReveal, case let .record(reveal) = row.style.reveal else {
                throw LoomToolError("cannot swipe #\(id): neither it nor a view around it has .reveal(…) { … }")
            }
            let options = ["leading", "trailing"].flatMap { reveal[$0]?.asList ?? [] }.compactMap { $0.fixtureFields?["id"]?.asString }
            guard options.contains(option) else {
                throw LoomToolError("#\(id) has no swipe action \"\(option)\"; its actions: \(options.joined(separator: ", "))")
            }
            guard !row.style.disabled else { throw LoomToolError("cannot swipe #\(id): the row is disabled") }
            runtime.perform(action: action, on: row, arguments: [.string(option)])
        case "select":
            try args.validate(2)
            let id = try args.string(0)
            let element = try existing(id, "select in")
            guard element.kind == .segments else { throw LoomToolError("cannot select in #\(id): it is not a Segments control") }
            if let hidden = hiddenReason(element) { throw LoomToolError("cannot select in #\(id): \(hidden)") }
            let index = try args.number(1)
            let titles = element.style.steps.asList?.count ?? 0
            guard let segment = Int(exactly: index), segment >= 0, titles == 0 || segment < titles else {
                throw LoomToolError("cannot select in #\(id): index \(args.positional[1].text) is out of range\(titles > 0 ? "; it has \(titles) segments, from 0" : "")")
            }
            guard select(segment, in: element) else { throw LoomToolError("cannot select in #\(id): it is disabled or busy") }
        case "move":
            let target = args.named["to"] ?? (args.positional.count == 2 ? args.positional[1] : nil)
            guard args.positional.count == (args.named["to"] == nil ? 2 : 1), Set(args.named.keys).isSubset(of: ["to"]),
                  let index = target?.asDouble, index == index.rounded(), abs(index) < 1e9 else {
                throw LoomToolError("move takes a row id and its new index: move(\"row-id\", to: 2)")
            }
            let id = try args.string(0)
            let found = try existing(id, "move")
            if let reason = move(found, to: Int(index)) { throw LoomToolError("cannot move #\(id): \(reason)") }
        case "handle":
            try args.validate(1, ["args"])
            let name = try args.string(0)
            guard runtime.handle(name, try argumentList(args.named["args"]) ?? []) else { throw LoomToolError("unknown handler \(name)") }
        case "advance":
            try args.validate(1)
            try test.mocks.advance(args.number(0), settle: settle)
        case "expect":
            try args.validate(1)
            guard args.positional[0].isTruthy else { throw LoomToolError("expectation failed (got \(args.positional[0].text))") }
        case "expectEvent", "expectCall":
            try args.validate(1, ["args", "count"])
            let name = try args.string(0)
            let source = args.name == "expectEvent" ? test.events : test.mocks.calls
            let arguments = try argumentList(args.named["args"])
            let matched = source.filter { $0.name == name && (arguments == nil || $0.arguments == arguments) }
            let count = args.named["count"] ?? .int(1)
            guard case let .int(expected) = count, expected >= 0 else { throw LoomToolError("count must be a non-negative integer") }
            guard matched.count == expected else {
                throw LoomToolError("\(args.name) \(name): expected \(expected), got \(matched.count)")
            }
        default:
            throw LoomToolError(LoomScenario.unknownTestCommand(args.name))
        }
        settle()
        try test.mocks.advance(0, settle: settle)
        try checkRuntime()
    }

    public func set(_ values: [String: Value]) throws {
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let slot = runtime.document.slot(named: name) else { throw LoomToolError("unknown state slot \(name)") }
            runtime.set(slot: slot, value)
        }
        update()
    }

    private func checkRuntime() throws {
        if let error = test.mocks.errors.first { throw LoomToolError(error) }
        if let exceeded = runtime.exceeded { throw LoomToolError(exceeded) }
    }

    private func argumentList(_ value: Value?) throws -> [Value]? {
        guard let value else { return nil }
        guard let list = value.asList else { throw LoomToolError("args must be a list") }
        return list
    }

    private func coordinates(_ args: FixtureArgs) throws -> CGPoint? {
        guard args.named["x"] != nil || args.named["y"] != nil else { return nil }
        guard let x = args.named["x"]?.asDouble, let y = args.named["y"]?.asDouble, x.isFinite, y.isFinite else {
            throw LoomToolError("\(args.name) takes x and y together, as numbers: \(args.name)(\"id\", x: 30, y: 10)")
        }
        return CGPoint(x: x, y: y)
    }

    private func existing(_ id: String, _ verb: String) throws -> Element {
        guard let element = element(id) else {
            throw LoomToolError("cannot \(verb) #\(id): no element has this id. Rows of a lazy List exist only near the viewport; scroll(…) first")
        }
        return element
    }

    private func matches(_ id: String) -> [Element] {
        guard let root = runtime.root else { return [] }
        var found: [Element] = root.style.id == id ? [root] : []
        root.forEachDescendant { if $0.style.id == id && !$0.isInactiveAlternative { found.append($0) } }
        return found
    }

    private func element(_ id: String) -> Element? {
        guard let root = runtime.root else { return nil }
        var first: Element?
        func visit(_ element: Element) -> Element? {
            if element.style.id == id, (element === root || !element.isInactiveAlternative) {
                if first == nil { first = element }
                if !frame(of: element).isEmpty { return element }
            }
            for child in element.children {
                if let found = visit(child) { return found }
            }
            return nil
        }
        let sized = visit(root)
        return sized ?? first
    }

    private func duplicates(_ id: String) -> String {
        let count = matches(id).count
        return count > 1 ? "; \(count) elements have id \(id) and the first one with a size is used, so give each one its own id" : ""
    }

    private func frame(of element: Element) -> CGRect {
        LoomFocusTraversal.absoluteFrame(element).offsetBy(dx: 0, dy: pinShift(element))
    }

    private var firstScroll: Element? {
        func visit(_ element: Element) -> Element? {
            guard !element.style.hidden else { return nil }
            if element.kind.isScroll { return element }
            for child in element.children where element.hostsChosenAlternative(child) {
                if let found = visit(child) { return found }
            }
            return nil
        }
        return visit(runtime.root)
    }

    private func call(_ name: String, _ values: [Value]) throws -> Value {
        let document = runtime.document
        guard let function = document.symbols?.documentFunctions[name] else {
            if document.handlers.contains(where: { $0.name == name }) {
                throw LoomToolError("\(name) is an on handler, and a test expression calls only pure functions; run it with handle(\"\(name)\", args: […]) and expect the state it sets")
            }
            if name.contains(".") {
                throw LoomToolError("\(name) is a library function, and a test expression calls only the document's pure functions; mock it under \"libraries\" in the mock file and call the document function that uses it")
            }
            throw LoomToolError(LoomFixtureExpression.unknownFunction(name))
        }
        switch function {
        case let .pure(index, arity):
            guard values.count == arity else {
                throw LoomToolError("\(name) takes \(arity) argument\(arity == 1 ? "" : "s"), the test passes \(values.count)")
            }
            guard let value = runtime.developerCall(function: index, arguments: values) else {
                throw LoomToolError("\(name) could not run in this test")
            }
            return value
        case .action(async: true):
            throw LoomToolError("\(name) is an async func, and a test expression calls only pure functions; mock its library calls in the mock file, run the on handler that awaits it with handle(…), advance(ms), then expect the state it sets")
        case .action(async: false):
            throw LoomToolError("\(name) is an action function (it assigns state, emits or calls actions), and a test expression calls only pure functions; run it through its on handler with handle(…) and expect the state it sets, or move the value it computes into a pure func")
        case .higherOrder:
            throw LoomToolError("\(name) takes a function argument, which a test expression cannot hold; test the pure function that calls it")
        }
    }

    private func resolve(_ name: String, _ values: [Value]) throws -> Value {
        if name == "call" {
            guard (1...2).contains(values.count), let function = values[0].asString else {
                throw LoomToolError("call takes a function name and a list of arguments: call(\"statusText\", [[\"count\": 3]])")
            }
            guard values.count == 1 || values[1].asList != nil else {
                throw LoomToolError("the arguments of call(\"\(function)\", …) must be a list: call(\"\(function)\", [first, second])")
            }
            return try call(function, values.count == 2 ? values[1].asList ?? [] : [])
        }
        if name == "imageSize", !functionNames.contains(name) {
            guard values.count == 1 else { throw LoomToolError("imageSize takes one image name") }
            return values[0].asString.map(runtime.imageSizeValue) ?? .null
        }
        guard name == "state" || name == "element" else { return try call(name, values) }
        let args = FixtureArgs(name, values)
        try args.validate(1)
        let id = try args.string(0)
        switch name {
        case "state":
            guard let value = runtime.value(of: id) else { throw LoomToolError("unknown state slot \(id)") }
            return value
        case "element":
            guard let element = element(id) else { return .record(["exists": .bool(false), "visible": .bool(false)]) }
            let frame = frame(of: element)
            var texts: [String] = []
            func text(_ element: Element) {
                if !element.style.hidden, !element.style.text.isEmpty { texts.append(element.style.text) }
            }
            text(element)
            if texts.isEmpty { element.forEachDescendant(text) }
            return .record(["exists": .bool(true), "visible": .bool(isVisible(element)),
                            "disabled": .bool(element.style.disabled), "text": .string(texts.joined(separator: " ")),
                            "frame": .record(["x": .double(frame.minX), "y": .double(frame.minY),
                                              "width": .double(frame.width), "height": .double(frame.height)]),
                            "scrollOffset": .double(element.kind == .hscroll ? element.scrollOffset.x : element.scrollOffset.y)])
        default:
            throw LoomToolError("unknown expectation function \(name)")
        }
    }
}
