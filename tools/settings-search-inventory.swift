import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

struct SearchControl: Codable {
    let owner: String
    let context: String
    let kind: String
    let label: String
    let line: Int
    let anchors: [String]
}

struct SearchComponent: Codable {
    let name: String
    let file: String
    let calls: [String]
    let controls: [SearchControl]
    let anchors: [String]
    let anchorResolutions: [String: [String]]
    let registrations: [SearchRegistration]
    let macRoutes: [String]?
}

struct SearchRegistration: Codable {
    let id: String
    let anchor: String
    let page: String
    var routeGroup: String? = nil
}

private final class ButtonTitles: SyntaxVisitor {
    var titles: [String] = []

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let name = node.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text else {
            return .visitChildren
        }
        if let title = node.arguments.first(where: { $0.label?.text == "title" }) {
            titles.append(title.expression.trimmedDescription)
            return .skipChildren
        }
        guard name == "Text" || name == "Label",
              let title = node.arguments.first?.expression else { return .visitChildren }
        titles.append(title.trimmedDescription)
        return .skipChildren
    }
}

private final class SearchAnchorStrings: SyntaxVisitor {
    var values: [String] = []
    var references: Set<String> = []
    var members: Set<String> = []

    init() { super.init(viewMode: .sourceAccurate) }

    override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        values.append(node.trimmedDescription)
        return .visitChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        references.insert(node.baseName.text)
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        references.insert(node.declName.baseName.text)
        members.insert(node.trimmedDescription)
        return .visitChildren
    }
}

final class SearchInventory: SyntaxVisitor {
    private let file: String
    private let locations: SourceLocationConverter
    private var owners: [String] = []
    private var contexts: [String] = []
    private var functionOwners: [Bool] = []
    private var calls: [String: Set<String>] = [:]
    private var controls: [String: [SearchControl]] = [:]
    private var anchors: [String: Set<String>] = [:]
    private var registrations: [String: [SearchRegistration]] = [:]
    private var macRoutes: [String: Set<String>] = [:]
    private var definitions: [String: [String: [Syntax]]] = [:]
    private var anchorExpressions: [String: [Syntax]] = [:]
    private var inputKinds: Set<String> = [
        "Toggle", "Picker", "Slider", "Stepper", "DatePicker", "ColorPicker",
        "TextField", "SecureField", "Button", "SettingsStepper", "FocusGatedSwitch",
        "SettingsCheckableRow", "Menu", "NavigationLink", "SettingsPageLink",
        "SettingsOptionPicker", "SettingsSegmentedPicker", "SettingsCompactOptionPicker",
        "MobileSubtitleSliderRow", "subtitleColorPicker", "numberRow", "choiceRow", "colorRow",
        "StyleRowSpec", "StreamingQualityPicker", "CollectionCoverLayoutPicker",
        "LiveTVGuideDaysPicker"
    ]

    init(file: String, tree: SourceFileSyntax, additionalInputs: Set<String>) {
        self.file = file
        locations = SourceLocationConverter(fileName: file, tree: tree)
        inputKinds.formUnion(additionalInputs)
        super.init(viewMode: .sourceAccurate)
    }

    var components: [SearchComponent] {
        Set(calls.keys).union(macRoutes.keys).sorted().map { owner in
            var resolved = anchors[owner, default: []]
            var resolutions: [String: [String]] = [:]
            for expression in anchorExpressions[owner, default: []] {
                let strings = resolveStrings(expression, owner: owner)
                resolved.formUnion(strings)
                resolutions[expression.trimmedDescription] = strings.sorted()
            }
            return SearchComponent(
                name: owner, file: file, calls: calls[owner, default: []].sorted(),
                controls: controls[owner, default: []],
                anchors: resolved.sorted(), anchorResolutions: resolutions,
                registrations: registrations[owner, default: []],
                macRoutes: macRoutes[owner]?.sorted()
            )
        }
    }

