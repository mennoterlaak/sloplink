import Foundation
import SwiftUI
import UIKit
@preconcurrency import WebKit

struct ChatMarkdownView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let source: String
    let isStreaming: Bool
    @StateObject private var presentation: StreamingMarkdownPresentationModel

    init(source: String, isStreaming: Bool = false) {
        self.source = source
        self.isStreaming = isStreaming
        _presentation = StateObject(
            wrappedValue: StreamingMarkdownPresentationModel(
                source: source,
                isStreaming: isStreaming
            )
        )
    }

    var body: some View {
        ChatMarkdownBlocksView(blocks: presentation.document.blocks)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear {
                presentation.update(
                    source: source,
                    isStreaming: isStreaming,
                    smoothsStreaming: !reducesMotion
                )
            }
            .onChange(
                of: MarkdownPresentationInput(
                    source: source,
                    isStreaming: isStreaming,
                    smoothsStreaming: !reducesMotion
                )
            ) {
                _, input in
                presentation.update(
                    source: input.source,
                    isStreaming: input.isStreaming,
                    smoothsStreaming: input.smoothsStreaming
                )
            }
            .onDisappear {
                presentation.cancelPendingUpdate()
            }
    }

    private var reducesMotion: Bool {
        reduceMotion || markdownMotionTestOverride
    }
}

struct MarkdownPresentationInput: Equatable {
    let source: String
    let isStreaming: Bool
    let smoothsStreaming: Bool
}

struct StreamingMarkdownRevealPolicy: Equatable, Sendable {
    static let smooth = StreamingMarkdownRevealPolicy(
        minimumStep: 2,
        catchUpDivisor: 3,
        maximumStep: 96
    )

    let minimumStep: Int
    let catchUpDivisor: Int
    let maximumStep: Int

    func nextSource(from presented: String, toward latest: String) -> String {
        guard presented != latest else { return presented }
        guard latest.hasPrefix(presented) else { return latest }

        let presentedCount = presented.count
        let backlog = latest.count - presentedCount
        guard backlog > 0 else { return latest }

        let divisor = max(catchUpDivisor, 1)
        let minimum = max(minimumStep, 1)
        let maximum = max(maximumStep, minimum)
        let adaptiveStep = Int(ceil(Double(backlog) / Double(divisor)))
        let revealCount = min(backlog, min(maximum, max(minimum, adaptiveStep)))
        let revealEnd = latest.index(
            latest.startIndex,
            offsetBy: presentedCount + revealCount
        )
        return String(latest[..<revealEnd])
    }
}

/// Smooths bursty token delivery into short progressive reveals while keeping
/// Markdown parsing bounded. Larger backlogs catch up more quickly, and the
/// final non-streaming value bypasses the cadence gate so it is always exact.
@MainActor
final class StreamingMarkdownPresentationModel: ObservableObject {
    private(set) var document: ChatMarkdownDocument
    private(set) var presentedSource: String

    private var latestSource: String
    private var latestIsStreaming: Bool
    private var updateTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private let frameInterval: Duration
    private let revealPolicy: StreamingMarkdownRevealPolicy

    init(
        source: String,
        isStreaming: Bool,
        frameInterval: Duration = .milliseconds(28),
        revealPolicy: StreamingMarkdownRevealPolicy = .smooth
    ) {
        latestSource = source
        latestIsStreaming = isStreaming
        presentedSource = source
        document = ChatMarkdownDocumentCache.shared.document(
            for: source,
            allowsCaching: !isStreaming
        )
        self.frameInterval = frameInterval
        self.revealPolicy = revealPolicy
    }

    func update(
        source: String,
        isStreaming: Bool,
        smoothsStreaming: Bool = true
    ) {
        latestSource = source
        latestIsStreaming = isStreaming

        guard source != presentedSource || !isStreaming else { return }
        if isStreaming, smoothsStreaming {
            scheduleStreamingUpdateIfNeeded()
        } else {
            generation &+= 1
            updateTask?.cancel()
            updateTask = nil
            present(
                source: source,
                document: ChatMarkdownDocumentCache.shared.document(
                    for: source,
                    allowsCaching: true
                )
            )
        }
    }

