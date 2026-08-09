import Foundation

struct ChatMarkdownDocument: Equatable, Sendable {
    var blocks: [ChatMarkdownBlock]
}

struct ChatMarkdownBlock: Equatable, Identifiable, Sendable {
    indirect enum Content: Equatable, Sendable {
        case paragraph(ChatMarkdownInline)
        case heading(level: Int, content: ChatMarkdownInline)
        case codeBlock(language: String?, code: String)
        case mermaid(code: String)
        case blockQuote([ChatMarkdownBlock])
        case unorderedList([ChatMarkdownListItem])
        case orderedList([ChatMarkdownListItem])
        case table(ChatMarkdownTable)
        case thematicBreak
    }

    var id: Int
    var content: Content
}

struct ChatMarkdownListItem: Equatable, Identifiable, Sendable {
    var id: Int
    var ordinal: Int
    var checkbox: Bool?
    var blocks: [ChatMarkdownBlock]
}

enum ChatMarkdownTableAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing
}

struct ChatMarkdownTable: Equatable, Sendable {
    var alignments: [ChatMarkdownTableAlignment]
    var header: [ChatMarkdownInline]
    var rows: [[ChatMarkdownInline]]
}

struct ChatMarkdownInline: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case text(AttributedString)
        case image(ChatMarkdownImage)
    }

    var segments: [Segment]

    var plainText: String {
        segments.map { segment in
            switch segment {
            case .text(let value): String(value.characters)
            case .image(let image): image.altText
            }
        }.joined()
    }

    func droppingLeadingCharacters(_ count: Int) -> ChatMarkdownInline {
        guard count > 0 else { return self }
        var remaining = count
        var output: [Segment] = []

        for segment in segments {
            guard remaining > 0 else {
                output.append(segment)
                continue
            }
            switch segment {
            case .text(var value):
                let removable = min(remaining, value.characters.count)
                let boundary = value.characters.index(value.startIndex, offsetBy: removable)
                value.removeSubrange(value.startIndex..<boundary)
                remaining -= removable
                if !value.characters.isEmpty {
                    output.append(.text(value))
                }
            case .image:
                output.append(segment)
            }
        }

        return ChatMarkdownInline(segments: output)
    }
}

struct ChatMarkdownImage: Equatable, Sendable {
    var sourceURL: URL
    var destinationURL: URL?
    var altText: String
}

enum ChatCodeTokenKind: Equatable, Sendable {
    case plain
    case keyword
    case string
    case number
    case comment
}

struct ChatCodeToken: Equatable, Sendable {
    var kind: ChatCodeTokenKind
    var text: String
}

enum ChatMarkdownParser {
    static func parse(_ source: String) -> ChatMarkdownDocument {
        guard !source.isEmpty else { return ChatMarkdownDocument(blocks: []) }

        let prepared = MarkdownImagePreprocessor.prepare(source)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let attributed = try? AttributedString(markdown: prepared.source, options: options) else {
            return ChatMarkdownDocument(
                blocks: [
                    ChatMarkdownBlock(
                        id: 0,
                        content: .paragraph(ChatMarkdownInline(segments: [.text(AttributedString(source))]))
                    )
                ]
            )
        }

        let root = MarkdownIntentNode(intent: nil)
        for run in attributed.runs {
            let value = AttributedString(attributed[run.range])
            let components = run.presentationIntent?.components.reversed() ?? []
            if components.isEmpty {
                root.append(value)
                continue
            }

            var node = root
            for component in components {
                node = node.child(for: component)
            }
            node.append(value)
        }

        let mapper = MarkdownIntentMapper(placeholderImages: prepared.images)
        var blocks = root.children.compactMap(mapper.block)
        if !root.attributed.characters.isEmpty {
            blocks.insert(
                ChatMarkdownBlock(id: -1, content: .paragraph(mapper.inline(root.attributed))),
                at: 0
            )
        }
        if blocks.isEmpty, !source.isEmpty {
            return ChatMarkdownDocument(
                blocks: [
                    ChatMarkdownBlock(
                        id: 0,
                        content: .paragraph(ChatMarkdownInline(segments: [.text(AttributedString(source))]))
                    )
                ]
            )
        }
        return ChatMarkdownDocument(blocks: blocks)
    }
}

