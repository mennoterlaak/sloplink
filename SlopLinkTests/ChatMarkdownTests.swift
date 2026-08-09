import Foundation
import Testing

@testable import SlopLink

struct ChatMarkdownTests {
    @Test func stockToolKindsUseDistinctNativeChatPresentation() {
        let expectations: [(TimelineKind, String, String)] = [
            (.fileChange, String(localized: "File change"), "doc.badge.gearshape"),
            (.webSearch, String(localized: "Web search"), "magnifyingglass"),
            (.imageView, String(localized: "Image view"), "photo"),
            (.mcpToolCall, String(localized: "MCP tool"), "shippingbox"),
            (.dynamicToolCall, String(localized: "Tool"), "wrench.and.screwdriver"),
            (.collaboration, String(localized: "Collaboration"), "person.2"),
        ]

        for (kind, title, image) in expectations {
            #expect(ChatTimelinePresentation.title(for: kind) == title)
            #expect(ChatTimelinePresentation.systemImage(for: kind) == image)
        }
        #expect(Set(expectations.map(\.1)).count == expectations.count)
        #expect(Set(expectations.map(\.2)).count == expectations.count)
    }

    @Test func parsesCommonResponseBlocksAndInlineFormatting() throws {
        let source = """
            # Result

            This is **bold**, *emphasized*, ~~removed~~, `inline code`, and a [link](https://example.com).

            > A quoted conclusion.

            ---

            ```swift
            let answer = 42
            ```
            """

        let document = ChatMarkdownParser.parse(source)

        #expect(document.blocks.count == 5)
        guard case .heading(let level, let heading) = document.blocks[0].content else {
            Issue.record("Expected a heading")
            return
        }
        #expect(level == 1)
        #expect(heading.plainText == "Result")

        guard case .paragraph(let paragraph) = document.blocks[1].content else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(paragraph.plainText.contains("bold, emphasized, removed, inline code"))
        #expect(paragraph.links == [URL(string: "https://example.com")!])

        guard case .blockQuote(let quote) = document.blocks[2].content else {
            Issue.record("Expected a block quote")
            return
        }
        #expect(quote.count == 1)

        guard case .thematicBreak = document.blocks[3].content else {
            Issue.record("Expected a thematic break")
            return
        }

        guard case .codeBlock(let language, let code) = document.blocks[4].content else {
            Issue.record("Expected a code block")
            return
        }
        #expect(language == "swift")
        #expect(code == "let answer = 42\n")
    }

    @Test func parsesTaskListsOrderedListsAndNesting() throws {
        let source = """
            - [x] Parsed
            - [ ] Rendered
              1. Text
              2. Images
            """

        let document = ChatMarkdownParser.parse(source)
        guard case .unorderedList(let items) = document.blocks.first?.content else {
            Issue.record("Expected an unordered list")
            return
        }

        #expect(items.count == 2)
        #expect(items[0].checkbox == true)
        #expect(items[0].blocks.first?.plainText == "Parsed")
        #expect(items[1].checkbox == false)
        #expect(items[1].blocks.first?.plainText == "Rendered")
        guard case .orderedList(let nested)? = items[1].blocks.last?.content else {
            Issue.record("Expected a nested ordered list")
            return
        }
        #expect(nested.map(\.ordinal) == [1, 2])
        #expect(nested.map { $0.blocks.first?.plainText } == ["Text", "Images"])
    }

    @Test func parsesGitHubTableAlignmentAndImages() throws {
        let source = """
            | Left | Center | Right |
            | :--- | :----: | ----: |
            | one | two | three |

            [![Diagram](https://example.com/diagram.png)](https://example.com/full)
            """

        let document = ChatMarkdownParser.parse(source)
        guard case .table(let table) = document.blocks[0].content else {
            Issue.record("Expected a table")
            return
        }
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.header.map(\.plainText) == ["Left", "Center", "Right"])
        #expect(table.rows.first?.map(\.plainText) == ["one", "two", "three"])

