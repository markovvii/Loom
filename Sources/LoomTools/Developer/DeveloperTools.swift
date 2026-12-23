import Foundation
import LoomCompiler
@_spi(LoomTools) import LoomCore
@_spi(LoomTools) import LoomUI

public final class LoomDeveloperTools {
    public let root: URL?
    let registry: LoomLibraries
    let strings: [String: String]
    let profile: LoomHostProfile
    public let trust: LoomTrust
    private lazy var prelude = Result { [profile] in try LoomCompiler.PreparedPrelude(profile.prelude ?? "") }
    private lazy var icons = profile.iconTable.flatMap { try? LoomIconSet(bytes: Array($0)) }
    private lazy var themes: [(name: String, theme: LoomTheme)] =
        root.flatMap { [profile] root in profile.tooling.themeDirectory.map { LoomTheme.importThemes(from: root.appendingPathComponent($0)) } } ?? []

    public init(root: URL? = nil, libraries: [LoomLibrary] = [], profile: LoomHostProfile = .current, trust: LoomTrust = .app) {
        self.root = root
        self.profile = profile
        self.trust = trust
        registry = profile.libraries()
        for library in libraries where registry.libraries[library.name] == nil {
            registry.declare(library)
        }
        strings = root.flatMap { root in profile.tooling.stringsPath.map { LoomDirectoryHost.loadStrings(root.appendingPathComponent($0)) } } ?? [:]
    }

    public static func testFiles(_ path: URL) throws -> [URL] {
        try LoomTestReport.testFiles(path)
    }

    public func test(_ path: URL, filter: String? = nil, scenario selected: String? = nil, screenSource: String? = nil) throws -> LoomTestReport {
        try withoutReducedMotion {
            try LoomTestReport.run(path, filter: filter, scenario: selected) { screen in
                let registry = try self.fixtureRegistry(for: screen)
                let document = try self.compileFixtureScreen(screen, source: screenSource, registry: registry)
                return { try self.makeSession(document, scenario: $0, registry: registry) }
            }
        }
    }

    func fixtureRegistry(for screen: URL) throws -> LoomLibraries {
        try LoomPortableCheck.fixtureRegistry(for: screen, base: registry)
    }

    public func test(fixture file: URL, document: Document, registry: LoomLibraries, trust: LoomTrust = .app,
                     invoke: (name: String, arguments: [Value])? = nil, filter: String? = nil, context: ((LoomScenario) -> LoomUIContext)? = nil) throws -> LoomTestReport {
        let source = try String(contentsOf: file, encoding: .utf8)
        let blocks = try LoomFixtureBlock.parse(source, keyword: "test")
        guard !blocks.isEmpty else { throw LoomToolError("expected at least one test") }
        let cases = blocks.filter { test in filter.map { $0.isEmpty || test.name.localizedCaseInsensitiveContains($0) } ?? true }
        let screen = file.deletingPathExtension().deletingPathExtension().appendingPathExtension("loom")
        let scenarios = try LoomScenarioFile.load(beside: screen)
        let results = withoutReducedMotion {
            LoomTestReport.run(cases, file: file.path, selected: nil, scenarios: scenarios) { scenario in
                let session = try LoomDeveloperSession(document, context: context?(scenario) ?? self.context(for: scenario), registry: registry, scenario: scenario,
                                                       diagnostics: nil, recordCalls: true, trust: trust)
                if let invoke {
                    _ = session.view.runtime.handle(invoke.name, invoke.arguments)
                    session.settle()
                }
                return session
            }
        }
        guard !results.isEmpty else { throw LoomToolError("no tests matched \(filter ?? "the selection")") }
        return LoomTestReport(tests: results)
    }

    private func withoutReducedMotion<T>(_ body: () throws -> T) rethrows -> T {
        let reduceMotion = LoomAccessibilityDisplay.reduceMotion
        let reduceTransparency = LoomAccessibilityDisplay.reduceTransparency
        LoomAccessibilityDisplay.reduceMotion = { false }
        LoomAccessibilityDisplay.reduceTransparency = { false }
        defer {
            LoomAccessibilityDisplay.reduceMotion = reduceMotion
            LoomAccessibilityDisplay.reduceTransparency = reduceTransparency
        }
        return try body()
    }

    struct ShotSummary {
        let png: String
        let width: Int
        let height: Int
        let scenario: String
        let theme: String
        let layers: Int

        var dictionary: [String: Any] {
            ["png": png, "width": width, "height": height, "scenario": scenario, "theme": theme, "layers": layers]
        }
    }

    public func shot(_ screen: URL, scenario name: String? = nil, dark: Bool = false, to output: URL) throws -> [String: Any] {
        try shotSummary(screen, scenario: name, dark: dark, to: output).dictionary
    }