private final class MarkdownIntentNode {
    let intent: PresentationIntent.IntentType?
    var children: [MarkdownIntentNode] = []
    var attributed = AttributedString()

    init(intent: PresentationIntent.IntentType?) {
        self.intent = intent
    }

    func child(for intent: PresentationIntent.IntentType) -> MarkdownIntentNode {
        if let last = children.last, last.intent?.identity == intent.identity {
            return last
        }
        let child = MarkdownIntentNode(intent: intent)
        children.append(child)
        return child
    }

    func append(_ value: AttributedString) {
        attributed.append(value)
    }
}

private struct MarkdownIntentMapper {
    var placeholderImages: [String: ChatMarkdownImage] = [:]

    func block(_ node: MarkdownIntentNode) -> ChatMarkdownBlock? {
        guard let intent = node.intent else { return nil }
        switch intent.kind {
        case .paragraph:
            return ChatMarkdownBlock(id: intent.identity, content: .paragraph(inline(node.attributed)))
        case .header(let level):
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .heading(level: level, content: inline(node.attributed))
            )
        case .codeBlock(let languageHint):
            let language = normalizedLanguage(languageHint)
            if language?.lowercased() == "mermaid" {
                return ChatMarkdownBlock(
                    id: intent.identity,
                    content: .mermaid(code: String(node.attributed.characters))
                )
            }
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .codeBlock(language: language, code: String(node.attributed.characters))
            )
        case .blockQuote:
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .blockQuote(node.children.compactMap(block))
            )
        case .unorderedList:
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .unorderedList(node.children.compactMap(listItem))
            )
        case .orderedList:
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .orderedList(node.children.compactMap(listItem))
            )
        case .table(let columns):
            return ChatMarkdownBlock(
                id: intent.identity,
                content: .table(table(node, columns: columns))
            )
        case .thematicBreak:
            return ChatMarkdownBlock(id: intent.identity, content: .thematicBreak)
        case .listItem, .tableHeaderRow, .tableRow, .tableCell:
            return nil
        @unknown default:
            if !node.attributed.characters.isEmpty {
                return ChatMarkdownBlock(id: intent.identity, content: .paragraph(inline(node.attributed)))
            }
            let nested = node.children.compactMap(block)
            guard !nested.isEmpty else { return nil }
            return ChatMarkdownBlock(id: intent.identity, content: .blockQuote(nested))
        }
    }

    private func listItem(_ node: MarkdownIntentNode) -> ChatMarkdownListItem? {
        guard let intent = node.intent,
            case .listItem(let ordinal) = intent.kind
        else { return nil }
        var blocks = node.children.compactMap(block)
        let checkbox = blocks.first.flatMap { first -> Bool? in
            guard case .paragraph(let content) = first.content else { return nil }
            let prefix = content.plainText.prefix(3).lowercased()
            guard prefix == "[x]" || prefix == "[ ]" else { return nil }
            return prefix == "[x]"
        }
        if checkbox != nil, !blocks.isEmpty,
            case .paragraph(let content) = blocks[0].content
        {
            let dropCount = content.plainText.dropFirst(3).first.map { $0.isWhitespace ? 4 : 3 } ?? 3
            blocks[0].content = .paragraph(content.droppingLeadingCharacters(dropCount))
        }
        return ChatMarkdownListItem(
            id: intent.identity,
            ordinal: ordinal,
            checkbox: checkbox,
            blocks: blocks
        )
    }

    private func table(
        _ node: MarkdownIntentNode,
        columns: [PresentationIntent.TableColumn]
    ) -> ChatMarkdownTable {
        let alignments = columns.map { column in
            switch column.alignment {
            case .left: ChatMarkdownTableAlignment.leading
            case .center: ChatMarkdownTableAlignment.center
            case .right: ChatMarkdownTableAlignment.trailing
            @unknown default: ChatMarkdownTableAlignment.leading
            }
        }
        var header = Array(repeating: ChatMarkdownInline(segments: []), count: columns.count)
        var rows: [[ChatMarkdownInline]] = []

        for rowNode in node.children {
            guard let rowIntent = rowNode.intent else { continue }
            let isHeader: Bool
            let rowIndex: Int
            switch rowIntent.kind {
            case .tableHeaderRow:
                isHeader = true
                rowIndex = 0
            case .tableRow(let index):
                isHeader = false
                rowIndex = max(index - 1, 0)
            default:
                continue
            }

            var cells = Array(repeating: ChatMarkdownInline(segments: []), count: columns.count)
            for cellNode in rowNode.children {
                guard let cellIntent = cellNode.intent,
                    case .tableCell(let columnIndex) = cellIntent.kind,
                    cells.indices.contains(columnIndex)
                else { continue }
                cells[columnIndex] = inline(cellNode.attributed)
            }
            if isHeader {
                header = cells
            } else {
                while rows.count <= rowIndex {
                    rows.append(Array(repeating: ChatMarkdownInline(segments: []), count: columns.count))
                }
                rows[rowIndex] = cells
            }
        }

        return ChatMarkdownTable(alignments: alignments, header: header, rows: rows)
    }

    fileprivate func inline(_ source: AttributedString) -> ChatMarkdownInline {
        var segments: [ChatMarkdownInline.Segment] = []
        for run in source.runs {
            var value = AttributedString(source[run.range])
            value.presentationIntent = nil
            if let sourceURL = run.imageURL {
                let image = ChatMarkdownImage(
                    sourceURL: sourceURL,
                    destinationURL: run.link,
                    altText: String(value.characters)
                )
                segments.append(.image(image))
                continue
            }

            value.imageURL = nil
            appendTextAndPlaceholders(decoratedLinks(in: value), to: &segments)
        }
        return ChatMarkdownInline(segments: segments)
    }

    private func appendTextAndPlaceholders(
        _ value: AttributedString,
        to segments: inout [ChatMarkdownInline.Segment]
    ) {
        let plain = String(value.characters)
        var cursor = plain.startIndex
        while cursor < plain.endIndex {
            let match = placeholderImages.keys.compactMap { placeholder -> (String, Range<String.Index>)? in
                guard let range = plain.range(of: placeholder, range: cursor..<plain.endIndex) else { return nil }
                return (placeholder, range)
            }.min { $0.1.lowerBound < $1.1.lowerBound }

            guard let (placeholder, range) = match,
                let lower = AttributedString.Index(range.lowerBound, within: value),
                let upper = AttributedString.Index(range.upperBound, within: value)
            else {
                appendText(
                    AttributedString(value[AttributedString.Index(cursor, within: value)!..<value.endIndex]),
                    to: &segments)
                return
            }
            if cursor < range.lowerBound,
                let textLower = AttributedString.Index(cursor, within: value)
            {
                appendText(AttributedString(value[textLower..<lower]), to: &segments)
            }
            if let image = placeholderImages[placeholder] {
                segments.append(.image(image))
            }
            cursor = range.upperBound
            if upper == value.endIndex { return }
        }
    }

    private func appendText(
        _ value: AttributedString,
        to segments: inout [ChatMarkdownInline.Segment]
    ) {
        guard !value.characters.isEmpty else { return }
        if case .text(var existing)? = segments.last {
            existing.append(value)
            segments[segments.count - 1] = .text(existing)
        } else {
            segments.append(.text(value))
        }
    }

    private func decoratedLinks(in source: AttributedString) -> AttributedString {
        var result = source
        for run in result.runs {
            guard let url = run.link,
                let scheme = url.scheme?.lowercased(),
                ["javascript", "vbscript", "data"].contains(scheme)
            else { continue }
            result[run.range].link = nil
        }

        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return result
        }
        let plain = String(result.characters)
        let matches = detector.matches(
            in: plain,
            range: NSRange(plain.startIndex..<plain.endIndex, in: plain)
        )
        for match in matches {
            guard let url = match.url,
                let stringRange = Range(match.range, in: plain),
                let lower = AttributedString.Index(stringRange.lowerBound, within: result),
                let upper = AttributedString.Index(stringRange.upperBound, within: result)
            else { continue }
            let range = lower..<upper
            if result[range].runs.contains(where: { $0.link != nil }) { continue }
            result[range].link = url
        }
        return result
    }

    private func normalizedLanguage(_ hint: String?) -> String? {
        guard
            let value = hint?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0.isWhitespace })
                .first.map(String.init),
            !value.isEmpty
        else { return nil }
        return value
    }
}