        guard case .paragraph(let imageParagraph) = document.blocks[1].content,
            case .image(let image)? = imageParagraph.segments.first
        else {
            Issue.record("Expected a linked image")
            return
        }
        #expect(image.altText == "Diagram")
        #expect(image.sourceURL == URL(string: "https://example.com/diagram.png"))
        #expect(image.destinationURL == URL(string: "https://example.com/full"))
    }

    @Test func parsesMermaidFenceAsDiagramInsteadOfCode() throws {
        let document = ChatMarkdownParser.parse(
            """
            ```Mermaid
            flowchart LR
                Request --> Response
            ```
            """
        )

        guard case .mermaid(let code) = document.blocks.first?.content else {
            Issue.record("Expected a Mermaid diagram")
            return
        }
        #expect(code == "flowchart LR\n    Request --> Response\n")
    }

    @Test func preservesStreamingCodeAndDetectsBareLinks() throws {
        let source = """
            Follow https://example.com/docs while this streams.

            ```json
            {"ready": true}
            """

        let document = ChatMarkdownParser.parse(source)
        guard case .paragraph(let paragraph) = document.blocks[0].content else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(paragraph.links == [URL(string: "https://example.com/docs")!])
        guard case .codeBlock(let language, let code) = document.blocks[1].content else {
            Issue.record("Expected an unfinished fence to remain a code block")
            return
        }
        #expect(language == "json")
        #expect(code == "{\"ready\": true}\n")
    }

    @Test func removesUnsafeScriptLinks() throws {
        let document = ChatMarkdownParser.parse("[Do not run](javascript:alert(1))")
        guard case .paragraph(let paragraph) = document.blocks.first?.content else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(paragraph.links.isEmpty)
        #expect(paragraph.plainText == "Do not run")
    }

    @Test func tokenizesCodeWithoutChangingItsText() throws {
        let source = "let value = \"hello\" // note\nreturn value + 42"
        let tokens = ChatCodeTokenizer.tokenize(source, language: "swift")

        #expect(tokens.map(\.text).joined() == source)
        #expect(tokens.contains(ChatCodeToken(kind: .keyword, text: "let")))
        #expect(tokens.contains(ChatCodeToken(kind: .string, text: "\"hello\"")))
        #expect(tokens.contains(ChatCodeToken(kind: .comment, text: "// note")))
        #expect(tokens.contains(ChatCodeToken(kind: .number, text: "42")))
    }

    @Test func resolvesProjectFileLinksAndRejectsEscapes() throws {
        let roots = [
            "/srv/worktrees/feature/atlas-app",
            "/srv/projects/atlas-app",
        ]

        #expect(
            ChatFileLink.resolve(
                URL(string: "/srv/worktrees/feature/atlas-app/Sources/AppModel.swift:1055")!,
                projectRoots: roots,
                projectName: "atlas-app"
            ) == ChatFileLink(path: "Sources/AppModel.swift", line: 1055, column: nil)
        )
        #expect(
            ChatFileLink.resolve(
                URL(string: "atlas-app/README.md#L12C4")!,
                projectRoots: roots,
                projectName: "atlas-app"
            ) == ChatFileLink(path: "README.md", line: 12, column: 4)
        )
        #expect(
            ChatFileLink.resolve(
                URL(string: "../outside.txt")!,
                projectRoots: roots,
                projectName: "sloplink"
            ) == nil
        )
        #expect(
            ChatFileLink.resolve(
                URL(string: "https://example.com/readme")!,
                projectRoots: roots,
                projectName: "sloplink"
            ) == nil
        )
    }

    @Test @MainActor
    func streamingMarkdownCoalescesIntermediateSourcesAndFlushesTheFinalSource() async {
        let presentation = StreamingMarkdownPresentationModel(
            source: "Starting",
            isStreaming: true,
            frameInterval: .milliseconds(40)
        )

        presentation.update(source: "Starting **one**", isStreaming: true)
        presentation.update(source: "Starting **one two**", isStreaming: true)
        presentation.update(source: "Starting **one two three**", isStreaming: true)

        #expect(presentation.presentedSource == "Starting")
        let deadline = Date().addingTimeInterval(1)
        while presentation.presentedSource != "Starting **one two three**", Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(presentation.presentedSource == "Starting **one two three**")

        let finalSource = "Final **exact** response."
        presentation.update(source: finalSource, isStreaming: false)
        #expect(presentation.presentedSource == finalSource)
        #expect(presentation.document.blocks.first?.plainText == "Final exact response.")
    }

    @Test
    func streamingMarkdownRevealPolicyProgressesAdaptivelyWithoutSplittingCharacters() {
        let policy = StreamingMarkdownRevealPolicy(
            minimumStep: 2,
            catchUpDivisor: 3,
            maximumStep: 4
        )
        let latest = "Ready abcdefghij🌍"

        let first = policy.nextSource(from: "Ready ", toward: latest)
        #expect(first == "Ready abcd")
        #expect(latest.hasPrefix(first))

        let second = policy.nextSource(from: first, toward: latest)
        #expect(second == "Ready abcdefg")
        #expect(latest.hasPrefix(second))

        var revealed = second
        while revealed != latest {
            let next = policy.nextSource(from: revealed, toward: latest)
            #expect(next.count > revealed.count)
            #expect(latest.hasPrefix(next))
            revealed = next
        }
        #expect(revealed.last == "🌍")
    }

    @Test
    func streamingMarkdownRevealPolicySnapsSafelyToRevisedContent() {
        let policy = StreamingMarkdownRevealPolicy.smooth
        #expect(
            policy.nextSource(
                from: "The original response",
                toward: "A revised response"
            ) == "A revised response"
        )
    }

    @Test @MainActor
    func streamingMarkdownProgressivelyRevealsBurstyUpdatesAndHonorsReduceMotion() async {
        let presentation = StreamingMarkdownPresentationModel(
            source: "Start ",
            isStreaming: true,
            frameInterval: .milliseconds(10),
            revealPolicy: StreamingMarkdownRevealPolicy(
                minimumStep: 2,
                catchUpDivisor: 3,
                maximumStep: 4
            )
        )
        let burst = "Start abcdefghijklmnopqrstuvwxyz"

        presentation.update(source: burst, isStreaming: true)
        let firstDeadline = Date().addingTimeInterval(1)
        while presentation.presentedSource == "Start ", Date() < firstDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(presentation.presentedSource != "Start ")
        #expect(presentation.presentedSource != burst)
        #expect(burst.hasPrefix(presentation.presentedSource))

        let finalDeadline = Date().addingTimeInterval(1)
        while presentation.presentedSource != burst, Date() < finalDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(presentation.presentedSource == burst)

        let reducedMotionSource = "\(burst) immediately"
        presentation.update(
            source: reducedMotionSource,
            isStreaming: true,
            smoothsStreaming: false
        )
        #expect(presentation.presentedSource == reducedMotionSource)
    }

    @Test func conversationProjectionUpdatesStreamingContentWithoutResortingHistory() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let first = timelineItem(id: "first", body: "A", createdAt: start)
        let second = timelineItem(id: "second", body: "B", createdAt: start.addingTimeInterval(20))
        let approval = ApprovalRequest(
            id: "permission",
            taskID: "thread",
            kind: .command,
            title: "Approve",
            detail: "Run the command",
            command: nil,
            workingDirectory: nil,
            createdAt: start.addingTimeInterval(10),
            expiresAt: nil
        )
        var projection = ConversationProjection(items: [first, second], approvals: [approval])
        #expect(
            projection.entryIDs == [
                "timeline-first",
                "approval-permission",
                "timeline-second",
            ])

        var streamed = first
        streamed.body = "A streamed exactly"
        streamed.state = .streaming
        #expect(
            projection.update(items: [streamed, second], approvals: [approval]) == .incremental
        )
        let updatedEntry = try #require(
            projection.entries.first { $0.id == "timeline-first" }
        )
        guard case .timeline(let updatedItem) = updatedEntry else {
            Issue.record("Expected the timeline projection")
            return
        }
        #expect(updatedItem.body == "A streamed exactly")
        #expect(
            projection.entryIDs == [
                "timeline-first",
                "approval-permission",
                "timeline-second",
            ])

        let inserted = timelineItem(
            id: "inserted",
            body: "Between",
            createdAt: start.addingTimeInterval(5)
        )
        #expect(
            projection.update(
                items: [streamed, second, inserted],
                approvals: [approval]
            ) == .incremental
        )
        #expect(
            projection.entryIDs == [
                "timeline-first",
                "timeline-inserted",
                "approval-permission",
                "timeline-second",
            ])

        #expect(
            projection.update(items: [second, inserted], approvals: [approval]) == .rebuilt
        )
        #expect(
            projection.entryIDs == [
                "timeline-inserted",
                "approval-permission",
                "timeline-second",
            ])
    }

    @Test func conversationProjectionInterleavesStructuredUserInputByCreationTime() throws {
        let start = Date(timeIntervalSince1970: 2_000)
        let first = timelineItem(id: "first", body: "A", createdAt: start)
        let second = timelineItem(
            id: "second",
            body: "B",
            createdAt: start.addingTimeInterval(20)
        )
        let request = UserInputRequest(
            id: "request",
            taskID: "thread",
            createdAt: start.addingTimeInterval(10),
            questions: [
                UserInputQuestion(
                    id: "choice",
                    header: "Choice",
                    question: "Which direction?",
                    options: [
                        UserInputOption(
                            label: "Native",
                            description: "Keep the iPad interface"
                        ),
                        UserInputOption(
                            label: "Web",
                            description: "Include the web interface"
                        ),
                    ],
                    multiSelect: true
                )
            ]
        )
        var projection = ConversationProjection(
            items: [first, second],
            approvals: [],
            userInputRequests: [request]
        )

        #expect(
            projection.entryIDs == [
                "timeline-first",
                "user-input-request",
                "timeline-second",
            ])
        #expect(
            request.normalizedAnswers(from: [
                "choice": .selections(["Web", "Native"])
            ]) == [
                "choice": .selections(["Native", "Web"])
            ])
        #expect(
            request.normalizedAnswers(from: [
                "choice": .text("  Something else  ")
            ]) == [
                "choice": .text("Something else")
            ])
        #expect(request.normalizedAnswers(from: ["choice": .selections([])]) == nil)

        #expect(
            projection.update(
                items: [first, second],
                approvals: [],
                userInputRequests: []
            ) == .rebuilt)
        #expect(projection.entryIDs == ["timeline-first", "timeline-second"])
    }

    @MainActor
    @Test func workingIndicatorFormatsShortAndLongTurnDurations() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(
            WorkingTimelineIndicator.duration(
                from: start,
                to: start.addingTimeInterval(9)
            ) == "9s"
        )
        #expect(
            WorkingTimelineIndicator.duration(
                from: start,
                to: start.addingTimeInterval(125)
            ) == "2m 5s"
        )
        #expect(
            WorkingTimelineIndicator.duration(
                from: start,
                to: start.addingTimeInterval(7_440)
            ) == "2h 4m"
        )
        #expect(
            WorkingTimelineIndicator.duration(
                from: start,
                to: start.addingTimeInterval(-1)
            ) == "0s"
        )
    }

    @Test func implementedPlanDispositionSuppressesActionPrompt() {
        let base = TimelineItem(
            id: "plan-1",
            taskID: "thread",
            sequence: 1,
            kind: .plan,
            body: "1. Ship it",
            createdAt: Date(timeIntervalSince1970: 3_000),
            state: .succeeded,
            metadata: [:]
        )
        var implemented = base
        implemented.metadata["implemented_at"] = "2026-07-30T18:00:00Z"
        var historical = base
        historical.metadata["actionable"] = "false"
        var updating = base
        updating.state = .streaming

        #expect(ChatPlanDisposition(plan: implemented) == .implemented)
        #expect(!ChatPlanDisposition(plan: implemented).presentsActions)
        #expect(ChatPlanDisposition(plan: historical) == .historical)
        #expect(!ChatPlanDisposition(plan: historical).presentsActions)
        #expect(ChatPlanDisposition(plan: updating) == .updating)
        #expect(ChatPlanDisposition(plan: base) == .ready)
        #expect(ChatPlanDisposition(plan: base).presentsActions)
    }

    @Test func inspectorSourcesDecodeStockT3ToolData() throws {
        let webItem = TimelineItem(
            id: "web-search",
            taskID: "thread",
            sequence: 1,
            kind: .webSearch,
            body: "Searched the web",
            createdAt: Date(timeIntervalSince1970: 3_000),
            state: .succeeded,
            metadata: [
                "item_type": "web_search",
                "data": #"{"kind":"search","rawInput":{"query":"T3 plan actions"}}"#,
            ]
        )
        let webSource = try #require(InspectorSource(item: webItem))
        #expect(webSource.title == "T3 plan actions")
        #expect(webSource.systemImage == "magnifyingglass")

        let mcpItem = TimelineItem(
            id: "mcp-tool",
            taskID: "thread",
            sequence: 2,
            kind: .mcpToolCall,
            body: "Used repository search",
            createdAt: Date(timeIntervalSince1970: 3_001),
            state: .succeeded,
            metadata: [
                "item_type": "mcp_tool_call",
                "data": #"{"item":{"server":"repository","tool":"search","arguments":{"query":"native iPad"}}}"#,
            ]
        )
        let mcpSource = try #require(InspectorSource(item: mcpItem))
        #expect(mcpSource.title == "search")
        #expect(mcpSource.subtitle == "repository")
        #expect(mcpSource.systemImage == "shippingbox")
    }

    @Test func composerReturnDetectorRecognizesOnlyOneInsertedNewline() {
        #expect(
            ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello",
                to: "Hello\n"
            ))
        #expect(
            ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello world",
                to: "Hello\n world"
            ))
        #expect(
            ComposerReturnInsertionDetector.containsSingleNewline(
                from: "👨‍👩‍👧‍👦 response",
                to: "👨‍👩‍👧‍👦\n response"
            ))
        #expect(
            ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Windows",
                to: "Windows\r\n"
            ))

        #expect(
            !ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello",
                to: "Hello\nworld"
            ))
        #expect(
            !ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello",
                to: "Hello\n\n"
            ))
        #expect(
            !ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello",
                to: "Hell\n"
            ))
        #expect(
            !ComposerReturnInsertionDetector.containsSingleNewline(
                from: "Hello",
                to: "Hello"
            ))
    }

    private func timelineItem(id: String, body: String, createdAt: Date) -> TimelineItem {
        TimelineItem(
            id: id,
            taskID: "thread",
            sequence: Int(createdAt.timeIntervalSince1970),
            kind: .assistantMessage,
            body: body,
            createdAt: createdAt,
            state: .succeeded,
            metadata: [:]
        )
    }
}

extension ChatMarkdownInline {
    fileprivate var links: [URL] {
        segments.flatMap { segment -> [URL] in
            guard case .text(let value) = segment else { return [] }
            return value.runs.compactMap(\.link)
        }
    }
}

extension ChatMarkdownBlock {
    fileprivate var plainText: String? {
        guard case .paragraph(let content) = self.content else { return nil }
        return content.plainText
    }
}