    func cancelPendingUpdate() {
        generation &+= 1
        updateTask?.cancel()
        updateTask = nil
    }

    private func scheduleStreamingUpdateIfNeeded() {
        guard updateTask == nil else { return }
        generation &+= 1
        let scheduledGeneration = generation
        let interval = frameInterval

        updateTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: interval)
            } catch {
                return
            }
            guard let self,
                !Task.isCancelled,
                generation == scheduledGeneration,
                latestIsStreaming
            else { return }

            let candidate = revealPolicy.nextSource(
                from: presentedSource,
                toward: latestSource
            )
            let parsed = await Task.detached(priority: .userInitiated) {
                ChatMarkdownParser.parse(candidate)
            }.value

            guard !Task.isCancelled,
                generation == scheduledGeneration,
                latestIsStreaming
            else { return }
            present(source: candidate, document: parsed)
            updateTask = nil

            if latestSource != candidate {
                scheduleStreamingUpdateIfNeeded()
            }
        }
    }

    private func present(source: String, document: ChatMarkdownDocument) {
        guard source != presentedSource || document != self.document else { return }
        objectWillChange.send()
        presentedSource = source
        self.document = document
    }
}

private var markdownMotionTestOverride: Bool {
    #if DEBUG
        ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_REDUCE_MOTION"] == "1"
    #else
        false
    #endif
}

@MainActor
private final class ChatMarkdownDocumentCache {
    private final class Entry {
        let document: ChatMarkdownDocument

        init(document: ChatMarkdownDocument) {
            self.document = document
        }
    }

    static let shared = ChatMarkdownDocumentCache()

    private let documents = NSCache<NSString, Entry>()
    private let maximumCacheableBytes = 256 * 1_024

    private init() {
        documents.countLimit = 96
        documents.totalCostLimit = 8 * 1_024 * 1_024
    }

    func document(for source: String, allowsCaching: Bool) -> ChatMarkdownDocument {
        guard allowsCaching else { return ChatMarkdownParser.parse(source) }

        let key = source as NSString
        if let cached = documents.object(forKey: key) {
            return cached.document
        }

        let document = ChatMarkdownParser.parse(source)
        let byteCount = source.utf8.count
        if byteCount <= maximumCacheableBytes {
            documents.setObject(Entry(document: document), forKey: key, cost: byteCount)
        }
        return document
    }
}

struct FormattedFileContentView: View {
    let path: String
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isMarkdown {
                ChatMarkdownView(source: source)
            } else {
                ChatCodeBlockView(language: language, code: formattedSource)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityLabel("Contents of \(path)")
        .accessibilityIdentifier("file-preview-content")
    }

    private var fileExtension: String {
        URL(fileURLWithPath: path).pathExtension.lowercased()
    }

    private var isMarkdown: Bool {
        ["md", "markdown", "mdown", "mkdn", "mdx"].contains(fileExtension)
    }

    private var formattedSource: String {
        guard ["json", "geojson"].contains(fileExtension),
            let data = source.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let prettyData = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            ),
            let prettySource = String(data: prettyData, encoding: .utf8)
        else {
            return source
        }
        return prettySource
    }

    private var language: String {
        switch fileExtension {
        case "swift": "swift"
        case "js", "jsx", "mjs", "cjs": "javascript"
        case "ts", "tsx": "typescript"
        case "py": "python"
        case "rb": "ruby"
        case "rs": "rust"
        case "go": "go"
        case "java": "java"
        case "kt", "kts": "kotlin"
        case "c", "h": "c"
        case "cc", "cpp", "cxx", "hpp": "cpp"
        case "sh", "bash", "zsh": "shell"
        case "yaml", "yml": "yaml"
        case "toml": "toml"
        case "json", "geojson": "json"
        case "html", "htm": "html"
        case "xml": "xml"
        case "css", "scss", "sass", "less": "css"
        case "sql": "sql"
        case "lua": "lua"
        default:
            switch URL(fileURLWithPath: path).lastPathComponent.lowercased() {
            case "dockerfile": "dockerfile"
            case "makefile": "makefile"
            default: "text"
            }
        }
    }
}