    private func resolveStrings(_ expression: Syntax, owner: String, seen: Set<String> = []) -> Set<String> {
        let visitor = SearchAnchorStrings()
        visitor.walk(expression)
        var values = Set(visitor.values)
        if let literal = expression.as(StringLiteralExprSyntax.self) {
            var expansions = [""]
            for segment in literal.segments {
                let alternatives: [String]
                if let text = segment.as(StringSegmentSyntax.self) {
                    alternatives = [text.content.text]
                } else if let interpolation = segment.as(ExpressionSegmentSyntax.self),
                          let value = interpolation.expressions.first?.expression {
                    let constants = resolveStrings(Syntax(value), owner: owner, seen: seen)
                        .filter { $0.hasPrefix("\"") && $0.hasSuffix("\"") && !$0.contains("\\(") }
                        .map { String($0.dropFirst().dropLast()) }
                    alternatives = constants.isEmpty ? ["*"] : constants.sorted()
                } else { alternatives = ["*"] }
                guard expansions.count * alternatives.count <= 64 else { return values }
                expansions = expansions.flatMap { prefix in alternatives.map { prefix + $0 } }
            }
            values.formUnion(expansions.map { "\"\($0)\"" })
        }
        for reference in visitor.references.subtracting(seen) {
            guard let candidates = definitions[owner]?[reference], candidates.count == 1,
                  let definition = candidates.first else { continue }
            values.formUnion(resolveStrings(definition, owner: owner, seen: seen.union([reference])))
        }
        return values
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        owners.append(node.name.text)
        calls[node.name.text, default: []] = calls[node.name.text, default: []]
        return .visitChildren
    }

    override func visitPost(_ node: StructDeclSyntax) { owners.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        owners.append(node.name.text)
        calls[node.name.text, default: []] = calls[node.name.text, default: []]
        return .visitChildren
    }

    override func visitPost(_ node: ClassDeclSyntax) { owners.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        owners.append(node.name.text)
        calls[node.name.text, default: []] = calls[node.name.text, default: []]
        return .visitChildren
    }

    override func visitPost(_ node: EnumDeclSyntax) { owners.removeLast() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        owners.append(node.extendedType.trimmedDescription)
        return .visitChildren
    }