    func shotSummary(_ screen: URL, scenario name: String? = nil, dark: Bool = false, rightToLeft: Bool = false, to output: URL) throws -> ShotSummary {
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        if rightToLeft { scenario.direction = "rtl" }
        let document = try compile(screen)
        return try shotSummary(document, scenario: scenario, name: name ?? "default", dark: dark, to: output)
    }

    func shotSummary(_ document: Document, scenario: LoomScenario, name: String, dark: Bool, to output: URL) throws -> ShotSummary {
        var scenario = scenario
        if dark { scenario.theme = "dark" }
        return try LoomView.withSoftwareSnapshot {
            let session = try makeSession(document, scenario: scenario)
            try session.playScenario()
            let view = session.view
            guard let data = view.snapshotPNG(scale: 2, drawsNativeControls: true) else { throw LoomToolError("failed to capture PNG") }
            try data.write(to: output, options: .atomic)
            if ProcessInfo.processInfo.environment["LOOM_SHOT_TREE"] == "1" {
                let rows = view.inspectionRows()
                let tree = LoomElementDiff.snapshot(rows)
                let issues = LoomElementIndex(rows).validate(safeArea: view.bounds, dark: view.theme.isDark)
                try JSONSerialization.data(withJSONObject: issues, options: [.sortedKeys]).write(to: output.appendingPathExtension("layout"), options: .atomic)
                try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys]).write(to: output.appendingPathExtension("json"), options: .atomic)
            }
            return ShotSummary(
                png: output.path,
                width: Int(view.bounds.width * 2),
                height: Int(view.bounds.height * 2),
                scenario: name,
                theme: scenario.theme ?? "light",
                layers: view.metrics.liveLayers
            )
        }
    }

    public func validateLayout(_ screen: URL, scenario name: String?, width: Double?, inset: Double) throws -> [[String: Any]] {
        let document = try compile(screen)
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        guard (1...4096).contains(width ?? 1), (0...1024).contains(inset) else { throw LoomToolError("Invalid width or inset") }
        if let width { scenario.width = width }
        return try ["light", "dark"].flatMap { theme -> [[String: Any]] in
            scenario.theme = theme
            let session = try makeSession(document, scenario: scenario)
            try session.playScenario()
            let view = session.view
            return view.layoutFindings(safeArea: view.bounds.insetBy(dx: inset, dy: inset)).map { issue in
                var issue = issue
                issue["theme"] = theme
                return issue
            }
        }
    }

    public func tree(_ screen: URL, scenario name: String? = nil, element: String? = nil, question: String? = nil, tokens: Int? = nil, width: Double? = nil, analysis: Bool = false) throws -> [[String: Any]] {
        var scenario = try LoomScenarioFile.load(beside: screen).resolve(name)
        if let width {
            guard (1...4096).contains(width) else { throw LoomToolError("width must be 1...4096") }
            scenario.width = width
        }
        let document = try compile(screen)
        let session = try makeSession(document, scenario: scenario)
        try session.playScenario()
        var rows = analysis ? session.view.inspectionRows() : session.view.agentTree(limit: 5000, details: true, element: element, question: question, tokens: tokens ?? 8000)
        if let element, rows.isEmpty { throw LoomToolError("No element \(element) within the budget") }
        if !profile.skinImplementations.isEmpty {
            for i in rows.indices {
                for call in rows[i]["components"] as? [String] ?? [] {
                    guard let name = call.split(separator: "@").first.map(String.init), let skin = profile.skinImplementations[name] else { continue }
                    rows[i]["skin"] = "\(skin)/components/\(name).loom"
                    break
                }
            }
        }
        return rows
    }

    public static func describeTree(_ elements: [[String: Any]]) -> String {
        LoomElementInspector.describeTree(elements)
    }

    public static let standaloneTheme = LoomThemeVocabulary(colors: Array(LoomTheme.light.colors.keys) + Array(LoomTheme.dark.colors.keys),
                                                             fonts: Array(LoomTheme.light.fontSizes.keys) + Array(LoomTheme.dark.fontSizes.keys))

    var themeVocabulary: LoomThemeVocabulary? {
        themes.isEmpty && profile.name == LoomHostProfile.engine.name ? Self.standaloneTheme : nil
    }

    func compileFixtureScreen(_ file: URL, source text: String? = nil, registry: LoomLibraries) throws -> Document {
        try LoomTestReport.compileFixture(file, source: text) { try compile(file, source: $0, registry: registry) }
    }

    func compile(_ file: URL, source: String? = nil, registry: LoomLibraries? = nil, localizationReferences: (([(key: String, line: Int)]) -> Void)? = nil,
                 warnings: ((CompileError) -> Void)? = nil) throws -> Document {
        let text = try source ?? String(contentsOf: file, encoding: .utf8)
        let folder = file.deletingLastPathComponent()
        let resolvedFolder = folder.standardizedFileURL.resolvingSymlinksInPath()
        let document = try LoomCompiler.compile(text, prelude: prelude.get(), libraries: registry ?? self.registry, trust: trust,
                                                resources: LoomSVG.fileResolver(base: folder),
                                                modules: LoomModules.fileResolver(root: LoomScreenBuild.moduleRoot(from: resolvedFolder)),
                                                sourceID: resolvedFolder.appendingPathComponent(file.lastPathComponent).path,
                                                theme: themeVocabulary, warnings: warnings, localizationReferences: localizationReferences)
        document.symbols?.assignRootFile(file.lastPathComponent, directories: [folder.path, resolvedFolder.path])
        return document
    }

    func makeSession(_ document: Document, scenario: LoomScenario, registry: LoomLibraries? = nil,
                     diagnostics: LoomDiagnostics? = nil, recordCalls: Bool = true, profiler: LoomProfiler? = nil) throws -> LoomDeveloperSession {
        return try LoomDeveloperSession(document, context: context(for: scenario), registry: registry ?? self.registry, scenario: scenario,
                                        diagnostics: diagnostics, recordCalls: recordCalls, trust: trust, profiler: profiler)
    }

    func context(for scenario: LoomScenario) -> LoomUIContext {
        let dark = scenario.theme == "dark"
        let names = dark ? ["dark", "night"] : ["light", "day"]
        var theme = themes.first { names.contains($0.name.lowercased()) }?.theme ?? (dark ? .dark : .light)
        if let icons { theme.icons = icons }
        let strings = self.strings
        return LoomUIContext(theme: theme, localize: { strings[$0] ?? $0 })
    }
}