private struct ChatMarkdownBlocksView: View {
    let blocks: [ChatMarkdownBlock]
    var spacing: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(blocks) { block in
                ChatMarkdownBlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChatMarkdownBlockView: View {
    let block: ChatMarkdownBlock

    @ViewBuilder
    var body: some View {
        switch block.content {
        case .paragraph(let content):
            ChatMarkdownInlineView(content: content)
        case .heading(let level, let content):
            heading(level: level, content: content)
        case .codeBlock(let language, let code):
            ChatCodeBlockView(language: language, code: code)
        case .mermaid(let code):
            ChatMermaidDiagramView(source: code)
        case .blockQuote(let blocks):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(width: 3)
                    .accessibilityHidden(true)
                AnyView(ChatMarkdownBlocksView(blocks: blocks, spacing: 10))
            }
            .padding(.leading, 10)
            .padding(.vertical, 10)
            .padding(.trailing, 12)
            .background(Color(uiColor: .secondarySystemBackground).opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Quote")
        case .unorderedList(let items):
            ChatMarkdownListView(items: items, isOrdered: false)
        case .orderedList(let items):
            ChatMarkdownListView(items: items, isOrdered: true)
        case .table(let table):
            ChatMarkdownTableView(table: table)
        case .thematicBreak:
            Divider()
                .padding(.vertical, 6)
                .accessibilityLabel("Section break")
        }
    }

    @ViewBuilder
    private func heading(level: Int, content: ChatMarkdownInline) -> some View {
        switch level {
        case 1:
            ChatMarkdownInlineView(content: content)
                .font(.title2.weight(.bold))
                .accessibilityHeading(.h1)
        case 2:
            ChatMarkdownInlineView(content: content)
                .font(.title3.weight(.bold))
                .accessibilityHeading(.h2)
        case 3:
            ChatMarkdownInlineView(content: content)
                .font(.headline)
                .accessibilityHeading(.h3)
        case 4:
            ChatMarkdownInlineView(content: content)
                .font(.subheadline.weight(.bold))
                .accessibilityHeading(.h4)
        case 5:
            ChatMarkdownInlineView(content: content)
                .font(.callout.weight(.semibold))
                .accessibilityHeading(.h5)
        default:
            ChatMarkdownInlineView(content: content)
                .font(.footnote.weight(.semibold))
                .accessibilityHeading(.h6)
        }
    }
}

private struct ChatMarkdownInlineView: View {
    let content: ChatMarkdownInline
    var horizontalAlignment: HorizontalAlignment = .leading
    var frameAlignment: Alignment = .leading
    var textAlignment: TextAlignment = .leading

    var body: some View {
        if content.segments.isEmpty {
            Text(" ")
                .accessibilityHidden(true)
        } else if content.segments.count == 1,
            case .text(let value) = content.segments[0]
        {
            richText(value)
        } else {
            VStack(alignment: horizontalAlignment, spacing: 12) {
                ForEach(Array(content.segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let value):
                        if !value.characters.isEmpty {
                            richText(value)
                        }
                    case .image(let image):
                        ChatMarkdownImageView(image: image)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func richText(_ value: AttributedString) -> some View {
        Text(value)
            .multilineTextAlignment(textAlignment)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: frameAlignment)
    }
}

private struct ChatMarkdownListView: View {
    let items: [ChatMarkdownListItem]
    let isOrdered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    marker(for: item)
                        .frame(minWidth: 24, minHeight: 24, alignment: .trailing)
                    AnyView(ChatMarkdownBlocksView(blocks: item.blocks, spacing: 8))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .contain)
            }
        }
        .padding(.leading, 2)
    }

    @ViewBuilder
    private func marker(for item: ChatMarkdownListItem) -> some View {
        if let isChecked = item.checkbox {
            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                .accessibilityLabel(isChecked ? "Completed item" : "Incomplete item")
        } else if isOrdered {
            Text("\(item.ordinal).")
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        } else {
            Text("•")
                .font(.body.weight(.bold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

private struct ChatCodeBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let language: String?
    let code: String
    @State private var didCopy = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(language?.uppercased() ?? String(localized: "Code"))
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(action: copyCode) {
                    Label(
                        didCopy ? String(localized: "Copied") : String(localized: "Copy code"),
                        systemImage: didCopy ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.medium))
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat-code-copy")
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemBackground))

            Divider()

            ScrollView(.horizontal) {
                Text(highlightedCode)
                    .font(.system(.callout, design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .accessibilityLabel(language.map { "\($0) code" } ?? String(localized: "Code"))
                    .accessibilityValue(code)
            }
            .scrollIndicators(.visible)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-code-block")
    }

    private var highlightedCode: AttributedString {
        var result = AttributedString()
        for token in ChatCodeTokenizer.tokenize(code, language: language) {
            var segment = AttributedString(token.text)
            segment.foregroundColor = color(for: token.kind)
            result.append(segment)
        }
        return result
    }

    private func color(for token: ChatCodeTokenKind) -> Color {
        switch token {
        case .plain: .primary
        case .keyword:
            colorScheme == .dark ? Color(red: 0.82, green: 0.57, blue: 1) : Color(red: 0.48, green: 0.16, blue: 0.65)
        case .string:
            colorScheme == .dark ? Color(red: 0.62, green: 0.83, blue: 0.48) : Color(red: 0.16, green: 0.48, blue: 0.18)
        case .number:
            colorScheme == .dark ? Color(red: 1, green: 0.69, blue: 0.39) : Color(red: 0.66, green: 0.31, blue: 0.04)
        case .comment: .secondary
        }
    }

    private func copyCode() {
        UIPasteboard.general.string = code
        withAnimation(.easeOut(duration: 0.15)) {
            didCopy = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(.easeOut(duration: 0.15)) {
                didCopy = false
            }
        }
    }
}

private struct ChatMarkdownTableView: View {
    let table: ChatMarkdownTable

    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                if !table.header.isEmpty {
                    tableRow(table.header, rowIndex: 0, isHeader: true)
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    tableRow(row, rowIndex: index + 1, isHeader: false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
            }
        }
        .scrollIndicators(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table with \(table.rows.count) rows and \(table.alignments.count) columns")
        .accessibilityIdentifier("chat-markdown-table")
    }

    private func tableRow(
        _ cells: [ChatMarkdownInline],
        rowIndex: Int,
        isHeader: Bool
    ) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { columnIndex, content in
                ChatMarkdownInlineView(
                    content: content,
                    horizontalAlignment: horizontalAlignment(for: columnIndex),
                    frameAlignment: frameAlignment(for: columnIndex),
                    textAlignment: textAlignment(for: columnIndex)
                )
                .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(
                    minWidth: 112,
                    maxWidth: 280,
                    minHeight: 44,
                    alignment: frameAlignment(for: columnIndex)
                )
                .background(
                    isHeader
                        ? Color(uiColor: .secondarySystemBackground)
                        : rowIndex.isMultiple(of: 2)
                            ? Color(uiColor: .tertiarySystemBackground).opacity(0.45)
                            : Color.clear
                )
                .overlay {
                    Rectangle()
                        .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
                }
                .accessibilityLabel(
                    isHeader
                        ? "Column \(columnIndex + 1): \(content.plainText)"
                        : "Row \(rowIndex), column \(columnIndex + 1): \(content.plainText)"
                )
            }
        }
    }

    private func alignment(for columnIndex: Int) -> ChatMarkdownTableAlignment {
        table.alignments.indices.contains(columnIndex) ? table.alignments[columnIndex] : .leading
    }

    private func frameAlignment(for columnIndex: Int) -> Alignment {
        switch alignment(for: columnIndex) {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func horizontalAlignment(for columnIndex: Int) -> HorizontalAlignment {
        switch alignment(for: columnIndex) {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func textAlignment(for columnIndex: Int) -> TextAlignment {
        switch alignment(for: columnIndex) {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private struct ChatMermaidDiagramView: View {
    let source: String
    @State private var height: CGFloat = 220
    @State private var renderState: MermaidRenderState = .loading
    @State private var reloadID = UUID()

    var body: some View {
        Group {
            switch renderState {
            case .failed(let message):
                VStack(alignment: .leading, spacing: 12) {
                    Label("Diagram could not be rendered", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ChatCodeBlockView(language: "mermaid", code: source)
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        renderState = .loading
                        reloadID = UUID()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(14)
            case .loading, .rendered:
                ZStack {
                    MermaidWebView(source: source, height: $height, renderState: $renderState)
                        .id(reloadID)
                        .frame(height: height)
                    if renderState == .loading {
                        ProgressView("Rendering diagram…")
                            .padding(16)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mermaid diagram")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("chat-mermaid-diagram")
    }

    private var accessibilityValue: String {
        switch renderState {
        case .loading: String(localized: "Rendering")
        case .rendered: String(localized: "Rendered")
        case .failed: String(localized: "Source shown because rendering failed")
        }
    }
}

private enum MermaidRenderState: Equatable {
    case loading
    case rendered
    case failed(String)
}

private struct MermaidWebView: UIViewRepresentable {
    let source: String
    @Binding var height: CGFloat
    @Binding var renderState: MermaidRenderState
    @Environment(\.colorScheme) private var colorScheme

    private static let messageHandlerName = "mermaidRender"
    private static let librarySource: String? = {
        guard
            let libraryURL = Bundle.main.url(
                forResource: "mermaid.tiny-11.16.0",
                withExtension: "js"
            )
        else {
            return nil
        }
        return try? String(contentsOf: libraryURL, encoding: .utf8)
    }()

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        if let librarySource = Self.librarySource {
            configuration.userContentController.addUserScript(
                WKUserScript(
                    source: librarySource,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                    in: .page
                )
            )
        }
        configuration.userContentController.add(
            context.coordinator,
            name: Self.messageHandlerName
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.showsHorizontalScrollIndicator = true
        webView.scrollView.showsVerticalScrollIndicator = true
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        let signature = "\(colorScheme)-\(source)"
        guard context.coordinator.loadedSignature != signature else { return }
        context.coordinator.loadedSignature = signature
        webView.loadHTMLString(renderHTML, baseURL: nil)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.messageHandlerName
        )
    }

    private var renderHTML: String {
        let encodedSource = Data(source.utf8).base64EncodedString()
        let theme = colorScheme == .dark ? "dark" : "default"
        let foreground = colorScheme == .dark ? "#f2f2f7" : "#1c1c1e"

        return """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
              <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-sloplink-mermaid'; style-src 'unsafe-inline'; img-src data: blob:; connect-src 'none'; base-uri 'none'; form-action 'none'">
              <style>
                :root { color-scheme: \(colorScheme == .dark ? "dark" : "light"); }
                * { box-sizing: border-box; }
                html, body { margin: 0; padding: 0; background: transparent; color: \(foreground); }
                body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; overflow: auto; }
                #diagram { display: flex; justify-content: flex-start; min-width: 100%; padding: 16px; }
                #diagram svg { display: block; flex: none; height: auto; max-width: none !important; }
              </style>
            </head>
            <body>
              <div id="diagram" role="img" aria-label="Mermaid diagram"></div>
              <script nonce="sloplink-mermaid">
                const bridge = window.webkit.messageHandlers.\(Self.messageHandlerName);
                const sourceBytes = Uint8Array.from(atob('\(encodedSource)'), value => value.charCodeAt(0));
                const source = new TextDecoder().decode(sourceBytes);
                const diagram = document.getElementById('diagram');

                function reportHeight() {
                  bridge.postMessage({ status: 'height', height: Math.ceil(document.documentElement.scrollHeight) });
                }

                async function renderDiagram() {
                  try {
                    await document.fonts.ready;
                    mermaid.initialize({
                      startOnLoad: false,
                      securityLevel: 'strict',
                      suppressErrorRendering: true,
                      theme: '\(theme)',
                      fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif',
                      flowchart: { useMaxWidth: false, htmlLabels: false }
                    });
                    const result = await mermaid.render('sloplink-mermaid', source);
                    diagram.innerHTML = result.svg;
                    const svg = diagram.querySelector('svg');
                    if (svg) {
                      const viewBox = svg.viewBox && svg.viewBox.baseVal;
                      const naturalWidth = viewBox && viewBox.width ? viewBox.width : svg.getBoundingClientRect().width;
                      svg.style.width = naturalWidth > 0 ? `${naturalWidth}px` : '100%';
                      svg.removeAttribute('height');
                    }
                    requestAnimationFrame(() => {
                      reportHeight();
                      bridge.postMessage({ status: 'rendered' });
                    });
                    new ResizeObserver(reportHeight).observe(diagram);
                  } catch (error) {
                    bridge.postMessage({
                      status: 'failed',
                      message: error && error.message ? error.message : 'Unknown Mermaid rendering error.'
                    });
                  }
                }

                window.addEventListener('load', renderDiagram, { once: true });
                window.addEventListener('resize', reportHeight);
              </script>
            </body>
            </html>
            """
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: MermaidWebView
        var loadedSignature: String?

        init(parent: MermaidWebView) {
            self.parent = parent
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any],
                let status = body["status"] as? String
            else { return }

            switch status {
            case "height":
                guard let measuredHeight = body["height"] as? NSNumber else { return }
                parent.height = min(max(CGFloat(truncating: measuredHeight), 160), 720)
            case "rendered":
                parent.renderState = .rendered
            case "failed":
                parent.renderState = .failed(
                    body["message"] as? String ?? String(localized: "Unknown Mermaid rendering error.")
                )
            default:
                break
            }
        }
    }
}

private struct ChatMarkdownImageView: View {
    @Environment(\.openURL) private var openURL
    let image: ChatMarkdownImage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            imageSurface
            if !image.altText.isEmpty {
                Text(image.altText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(image.altText.isEmpty ? String(localized: "Image") : image.altText)
        .accessibilityIdentifier("chat-markdown-image")
    }

    @ViewBuilder
    private var imageSurface: some View {
        if let embeddedImage {
            destinationButton {
                Image(uiImage: embeddedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 520)
            }
        } else if let scheme = image.sourceURL.scheme?.lowercased(),
            scheme == "https" || scheme == "http"
        {
            destinationButton {
                AsyncImage(url: image.sourceURL, transaction: Transaction(animation: .easeInOut)) { phase in
                    switch phase {
                    case .empty:
                        ProgressView("Loading image…")
                            .frame(maxWidth: .infinity, minHeight: 120)
                    case .success(let value):
                        value
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 520)
                    case .failure:
                        unavailableImage("Image could not be loaded")
                    @unknown default:
                        unavailableImage("Image unavailable")
                    }
                }
            }
        } else {
            Button {
                openURL(image.destinationURL ?? image.sourceURL)
            } label: {
                unavailableImage("Open image file")
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func destinationButton<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if let destination = image.destinationURL {
            Button {
                openURL(destination)
            } label: {
                content()
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    private func unavailableImage(_ title: LocalizedStringKey) -> some View {
        Label(title, systemImage: "photo")
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 96)
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var embeddedImage: UIImage? {
        guard image.sourceURL.scheme?.lowercased() == "data" else { return nil }
        let value = image.sourceURL.absoluteString
        guard let comma = value.firstIndex(of: ",") else { return nil }
        let metadata = value[..<comma]
        let payload = String(value[value.index(after: comma)...])
        let data: Data?
        if metadata.lowercased().contains(";base64") {
            data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        } else {
            data = payload.removingPercentEncoding?.data(using: .utf8)
        }
        return data.flatMap(UIImage.init(data:))
    }
}