private enum MarkdownImagePreprocessor {
    struct Prepared {
        var source: String
        var images: [String: ChatMarkdownImage]
    }

    static func prepare(_ source: String) -> Prepared {
        guard
            let expression = try? NSRegularExpression(
                pattern: #"\[!\[([^\]]*)\]\(([^\s\)]+)(?:\s+\"[^\"]*\")?\)\]\(([^\s\)]+)(?:\s+\"[^\"]*\")?\)"#
            )
        else {
            return Prepared(source: source, images: [:])
        }

        var images: [String: ChatMarkdownImage] = [:]
        var output = ""
        var isInFence = false
        var fenceMarker: String?
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)

        for (lineIndex, substring) in lines.enumerated() {
            var line = String(substring)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fenceMarker {
                if trimmed.hasPrefix(marker) {
                    isInFence = false
                    fenceMarker = nil
                }
            } else if trimmed.hasPrefix("```") {
                isInFence = true
                fenceMarker = "```"
            } else if trimmed.hasPrefix("~~~") {
                isInFence = true
                fenceMarker = "~~~"
            }

            if !isInFence {
                let matches = expression.matches(
                    in: line,
                    range: NSRange(line.startIndex..<line.endIndex, in: line)
                ).reversed()
                for match in matches {
                    guard let fullRange = Range(match.range(at: 0), in: line),
                        let altRange = Range(match.range(at: 1), in: line),
                        let sourceRange = Range(match.range(at: 2), in: line),
                        let destinationRange = Range(match.range(at: 3), in: line),
                        let sourceURL = URL(string: String(line[sourceRange])),
                        let destinationURL = URL(string: String(line[destinationRange]))
                    else { continue }
                    let placeholder = "\u{E000}sloplink-image-\(lineIndex)-\(match.range.location)\u{E001}"
                    images[placeholder] = ChatMarkdownImage(
                        sourceURL: sourceURL,
                        destinationURL: destinationURL,
                        altText: String(line[altRange])
                    )
                    line.replaceSubrange(fullRange, with: placeholder)
                }
            }

            output += line
            if lineIndex < lines.count - 1 { output += "\n" }
        }
        return Prepared(source: output, images: images)
    }
}