    override func visitPost(_ node: ExtensionDeclSyntax) { owners.removeLast() }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let introducesOwner = owners.isEmpty
        functionOwners.append(introducesOwner)
        if introducesOwner {
            owners.append(node.name.text)
            calls[node.name.text, default: []] = calls[node.name.text, default: []]
        }
        if let owner = owners.last, let body = node.body {
            definitions[owner, default: [:]][node.name.text, default: []].append(Syntax(body))
        }
        contexts.append(node.name.text)
        return .visitChildren
    }

    override func visitPost(_ node: FunctionDeclSyntax) {
        contexts.removeLast()
        if functionOwners.removeLast() { owners.removeLast() }
    }

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        if let owner = owners.last, let name = node.pattern.as(IdentifierPatternSyntax.self) {
            if let initializer = node.initializer {
                definitions[owner, default: [:]][name.identifier.text, default: []].append(Syntax(initializer.value))
                if owner == "MacMetadataSettings", name.identifier.text == "searchIDs" {
                    let strings = SearchAnchorStrings()
                    strings.walk(initializer.value)
                    if strings.references.contains("searchEntries") {
                        macRoutes[owner, default: []].insert("MacMetadataSettings.searchEntries")
                    }
                }
            } else if let accessor = node.accessorBlock {
                definitions[owner, default: [:]][name.identifier.text, default: []].append(Syntax(accessor))
            }
        }
        contexts.append(node.pattern.trimmedDescription)
        return .visitChildren
    }

    override func visitPost(_ node: PatternBindingSyntax) { contexts.removeLast() }

    private var isMac: Bool { file.hasPrefix("Sources/AppShellMac/") }

    private func isAnchor(_ name: String) -> Bool {
        name == "settingsSearchAnchor" || (isMac && name == "macSetting")
    }

    override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        guard isMac, let owner = owners.last else { return .visitChildren }
        switch (owner, contexts.last) {
        case ("MacAppearanceSearch", "base"), ("MacLiveGuideControls", "searchIDs"),
             ("MacMetadataSettings", "searchIDs"), ("PlayerOptionalTab", "macSearchID"):
            macRoutes[owner, default: []].insert(node.trimmedDescription)
        case ("MacAppearanceSearch", "targets") where node.parent?.is(LabeledExprSyntax.self) == true:
            macRoutes[owner, default: []].insert(node.trimmedDescription)
        default: break
        }
        return .visitChildren
    }

    // A wrapper is transparent only for a single view in each compilation branch.
    // Never inherit a menu's anchor inside its choices or a sibling's anchor.
    private func enclosingGroup(_ item: CodeBlockItemSyntax) -> Syntax? {
        var current: Syntax? = Syntax(item)
        while let list = current?.parent?.as(CodeBlockItemListSyntax.self), list.count == 1 {
            if let closure = list.parent?.as(ClosureExprSyntax.self),
               let call = closure.parent?.as(FunctionCallExprSyntax.self),
               call.calledExpression.trimmedDescription == "Group"
                || (isMac && call.calledExpression.trimmedDescription == "LabeledContent") {
                return Syntax(call)
            }
            guard let clause = list.parent?.as(IfConfigClauseSyntax.self),
                  let declaration = clause.parent?.parent?.as(IfConfigDeclSyntax.self),
                  let outer = declaration.parent?.as(CodeBlockItemSyntax.self) else { break }
            current = Syntax(outer)
        }
        return nil
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let owner = owners.last else { return .visitChildren }
        let kind: String
        if let name = node.calledExpression.as(DeclReferenceExprSyntax.self) {
            kind = name.baseName.text
        } else if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            kind = member.declName.baseName.text
        } else { return .visitChildren }
        calls[owner, default: []].insert(kind)
        if isAnchor(kind), let value = node.arguments.first?.expression {
            anchorExpressions[owner, default: []].append(Syntax(value))
            anchors[owner, default: []].insert(value.trimmedDescription)
            let strings = SearchAnchorStrings()
            strings.walk(value)
            if let fallback = node.arguments.first(where: { $0.label?.text == "fallbackFor" })?.expression {
                strings.walk(fallback)
                anchorExpressions[owner, default: []].append(Syntax(fallback))
            }
            anchors[owner, default: []].formUnion(strings.values)
        }
        if owner == "MacSettingsCatalog", kind == "add", let ids = node.arguments.last?.expression {
            let strings = SearchAnchorStrings()
            strings.walk(ids)
            macRoutes[owner, default: []].formUnion(strings.values)
            macRoutes[owner, default: []].formUnion(strings.members)
            if strings.references.contains("macSearchID") { macRoutes[owner, default: []].insert("macSearchID") }
            if strings.references.contains("updateEntries") { macRoutes[owner, default: []].insert("updateEntries") }
        }
        if owner == "MacAppearanceSearch", kind == "targets",
           let page = node.arguments.first?.expression {
            macRoutes[owner, default: []].insert(page.trimmedDescription)
        }
        if owner == "MacSettingsCatalog", kind == "addRatingSources" {
            macRoutes[owner, default: []].insert("addRatingSources")
        }
        if isMac, kind == "MacRatingSources",
           let prefix = node.arguments.first(where: { $0.label?.text == "prefix" })?.expression {
            definitions[kind, default: [:]]["prefix", default: []].append(Syntax(prefix))
        }
        if isMac, kind == "MacReorderRows",
           let id = node.arguments.first(where: { $0.label?.text == "settingID" })?.expression,
           let value = id.as(ClosureExprSyntax.self)?.statements.first?.item {
            anchorExpressions[owner, default: []].append(Syntax(value))
        }
        let nativeCatalog = isMac && (owner == "MacSettingsCatalog" || ["searchEntries", "helpEntries"].contains(contexts.last))
        if (owner == "SettingsSearchCatalog" || nativeCatalog), ["init", "SettingsSearchEntry"].contains(kind),
           let id = node.arguments.first?.expression,
           !(nativeCatalog && id.trimmedDescription == "entry.id"),
           let page = node.arguments.first(where: { $0.label?.text == "page" })?.expression {
            let anchor = node.arguments.first(where: { $0.label?.text == "anchorID" })?.expression ?? id
            var key = id.trimmedDescription
            var group: String?
            if nativeCatalog, let context = contexts.last {
                if owner != "MacSettingsCatalog" {
                    group = "\(owner).\(context)"
                } else if context == "updateEntries" || context == "addRatingSources" {
                    group = context
                }
                if let definition = definitions[owner]?[key]?.first?.as(StringLiteralExprSyntax.self) {
                    key = definition.trimmedDescription
                }
            }
            registrations[owner, default: []].append(.init(
                id: key, anchor: anchor == id ? key : anchor.trimmedDescription, page: page.trimmedDescription,
                routeGroup: group
            ))
        }
        guard inputKinds.contains(kind) || (node.calledExpression.is(DeclReferenceExprSyntax.self)
            && inputKinds.contains("\(owner).\(kind)")) else { return .visitChildren }
        let title = node.arguments.first { ["title", "label"].contains($0.label?.text ?? "") }
            ?? node.arguments.first { $0.label == nil }
        let content = node.additionalTrailingClosures.first(where: { $0.label.text == "label" })?.closure.statements
        var label = title?.expression.trimmedDescription ?? content?.trimmedDescription ?? "<dynamic>"
        var context = contexts.joined(separator: ".")
        if kind == "Button" {
            if let content {
                let reader = ButtonTitles(viewMode: .sourceAccurate)
                reader.walk(content)
                if !reader.titles.isEmpty { label = reader.titles.joined(separator: " / ") }
            }
            var parent = node.parent
            while let current = parent, !current.is(PatternBindingSyntax.self) {
                if let closure = current.as(ClosureExprSyntax.self),
                   let call = closure.parent?.as(FunctionCallExprSyntax.self),
                   let name = call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text,
                   name == "alert" || name == "confirmationDialog" {
                    context += "." + name
                    break
                }
                parent = current.parent
            }
        }
        var anchors: [String] = []
        for argument in node.arguments where ["searchAnchor", "searchAnchorID"].contains(argument.label?.text ?? "") {
            anchors.append(argument.expression.trimmedDescription)
            anchorExpressions[owner, default: []].append(Syntax(argument.expression))
        }
        if let fallback = node.arguments.first(where: { $0.label?.text == "searchFallbacks" }) {
            anchorExpressions[owner, default: []].append(Syntax(fallback.expression))
        }
        var ancestor: Syntax? = Syntax(node)
        while let current = ancestor, !current.is(PatternBindingSyntax.self) {
            if let item = current.as(CodeBlockItemSyntax.self) {
                ancestor = enclosingGroup(item)
                continue
            }
            if let conditional = current.as(PostfixIfConfigExprSyntax.self) {
                for clause in conditional.config.clauses {
                    if let call = clause.elements?.as(FunctionCallExprSyntax.self),
                       let member = call.calledExpression.as(MemberAccessExprSyntax.self),
                       isAnchor(member.declName.baseName.text),
                       let value = call.arguments.first?.expression {
                        anchors.append(value.trimmedDescription)
                    }
                }
            }
            if let call = current.as(FunctionCallExprSyntax.self),
               let member = call.calledExpression.as(MemberAccessExprSyntax.self),
               isAnchor(member.declName.baseName.text),
               let value = call.arguments.first?.expression {
                anchors.append(value.trimmedDescription)
                if let fallback = call.arguments.first(where: { $0.label?.text == "fallbackFor" }) {
                    anchors.append(fallback.expression.trimmedDescription)
                }
            }
            ancestor = current.parent
        }
        controls[owner, default: []].append(SearchControl(
            owner: owner, context: context, kind: kind, label: label,
            line: locations.location(for: node.positionAfterSkippingLeadingTrivia).line,
            anchors: anchors
        ))
        return .visitChildren
    }
}

let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let additionalInputs: Set<String>
if CommandLine.arguments.count > 2 {
    struct Policy: Decodable { let input_types: [String] }
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    let policy = try JSONDecoder().decode(Policy.self, from: data)
    additionalInputs = Set(policy.input_types)
} else {
    additionalInputs = []
}
let sources = root.appendingPathComponent("Sources")
guard let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: [.isRegularFileKey]) else {
    fatalError("Cannot enumerate Sources")
}
var components: [SearchComponent] = []
for case let url as URL in files where url.pathExtension == "swift" {
    let source = try String(contentsOf: url, encoding: .utf8)
    let tree = Parser.parse(source: source)
    if tree.hasError {
        let diagnostics = ParseDiagnosticsGenerator.diagnostics(for: tree)
        FileHandle.standardError.write(Data(DiagnosticsFormatter.annotatedSource(tree: tree, diags: diagnostics).utf8))
        exit(1)
    }
    let visitor = SearchInventory(
        file: String(url.path.dropFirst(root.path.count + 1)), tree: tree, additionalInputs: additionalInputs
    )
    visitor.walk(tree)
    components += visitor.components
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
FileHandle.standardOutput.write(try encoder.encode(components.sorted { ($0.file, $0.name) < ($1.file, $1.name) }))