final class LoomDeveloperSession: LoomTestScreen {
    let view: LoomView
    private(set) var prepareMs = 0.0
    let test: LoomTestState
    var onEvent: ((String, [Value]) -> Void)?

    init(_ document: Document, context: LoomUIContext, registry: LoomLibraries, scenario: LoomScenario,
         diagnostics: LoomDiagnostics?, recordCalls: Bool, trust: LoomTrust = .app, frame overrideFrame: CGRect? = nil,
         profiler: LoomProfiler? = nil, trace: LoomRecording? = nil, willOpen: () -> Void = {}) throws {
        let start = ProcessInfo.processInfo.systemUptime
        var context = context
        context.profiler = profiler
        let baseLocalize = context.localize
        context.localize = { scenario.strings[$0]?.asString ?? baseLocalize($0) }
        test = try LoomTestState(scenario, for: document, registry: registry, recordCalls: recordCalls)
        context.libraries = test.libraries(registry, for: document)
        let frame = overrideFrame ?? CGRect(origin: .zero, size: test.size(for: document))
        let make = {
            LoomView(document: document, context: context, initialState: scenario.state, frame: frame,
                     trust: trust, startsSources: false, rendersInitially: false)
        }
        willOpen()
        view = diagnostics.map { $0.withRecording(make) } ?? make()
        view.userInterfaceLayoutDirection = scenario.direction == "rtl" ? .rightToLeft : .leftToRight
        view.shapesOffMain = false
        view.routesKeys = true
        view.onEmit = { [weak self] name, args in
            self?.test.record(name, args)
            self?.onEvent?(name, args)
        }
        test.installClocks(on: view.runtime)
        try trace?.attach(view)
        view.runtime.activateSources()
        prepareMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        view.updateNow()
    }

    var runtime: LoomRuntime { view.runtime }

    func update() { view.updateNow() }

    func settle() {
        RunLoop.current.run(mode: .default, before: Date.distantPast)
        view.updateNow()
    }

    func startLiveDelivery() {
        test.mocks.startLiveDelivery()
    }

    func pinShift(_ element: Element) -> CGFloat { view.automationPinShift(element) }

    func isVisible(_ element: Element) -> Bool { view.automationVisible(element) }

    func hiddenReason(_ element: Element) -> String? { view.automationHiddenReason(element) }

    func tapProblem(_ element: Element) -> String? { view.automationTapProblem(element) }

    func tap(_ element: Element, at local: CGPoint?) -> Bool { view.automationTap(element, at: local) }

    func enter(_ text: String, into element: Element) -> Bool { view.automationType(text, into: element) }

    func openMenu(of element: Element, at local: CGPoint?) -> Bool { view.automationMenu(element, at: local) }

    func focus(on element: Element) { view.focus(element) }

    func press(_ key: String) -> Bool { view.automationKey(key) }

    func scroll(_ element: Element, by distance: Double) {
        if element.kind == .hscroll { view.scroll(element, byX: distance) } else { view.scroll(element, by: distance) }
    }

    func select(_ index: Int, in element: Element) -> Bool { view.automationSelect(element, index: index) }

    func move(_ element: Element, to index: Int) -> String? { view.automationMove(element, to: index) }
}