enum ChatCodeTokenizer {
    static func tokenize(_ source: String, language: String?) -> [ChatCodeToken] {
        guard !source.isEmpty else { return [] }
        let profile = LanguageProfile(language: language)
        var tokens: [ChatCodeToken] = []
        var index = source.startIndex

        while index < source.endIndex {
            if let marker = profile.blockCommentStart,
                source[index...].hasPrefix(marker)
            {
                let endMarker = profile.blockCommentEnd ?? "*/"
                let end = source[index...].range(of: endMarker).map(\.upperBound) ?? source.endIndex
                append(.comment, String(source[index..<end]), to: &tokens)
                index = end
                continue
            }
            if profile.lineCommentMarkers.contains(where: { source[index...].hasPrefix($0) }) {
                let end = source[index...].firstIndex(of: "\n") ?? source.endIndex
                append(.comment, String(source[index..<end]), to: &tokens)
                index = end
                continue
            }

            let character = source[index]
            if profile.stringDelimiters.contains(character) {
                let end = endOfString(in: source, from: index, delimiter: character)
                append(.string, String(source[index..<end]), to: &tokens)
                index = end
                continue
            }
            if character.isNumber {
                let end = source[index...].firstIndex(where: { !$0.isNumberLike }) ?? source.endIndex
                append(.number, String(source[index..<end]), to: &tokens)
                index = end
                continue
            }
            if character.isIdentifierStart {
                let end = source[index...].firstIndex(where: { !$0.isIdentifierContinuation }) ?? source.endIndex
                let word = String(source[index..<end])
                append(profile.keywords.contains(word) ? .keyword : .plain, word, to: &tokens)
                index = end
                continue
            }

            let next = source.index(after: index)
            append(.plain, String(source[index..<next]), to: &tokens)
            index = next
        }
        return tokens
    }

    private static func append(
        _ kind: ChatCodeTokenKind,
        _ text: String,
        to tokens: inout [ChatCodeToken]
    ) {
        guard !text.isEmpty else { return }
        if tokens.last?.kind == kind {
            tokens[tokens.count - 1].text += text
        } else {
            tokens.append(ChatCodeToken(kind: kind, text: text))
        }
    }

    private static func endOfString(
        in source: String,
        from start: String.Index,
        delimiter: Character
    ) -> String.Index {
        var index = source.index(after: start)
        var isEscaped = false
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            if character == delimiter, !isEscaped {
                return next
            }
            if character == "\\" {
                isEscaped.toggle()
            } else {
                isEscaped = false
            }
            index = next
        }
        return source.endIndex
    }
}

private struct LanguageProfile {
    var keywords: Set<String>
    var lineCommentMarkers: [String]
    var blockCommentStart: String?
    var blockCommentEnd: String?
    var stringDelimiters: Set<Character>

    init(language: String?) {
        let key = Self.normalized(language)
        keywords = Self.keywords[key] ?? Self.commonKeywords
        stringDelimiters = ["\"", "'", "`"]

        switch key {
        case "python", "py", "ruby", "rb", "shell", "sh", "bash", "zsh", "yaml", "yml", "toml":
            lineCommentMarkers = ["#"]
            blockCommentStart = nil
            blockCommentEnd = nil
        case "sql", "lua":
            lineCommentMarkers = ["--"]
            blockCommentStart = key == "sql" ? "/*" : nil
            blockCommentEnd = key == "sql" ? "*/" : nil
        case "html", "xml":
            lineCommentMarkers = []
            blockCommentStart = "<!--"
            blockCommentEnd = "-->"
        case "json":
            lineCommentMarkers = []
            blockCommentStart = nil
            blockCommentEnd = nil
        default:
            lineCommentMarkers = ["//"]
            blockCommentStart = "/*"
            blockCommentEnd = "*/"
        }
    }

    private static func normalized(_ language: String?) -> String {
        language?
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .first.map(String.init) ?? ""
    }

    private static let commonKeywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "default",
        "defer", "do", "else", "enum", "export", "extends", "false", "final", "for", "from", "func",
        "function", "guard", "if", "import", "in", "interface", "internal", "is", "let", "nil", "null",
        "private", "protocol", "public", "repeat", "return", "static", "struct", "switch", "throw", "throws",
        "true", "try", "typealias", "var", "where", "while",
    ]

    private static let keywords: [String: Set<String>] = [
        "swift": commonKeywords.union([
            "actor", "any", "associatedtype", "convenience", "didSet", "distributed", "dynamic", "extension",
            "fileprivate", "inout", "lazy", "mutating", "nonisolated", "open", "optional", "override", "required",
            "self", "some", "subscript", "super", "willSet",
        ]),
        "javascript": commonKeywords.union([
            "delete", "instanceof", "new", "this", "typeof", "undefined", "void", "with", "yield",
        ]),
        "js": commonKeywords.union([
            "delete", "instanceof", "new", "this", "typeof", "undefined", "void", "with", "yield",
        ]),
        "typescript": commonKeywords.union([
            "abstract", "declare", "implements", "keyof", "namespace", "readonly", "satisfies", "unknown",
        ]),
        "ts": commonKeywords.union([
            "abstract", "declare", "implements", "keyof", "namespace", "readonly", "satisfies", "unknown",
        ]),
        "python": [
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
            "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
            "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield",
        ],
        "py": [
            "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
            "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
            "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield",
        ],
        "json": ["false", "null", "true"],
        "sql": [
            "ALTER", "AND", "AS", "ASC", "BEGIN", "BY", "CASE", "CREATE", "DELETE", "DESC", "DISTINCT",
            "DROP", "ELSE", "END", "FROM", "GROUP", "HAVING", "IN", "INSERT", "INTO", "IS", "JOIN", "LIMIT",
            "NOT", "NULL", "ON", "OR", "ORDER", "SELECT", "SET", "TABLE", "THEN", "UNION", "UPDATE", "VALUES",
            "WHEN", "WHERE",
        ],
    ]
}

extension Character {
    fileprivate var isIdentifierStart: Bool {
        isLetter || self == "_" || self == "$"
    }

    fileprivate var isIdentifierContinuation: Bool {
        isIdentifierStart || isNumber
    }

    fileprivate var isNumberLike: Bool {
        isNumber || self == "." || self == "_" || self == "x" || self == "X"
            || ("a"..."f").contains(self.lowercased().first ?? self)
    }
}

struct ChatFileLink: Equatable, Sendable {
    var path: String
    var line: Int?
    var column: Int?

    static func resolve(
        _ url: URL,
        projectRoots: [String],
        projectName: String?
    ) -> ChatFileLink? {
        let scheme = url.scheme?.lowercased()
        if let scheme, ["http", "https", "mailto", "tel", "data", "javascript", "vbscript"].contains(scheme) {
            return nil
        }

        let decoded = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        if scheme != "file", decoded.contains("://") { return nil }

        var value = scheme == "file" ? url.path : decoded
        let parsedURLFragment = url.fragment.map(parseFragment)
        var line = parsedURLFragment?.line
        var column = parsedURLFragment?.column

        if let hash = value.firstIndex(of: "#") {
            let fragment = String(value[value.index(after: hash)...])
            value = String(value[..<hash])
            let parsed = parseFragment(fragment)
            line = line ?? parsed.line
            column = column ?? parsed.column
        }
        if let query = value.firstIndex(of: "?") {
            value = String(value[..<query])
        }
        let suffixed = parseLineSuffix(value)
        value = suffixed.path
        line = line ?? suffixed.line
        column = column ?? suffixed.column

        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let normalizedRoots =
            projectRoots
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
        if value.hasPrefix("/") {
            guard let root = normalizedRoots.first(where: { value == "/\($0)" || value.hasPrefix("/\($0)/") }) else {
                return nil
            }
            value = String(value.dropFirst(root.count + 1))
            if value.hasPrefix("/") { value.removeFirst() }
        } else {
            while value.hasPrefix("./") { value.removeFirst(2) }
            if let projectName, value.hasPrefix("\(projectName)/") {
                value.removeFirst(projectName.count + 1)
            }
        }

        guard let path = normalizedRelativePath(value), !path.isEmpty else { return nil }
        return ChatFileLink(path: path, line: line, column: column)
    }

    private static func parseLineSuffix(_ source: String) -> (path: String, line: Int?, column: Int?) {
        guard let expression = try? NSRegularExpression(pattern: #":(\d+)(?::(\d+))?$"#),
            let match = expression.firstMatch(
                in: source,
                range: NSRange(source.startIndex..<source.endIndex, in: source)
            ),
            let fullRange = Range(match.range(at: 0), in: source),
            let lineRange = Range(match.range(at: 1), in: source)
        else {
            return (source, nil, nil)
        }
        let column = Range(match.range(at: 2), in: source).flatMap { Int(source[$0]) }
        return (String(source[..<fullRange.lowerBound]), Int(source[lineRange]), column)
    }

    private static func parseFragment(_ source: String) -> (line: Int?, column: Int?) {
        guard let expression = try? NSRegularExpression(pattern: #"^[Ll](\d+)(?:[Cc](\d+))?$"#),
            let match = expression.firstMatch(
                in: source,
                range: NSRange(source.startIndex..<source.endIndex, in: source)
            ),
            let lineRange = Range(match.range(at: 1), in: source)
        else {
            return (nil, nil)
        }
        let column = Range(match.range(at: 2), in: source).flatMap { Int(source[$0]) }
        return (Int(source[lineRange]), column)
    }

    private static func normalizedRelativePath(_ source: String) -> String? {
        var components: [Substring] = []
        for component in source.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default:
                components.append(component)
            }
        }
        return components.joined(separator: "/")
    }
}
