import Foundation
import Testing

@testable import SlopLink

struct T3SessionClientTests {
    @Test func liveProviderCatalogSuppliesHarnessesModelsAndCapabilities() async throws {
        let rpc = T3RPCStub(responses: [
            "server.getConfig": Self.liveClaudeServerConfig()
        ])
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let harnesses = try T3WorkspaceAdapter.decodeCodingHarnesses(
            await client.perform(.listHarnesses)
        )
        let claude = try #require(harnesses.first)
        #expect(claude.instanceID == "claude-main")
        #expect(claude.driver == .claudeAgent)
        #expect(claude.displayName == "Claude Team")
        #expect(claude.configuration["binaryPath"] == "/opt/t3/claude")
        #expect(claude.environment.first?.valueRedacted == true)
        #expect(claude.isExplicitlyConfigured)

        let models = try T3WorkspaceAdapter.decodeModelOptions(
            await client.perform(.listModels(projectID: "project-1"))
        )
        let model = try #require(models.first)
        #expect(models.map(\.model) == ["claude-sonnet-new"])
        #expect(model.providerInstanceID == "claude-main")
        #expect(model.providerDriver == .claudeAgent)
        #expect(model.providerDisplayName == "Claude Team")
        #expect(model.supportedReasoningEfforts.isEmpty)
        #expect(model.optionDescriptors?.map(\.id) == ["effort", "thinking", "fastMode"])
        let effort = try #require(model.optionDescriptors?.first { $0.id == "effort" })
        #expect(effort.options?.last?.id == "ultrathink")
        #expect(effort.currentValue == .string("ultrathink"))
        let thinking = try #require(model.optionDescriptors?.first { $0.id == "thinking" })
        #expect(thinking.currentValue == .boolean(true))
        await client.disconnect()
    }

    @Test func everySupportedHarnessKeepsItsModelsAndOptionsProviderScoped() throws {
        let providers = [
            Self.serverProvider(
                instanceID: "codex-main",
                driver: "codex",
                model: "gpt-5.6-sol",
                descriptors: [
                    Self.selectDescriptor(
                        id: "reasoningEffort",
                        values: ["low", "high"],
                        current: "high"
                    )
                ]
            ),
            Self.serverProvider(
                instanceID: "claude-main",
                driver: "claudeAgent",
                model: "claude-sonnet",
                descriptors: [
                    Self.selectDescriptor(
                        id: "effort",
                        values: ["low", "ultrathink"],
                        current: "ultrathink"
                    ),
                    Self.booleanDescriptor(id: "thinking", current: true),
                ]
            ),
            Self.serverProvider(
                instanceID: "cursor-main",
                driver: "cursor",
                model: "cursor-auto",
                descriptors: [
                    Self.selectDescriptor(
                        id: "reasoning",
                        values: ["low", "high"],
                        current: "high"
                    ),
                    Self.booleanDescriptor(id: "thinking", current: true),
                ]
            ),
            Self.serverProvider(
                instanceID: "grok-main",
                driver: "grok",
                model: "grok-code-fast-1",
                descriptors: []
            ),
            Self.serverProvider(
                instanceID: "opencode-main",
                driver: "opencode",
                model: "opencode-auto",
                descriptors: []
            ),
        ]

        let models = try T3WorkspaceAdapter.decodeModelOptions(
            T3ModelAdapter.models(providers)
        )

        #expect(
            models.map(\.providerInstanceID) == [
                "codex-main", "claude-main", "cursor-main", "grok-main", "opencode-main",
            ])
        #expect(
            models.map(\.model) == [
                "gpt-5.6-sol", "claude-sonnet", "cursor-auto", "grok-code-fast-1", "opencode-auto",
            ])
        #expect(models[0].supportedReasoningEfforts == [.low, .high])
        #expect(models[1].supportedReasoningEfforts.isEmpty)
        #expect(models[1].optionDescriptors?.map(\.id) == ["effort", "thinking"])
        #expect(models[2].supportedReasoningEfforts.isEmpty)
        #expect(models[2].optionDescriptors?.map(\.id) == ["reasoning", "thinking"])
        #expect(models[3].optionDescriptors?.isEmpty == true)
        #expect(models[4].optionDescriptors?.isEmpty == true)
    }

    @Test func liveCatalogMarksOnlyTheProjectsExactHarnessModelAsDefault() throws {
        let claude = try Self.liveClaudeServerConfig().decode(T3ServerConfigCatalog.self)
        let grok = try Self.liveGrokServerConfig().decode(T3ServerConfigCatalog.self)
        let models = try T3WorkspaceAdapter.decodeModelOptions(
            T3ModelAdapter.models(
                grok.providers + claude.providers,
                defaultSelection: T3ModelSelection(
                    instanceId: "claude-main",
                    model: "claude-sonnet-new",
                    options: nil
                )
            )
        )

        #expect(models.filter(\.isDefault).map(\.id) == ["claude-main|claude-sonnet-new"])
    }

    @Test func listModelsFallsBackToPersistedSelectionsWhenConfigIsUnavailable() async throws {
        let rpc = T3RPCStub(responses: [:])
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let models = try T3WorkspaceAdapter.decodeModelOptions(
            await client.perform(.listModels(projectID: "project-1"))
        )
        #expect(models.map(\.model) == ["gpt-5.6"])
        #expect(models.first?.displayName == "gpt-5.6")
        #expect(models.first?.providerInstanceID == "codex-main")
        await client.disconnect()
    }

    @Test func taskProjectionCarriesCanonicalProviderOptions() throws {
        let shell = try JSONDecoder().decode(
            T3ShellSnapshot.self,
            from: Data(Self.shellJSON().utf8)
        )
        var thread = try #require(shell.threads.first)
        thread.modelSelection?.options = .array([
            .object(["id": .string("effort"), "value": .string("high")]),
            .object(["id": .string("fastMode"), "value": .bool(true)]),
        ])

        let task = try T3WorkspaceAdapter.decodeTask(
            T3ModelAdapter.task(thread, project: shell.projects.first)
        )
        #expect(
            task.providerOptions == [
                "effort": .string("high"),
                "fastMode": .boolean(true),
            ])
    }

    @Test func selectedThreadUsesTheLiveT3StreamInsteadOfWaitingForAPoll() async throws {
        let rpc = T3RPCStub(responses: [
            "server.getConfig": Self.liveClaudeServerConfig()
        ])
        let stub = T3HTTPStub { request, _ in
            if request.url?.path.contains("/threads/") == true {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.listHarnesses)

        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        let subscription = try #require(
            await rpc.firstSubscription(tag: "orchestration.subscribeThread")
        )
        #expect(subscription.payload["threadId"]?.stringValue == "thread-1")

        let updatedJSON = Self.threadJSON()
            .replacingOccurrences(of: #""snapshotSequence":20"#, with: #""snapshotSequence":21"#)
            .replacingOccurrences(of: "Existing thread", with: "Cursor reasoning live")
        let updated = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(updatedJSON.utf8)
        )
        await rpc.emit(
            subscriptionID: subscription.id,
            value: .object([
                "kind": .string("snapshot"),
                "snapshot": updated,
            ])
        )

        let task = try T3WorkspaceAdapter.decodeTask(
            await client.perform(.loadTask(taskID: "thread-1"))
        )
        #expect(task.title == "Cursor reasoning live")

        let detailRequestsBeforeEvent = stub.requests().filter {
            $0.url?.path.contains("/threads/") == true
        }.count
        await rpc.emit(
            subscriptionID: subscription.id,
            value: .object([
                "kind": .string("event"),
                "event": .object([
                    "sequence": .number(22),
                    "eventId": .string("event-22"),
                    "aggregateKind": .string("thread"),
                    "aggregateId": .string("thread-1"),
                    "occurredAt": .string("2026-07-30T18:05:01Z"),
                    "type": .string("thread.message-sent"),
                    "payload": .object([
                        "threadId": .string("thread-1"),
                        "messageId": .string("message-2"),
                        "role": .string("assistant"),
                        "text": .string(" Streaming."),
                        "turnId": .string("turn-1"),
                        "streaming": .bool(true),
                        "createdAt": .string("2026-07-30T18:01:01Z"),
                        "updatedAt": .string("2026-07-30T18:05:01Z"),
                    ]),
                ]),
            ])
        )
        let detailRequestsAfterEvent = stub.requests().filter {
            $0.url?.path.contains("/threads/") == true
        }.count
        #expect(detailRequestsAfterEvent == detailRequestsBeforeEvent)
        await client.disconnect()
    }

    @Test func newThreadCanUseALiveHarnessModelNeverSeenInHistory() async throws {
        let rpc = T3RPCStub(responses: [
            "server.getConfig": Self.liveClaudeServerConfig()
        ])
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(30 + requestIndex)}"#
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .createTask(
                projectID: "project-1",
                prompt: "Start with Claude",
                model: "claude-sonnet-new",
                reasoningEffort: .high,
                serviceTier: "priority",
                sandboxMode: .workspaceWrite,
                approvalPolicy: .onRequest,
                baseBranch: nil,
                createWorktree: false,
                attachments: [],
                providerInstanceID: "claude-main",
                providerOptions: [
                    "effort": .string("xhigh"),
                    "fastMode": .boolean(true),
                ]
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .compactMap(\.httpBody)
            .map { try JSONDecoder().decode(JSONValue.self, from: $0) }
        let create = try #require(
            commands.first { $0["type"]?.stringValue == "thread.create" }
        )
        let selection = try #require(create["modelSelection"])
        #expect(selection["instanceId"]?.stringValue == "claude-main")
        #expect(selection["model"]?.stringValue == "claude-sonnet-new")
        guard case .array(let options)? = selection["options"] else {
            Issue.record("Expected canonical provider options")
            return
        }
        #expect(options.first { $0["id"]?.stringValue == "effort" }?["value"] == .string("xhigh"))
        #expect(options.first { $0["id"]?.stringValue == "fastMode" }?["value"] == .bool(true))
        #expect(options.first { $0["id"]?.stringValue == "reasoningEffort" } == nil)
        #expect(options.first { $0["id"]?.stringValue == "serviceTier" } == nil)
        await client.disconnect()
    }

    @Test func existingHarnessThatRequiresANewThreadRejectsModelChanges() async throws {
        let rpc = T3RPCStub(responses: [
            "server.getConfig": Self.liveGrokServerConfig()
        ])
        let grokShell = Self.shellJSON()
            .replacingOccurrences(of: "codex-main", with: "grok")
            .replacingOccurrences(of: "gpt-5.6", with: "grok-old")
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: grokShell)
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(
                .sendMessage(
                    taskID: "thread-1",
                    text: "Switch models",
                    model: "grok-build",
                    reasoningEffort: nil,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
            Issue.record("Expected Grok model changes to require a new thread")
        } catch let error as T3SessionError {
            guard case .protocolFailure(let message) = error else {
                Issue.record("Expected a protocol failure")
                return
            }
            #expect(message.contains("requires a new task"))
        }
        #expect(stub.requests().allSatisfy { $0.httpMethod != "POST" })
        await client.disconnect()
    }

    @Test func settingsAdapterPromotesLegacyDefaultsAndPreservesOpaqueEntries() throws {
        let opaqueInstance: JSONValue = .object([
            "driver": .string("futureDriver"),
            "enabled": .bool(true),
            "config": .object(["opaque": .string("keep-me")]),
        ])
        let current: JSONValue = .object([
            "providers": .object([
                "codex": .object([
                    "enabled": .bool(true),
                    "binaryPath": .string("/legacy/codex"),
                    "homePath": .string("/legacy/home"),
                    "shadowHomePath": .string(""),
                    "launchArgs": .string("--legacy"),
                    "customModels": .array([]),
                ])
            ]),
            "providerInstances": .object(["future-main": opaqueInstance]),
            "futureTopLevel": .object(["retained": .bool(true)]),
        ])
        let semanticPatch: JSONValue = .object([
            "provider_instance_id": .string("codex"),
            "changes": .object([
                "display_name": .string("Codex Team"),
                "configuration": .object([
                    "binaryPath": .string("/opt/t3/codex"),
                    "shadowHomePath": .null,
                ]),
            ]),
        ])

        let patch = try T3SettingsAdapter.prepareUpdatePatch(
            currentSettings: current,
            requestedPatch: semanticPatch
        )
        #expect(patch["providerInstances"]?["future-main"] == opaqueInstance)
        #expect(
            patch["providerInstances"]?["codex"]?["config"]?["homePath"]?.stringValue
                == "/legacy/home"
        )
        #expect(
            patch["providerInstances"]?["codex"]?["config"]?["binaryPath"]?.stringValue
                == "/opt/t3/codex"
        )
        #expect(patch["providerInstances"]?["codex"]?["config"]?["shadowHomePath"] == nil)
        #expect(patch["providers"]?["codex"]?["binaryPath"]?.stringValue == "codex")
        #expect(patch["futureTopLevel"] == nil)
    }

    @Test func settingsAdapterClearsOptionalPresentationFieldsByOmission() throws {
        let current: JSONValue = .object([
            "providerInstances": .object([
                "claude-main": .object([
                    "driver": .string("claudeAgent"),
                    "enabled": .bool(true),
                    "displayName": .string("Claude Team"),
                    "accentColor": .string("#D97757"),
                ])
            ])
        ])
        let patch = try T3SettingsAdapter.prepareUpdatePatch(
            currentSettings: current,
            requestedPatch: .object([
                "provider_instance_id": .string("claude-main"),
                "changes": .object([
                    "display_name": .null,
                    "accent_color": .null,
                ]),
            ])
        )

        #expect(patch["providerInstances"]?["claude-main"]?["displayName"] == nil)
        #expect(patch["providerInstances"]?["claude-main"]?["accentColor"] == nil)
    }

    @Test func harnessSettingsWritePreservesRedactedSecretsAndRefreshesCatalog() async throws {
        let secretVariable: JSONValue = .object([
            "name": .string("ANTHROPIC_API_KEY"),
            "value": .string(""),
            "sensitive": .bool(true),
            "valueRedacted": .bool(true),
            "futureMetadata": .string("keep"),
        ])
        let currentSettings: JSONValue = .object([
            "providers": .object([:]),
            "providerInstances": .object([
                "claude-main": .object([
                    "driver": .string("claudeAgent"),
                    "enabled": .bool(true),
                    "environment": .array([secretVariable]),
                    "config": .object([
                        "binaryPath": .string("claude"),
                        "futureOption": .bool(true),
                    ]),
                ]),
                "future-main": .object([
                    "driver": .string("futureDriver"),
                    "config": .object(["opaque": .number(42)]),
                ]),
            ]),
        ])
        let rpc = T3RPCStub(responses: [
            "server.getSettings": currentSettings,
            "server.updateSettings": currentSettings,
            "server.refreshProviders": .object(["providers": .array([])]),
            "server.getConfig": Self.liveClaudeServerConfig(),
        ])
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .updateHarnessSettings(
                patch: .object([
                    "provider_instance_id": .string("claude-main"),
                    "changes": .object([
                        "display_name": .string("Claude Team"),
                        "environment": .array([
                            .object([
                                "name": .string("ANTHROPIC_API_KEY"),
                                "value": .string(""),
                                "sensitive": .bool(true),
                            ])
                        ]),
                        "configuration": .object([
                            "binaryPath": .string("/opt/t3/claude")
                        ]),
                    ]),
                ])))

        let calls = await rpc.calls()
        #expect(
            calls.map(\.tag) == [
                "server.getSettings",
                "server.updateSettings",
                "server.refreshProviders",
                "server.getSettings",
                "server.getConfig",
            ])
        let update = try #require(calls.first { $0.tag == "server.updateSettings" })
        let instances = try #require(update.payload["patch"]?["providerInstances"])
        #expect(instances["future-main"]?["config"]?["opaque"] == .number(42))
        #expect(instances["claude-main"]?["config"]?["futureOption"] == .bool(true))
        guard case .array(let environment)? = instances["claude-main"]?["environment"],
            let variable = environment.first
        else {
            Issue.record("Expected the preserved environment variable")
            return
        }
        #expect(variable["valueRedacted"] == .bool(true))
        #expect(variable["futureMetadata"] == .string("keep"))
        await client.disconnect()
    }

    @Test func bridgesT3GitAndFilesWithoutInjectingRepositoryReviewIntoChat() async throws {
        let rpc = T3RPCStub(responses: [
            "vcs.refreshStatus": .object([
                "isRepo": .bool(true),
                "refName": .string("feature/native"),
            ]),
            "vcs.listRefs": .object([
                "refs": .array([
                    .object([
                        "name": .string("main"),
                        "current": .bool(false),
                        "isDefault": .bool(true),
                        "worktreePath": .null,
                    ]),
                    .object([
                        "name": .string("feature/native"),
                        "current": .bool(true),
                        "isDefault": .bool(false),
                        "worktreePath": .null,
                    ]),
                ]),
                "isRepo": .bool(true),
                "hasPrimaryRemote": .bool(true),
                "nextCursor": .null,
                "totalCount": .number(2),
            ]),
            "projects.listEntries": .object([
                "entries": .array([
                    .object(["path": .string("README.md"), "kind": .string("file")]),
                    .object(["path": .string("Sources"), "kind": .string("directory")]),
                    .object(["path": .string("Sources/App.swift"), "kind": .string("file")]),
                    .object(["path": .string("Sources/Support"), "kind": .string("directory")]),
                    .object(["path": .string("Sources/Support/Log.swift"), "kind": .string("file")]),
                ]),
                "truncated": .bool(false),
            ]),
            "projects.readFile": .object([
                "relativePath": .string("Sources/App.swift"),
                "contents": .string("print(\"T3\")\n"),
                "byteLength": .number(12),
                "truncated": .bool(false),
            ]),
            "review.getDiffPreview": .object([
                "cwd": .string("/workspace/t3"),
                "generatedAt": .string("2026-07-31T12:00:00Z"),
                "sources": .array([
                    .object([
                        "id": .string("working-tree"),
                        "kind": .string("working-tree"),
                        "title": .string("Dirty worktree"),
                        "baseRef": .string("HEAD"),
                        "headRef": .null,
                        "diff": .string(
                            "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-old\n+new\n"
                        ),
                        "diffHash": .string("review-hash"),
                        "truncated": .bool(false),
                    ]),
                    .object([
                        "id": .string("branch-range"),
                        "kind": .string("branch-range"),
                        "title": .string("Against main"),
                        "baseRef": .string("main"),
                        "headRef": .string("feature/native"),
                        "diff": .string(
                            "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -4 +4 @@\n-base\n+branch\n"
                        ),
                        "diffHash": .string("branch-hash"),
                        "truncated": .bool(false),
                    ]),
                ]),
            ]),
        ])
        let stub = T3HTTPStub { request, _ in
            if request.url?.path.contains("/threads/") == true {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let git = try T3WorkspaceAdapter.decodeProjectGitContext(
            await client.perform(.listGitBranches(projectID: "project-1")),
            projectID: "project-1"
        )
        #expect(git.currentBranch == "feature/native")
        #expect(git.branches == ["feature/native", "main"])
        #expect(git.supportsWorktrees)

        let files = try T3WorkspaceAdapter.decodeFiles(
            await client.perform(.listFiles(projectID: "project-1", path: "Sources"))
        )
        #expect(files.map(\.path) == ["Sources/Support", "Sources/App.swift"])
        #expect(files.map(\.kind) == [.directory, .file])
        let document = try T3WorkspaceAdapter.decodeFileContent(
            await client.perform(
                .readFile(
                    projectID: "project-1",
                    path: "Sources/App.swift",
                    maxBytes: 2_097_152
                ))
        )
        #expect(document.text == "print(\"T3\")\n")
        #expect(document.contentHash.count == 64)
        #expect(!document.isTruncated)

        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            await client.perform(.listTimeline(taskID: "thread-1"))
        )
        #expect(!timeline.contains(where: { $0.kind == .fileChange }))
        #expect(await rpc.calls().allSatisfy { $0.tag != "review.getDiffPreview" })
        await client.disconnect()
    }

    @Test func fileReadHonorsTheRequestedByteLimitWithoutSplittingUTF8() async throws {
        let rpc = T3RPCStub(responses: [
            "projects.readFile": .object([
                "relativePath": .string("emoji.txt"),
                "contents": .string("A😀BC"),
                "byteLength": .number(7),
                "truncated": .bool(false),
            ])
        ])
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let document = try T3WorkspaceAdapter.decodeFileContent(
            await client.perform(
                .readFile(
                    projectID: "project-1",
                    path: "emoji.txt",
                    maxBytes: 3
                ))
        )
        #expect(document.text == "A")
        #expect(document.byteCount == 7)
        #expect(document.isTruncated)
        await client.disconnect()
    }

    @Test func reviewCommandsReadAuthoritativeT3CheckpointDiffs() async throws {
        let rpc = T3RPCStub(responses: [
            "orchestration.getFullThreadDiff": .object([
                "threadId": .string("thread-1"),
                "fromTurnCount": .number(0),
                "toTurnCount": .number(1),
                "diff": .string("diff --git a/App.swift b/App.swift\n+new\n"),
            ]),
            "orchestration.getTurnDiff": .object([
                "threadId": .string("thread-1"),
                "fromTurnCount": .number(0),
                "toTurnCount": .number(1),
                "diff": .string("diff --git a/App.swift b/App.swift\n+new\n"),
            ]),
        ])
        let checkpoint =
            #""checkpoints":[{"turnId":"turn-1","checkpointTurnCount":1,"checkpointRef":"refs/t3/thread-1/1","status":"ready","files":[{"path":"App.swift","kind":"modified","additions":1,"deletions":0}],"assistantMessageId":"message-2","completedAt":"2026-07-30T18:05:00Z"}],"#
        let threadJSON = Self.threadJSON().replacingOccurrences(
            of: #""activities":["#,
            with: checkpoint + #""activities":["#
        )
        let stub = T3HTTPStub { request, _ in
            if request.url?.path.contains("/threads/") == true {
                return Self.response(for: request, json: threadJSON)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let full = try await client.perform(.loadTaskDiff(taskID: "thread-1"))
        let turn = try await client.perform(
            .loadTurnDiff(
                taskID: "thread-1",
                checkpointTurnCount: 1
            ))

        #expect(full["diff"]?.stringValue?.contains("+new") == true)
        #expect(turn["diff"]?.stringValue?.contains("+new") == true)
        let calls = await rpc.calls()
        #expect(
            calls.contains {
                $0.tag == "orchestration.getFullThreadDiff"
                    && $0.payload["toTurnCount"]?.intValue == 1
            })
        #expect(
            calls.contains {
                $0.tag == "orchestration.getTurnDiff"
                    && $0.payload["fromTurnCount"]?.intValue == 0
                    && $0.payload["toTurnCount"]?.intValue == 1
            })
        #expect(calls.allSatisfy { $0.tag != "review.getDiffPreview" })
        await client.disconnect()
    }

    @Test func activeTaskPollingDoesNotPollRepositoryReviewForChat() async throws {
        let review = T3ReviewResponseState()
        let rpc = T3RPCStub(
            responses: [:],
            dynamicResponse: { tag, _ in
                tag == "review.getDiffPreview" ? review.response() : nil
            })
        let stub = T3HTTPStub { request, _ in
            if request.url?.path.contains("/threads/") == true {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        _ = try await client.perform(.listTimeline(taskID: "thread-1"))
        #expect(await rpc.calls().filter { $0.tag == "review.getDiffPreview" }.isEmpty)

        review.advance()
        await client.setApplicationActive(true)

        let reviewCalls = await rpc.calls().filter { $0.tag == "review.getDiffPreview" }
        #expect(reviewCalls.isEmpty)
        await client.disconnect()
    }

    @Test func bridgesThreadBoundTerminalHistoryOutputAndCommands() async throws {
        let rpc = T3RPCStub(
            responses: [
                "terminal.open": .object([
                    "threadId": .string("thread-1"),
                    "terminalId": .string("placeholder"),
                    "cwd": .string("/workspace/t3"),
                    "worktreePath": .null,
                    "status": .string("running"),
                    "pid": .number(123),
                    "history": .string("ready\n"),
                    "exitCode": .null,
                    "exitSignal": .null,
                    "label": .string("zsh"),
                    "updatedAt": .string("2026-07-31T12:00:00Z"),
                    "sequence": .number(4),
                ]),
                "terminal.write": .null,
                "terminal.resize": .null,
                "terminal.close": .null,
            ],
            dynamicResponse: { tag, payload in
                guard tag == "terminal.open",
                    let terminalID = payload["terminalId"]?.stringValue
                else { return nil }
                return .object([
                    "threadId": .string("thread-1"),
                    "terminalId": .string(terminalID),
                    "cwd": .string("/workspace/t3"),
                    "worktreePath": .null,
                    "status": .string("running"),
                    "pid": .number(123),
                    "history": .string("ready\n"),
                    "exitCode": .null,
                    "exitSignal": .null,
                    "label": .string("zsh"),
                    "updatedAt": .string("2026-07-31T12:00:00Z"),
                    "sequence": .number(4),
                ])
            })
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        let events = await client.eventStream()
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()

        let opened = try T3WorkspaceAdapter.decodeTerminal(
            await client.perform(
                .openTerminal(
                    projectID: "project-1",
                    taskID: "thread-1",
                    workingDirectory: "/workspace/t3"
                ))
        )
        #expect(opened.taskID == "thread-1")
        #expect(opened.workingDirectory == "/workspace/t3")

        let subscription = try #require(await rpc.firstSubscription())
        await rpc.emit(
            subscriptionID: subscription.id,
            value: .object([
                "type": .string("output"),
                "threadId": .string("thread-1"),
                "terminalId": .string(opened.id),
                "sequence": .number(5),
                "data": .string("live\n"),
            ])
        )
        var sawLiveOutput = false
        for _ in 0..<10 {
            guard let packet = await iterator.next() else { break }
            if case .terminalChunk(let chunk) = packet.event,
                chunk.text == "live\n"
            {
                sawLiveOutput = true
                break
            }
        }
        #expect(sawLiveOutput)

        _ = try await client.perform(.terminalInput(sessionID: opened.id, text: "pwd\r"))
        _ = try await client.perform(
            .resizeTerminal(
                sessionID: opened.id,
                rows: 40,
                columns: 120
            ))
        _ = try await client.perform(.closeTerminal(sessionID: opened.id))
        let calls = await rpc.calls()
        #expect(calls.map(\.tag).contains("terminal.write"))
        #expect(calls.map(\.tag).contains("terminal.resize"))
        let closeCalls = calls.filter { $0.tag == "terminal.close" }
        #expect(closeCalls.count == 1)
        #expect(closeCalls.first?.payload["deleteHistory"] == .bool(true))
        #expect(await rpc.cancelledSubscriptions() == [subscription.id])
        await client.disconnect()
    }

    @Test func draftTerminalThreadIDIsPromotedByTheFirstTurn() async throws {
        let rpc = T3RPCStub(
            responses: [:],
            dynamicResponse: { tag, payload in
                guard tag == "terminal.open",
                    let threadID = payload["threadId"]?.stringValue,
                    let terminalID = payload["terminalId"]?.stringValue
                else { return nil }
                return .object([
                    "threadId": .string(threadID),
                    "terminalId": .string(terminalID),
                    "cwd": .string("/workspace/t3"),
                    "worktreePath": .null,
                    "status": .string("running"),
                    "pid": .number(123),
                    "history": .string("ready\n"),
                    "exitCode": .null,
                    "exitSignal": .null,
                    "label": .string("zsh"),
                    "updatedAt": .string("2026-08-05T00:00:00Z"),
                    "sequence": .number(1),
                ])
            })
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let draftTerminal = try T3WorkspaceAdapter.decodeTerminal(
            await client.perform(
                .openTerminal(
                    projectID: "project-1",
                    taskID: nil,
                    workingDirectory: "/workspace/t3"
                ))
        )
        let draftThreadID = try #require(draftTerminal.taskID)
        #expect(draftThreadID != "thread-1")

        let created = try T3WorkspaceAdapter.decodeTask(
            await client.perform(Self.createTaskCommand())
        )
        #expect(created.id == draftThreadID)

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.create",
                "thread.turn.start",
            ])
        #expect(commands.allSatisfy { $0["threadId"]?.stringValue == draftThreadID })

        let nextDraftTerminal = try T3WorkspaceAdapter.decodeTerminal(
            await client.perform(
                .openTerminal(
                    projectID: "project-1",
                    taskID: nil,
                    workingDirectory: "/workspace/t3"
                ))
        )
        #expect(nextDraftTerminal.taskID != draftThreadID)
        await client.disconnect()
    }

    @Test func transientOfflineReconnectReattachesTheTrackedTerminal() async throws {
        let rpc = T3RPCStub(
            responses: [
                "terminal.open": .object([:]),
                "terminal.write": .null,
                "terminal.close": .null,
            ],
            dynamicResponse: { tag, payload in
                guard tag == "terminal.open",
                    let terminalID = payload["terminalId"]?.stringValue
                else { return nil }
                return .object([
                    "threadId": .string("thread-1"),
                    "terminalId": .string(terminalID),
                    "cwd": .string("/workspace/t3"),
                    "worktreePath": .null,
                    "status": .string("running"),
                    "pid": .number(123),
                    "history": .string("ready\n"),
                    "exitCode": .null,
                    "exitSignal": .null,
                    "label": .string("zsh"),
                    "updatedAt": .string("2026-07-31T12:00:00Z"),
                    "sequence": .number(4),
                ])
            })
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        let opened = try T3WorkspaceAdapter.decodeTerminal(
            await client.perform(
                .openTerminal(
                    projectID: "project-1",
                    taskID: "thread-1",
                    workingDirectory: "/workspace/t3"
                ))
        )
        let firstSubscription = try #require(await rpc.firstSubscription())
        let snapshot = try T3WorkspaceAdapter.decodeSnapshot(
            await client.perform(.snapshot),
            localProfileID: profile.id
        )
        #expect(snapshot.terminals.map(\.id) == [opened.id])

        await client.setNetworkAvailable(false)
        #expect(await client.phase == .offline)
        #expect(await rpc.firstSubscription() == nil)

        await client.setNetworkAvailable(true)
        #expect(await client.phase == .connected)
        let restoredSubscription = try #require(await rpc.firstSubscription())
        #expect(restoredSubscription.id != firstSubscription.id)
        #expect(restoredSubscription.tag == "terminal.attach")
        #expect(restoredSubscription.payload["terminalId"]?.stringValue == opened.id)
        #expect(restoredSubscription.payload["restartIfNotRunning"] == .bool(false))

        await rpc.fireRetiredTermination(
            subscriptionID: firstSubscription.id,
            error: .disconnected
        )
        _ = try await client.perform(
            .terminalInput(
                sessionID: opened.id,
                text: "pwd\r"
            ))
        #expect(await rpc.activeSubscriptionIDs() == [restoredSubscription.id])
        await client.disconnect()
        let closeCalls = await rpc.calls().filter { $0.tag == "terminal.close" }
        #expect(closeCalls.isEmpty)
    }

    @Test func networkPathObserverStopsPollingOfflineAndReconnectsOnline() async throws {
        let network = T3NetworkPathStub()
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            networkObserver: network
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        network.emit(false)
        for _ in 0..<100 {
            if await client.phase == .offline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .offline)

        network.emit(true)
        for _ in 0..<100 {
            if await client.phase == .connected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .connected)
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/shell"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func offlinePathWinsOverAnInFlightStartupFailure() async throws {
        let network = T3NetworkPathStub()
        let transport = T3OfflineStartupTransport(shellJSON: Self.shellJSON())
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil,
            networkObserver: network
        )

        let connection = Task {
            try await client.connect(
                to: profile,
                credential: Self.credential(for: profile)
            )
        }
        await transport.waitForFirstRequest()
        network.emit(false)
        for _ in 0..<100 {
            if await client.phase == .offline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .offline)

        await transport.failFirstRequest()
        try await connection.value
        #expect(await client.phase == .offline)

        network.emit(true)
        for _ in 0..<100 {
            if await client.phase == .connected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .connected)
        #expect(await transport.requestCount == 2)
        await client.disconnect()
    }

    @Test func rejectedBearerWinsOverGoingOfflineDuringStartup() async throws {
        let network = T3NetworkPathStub()
        let transport = T3OfflineStartupAuthTransport()
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil,
            networkObserver: network
        )

        let connection = Task {
            try await client.connect(
                to: profile,
                credential: Self.credential(for: profile)
            )
        }
        await transport.waitForShellRequest()
        network.emit(false)
        for _ in 0..<100 {
            if await client.phase == .offline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .offline)

        await transport.rejectShellRequest()
        do {
            try await connection.value
            Issue.record("Expected the rejected bearer to require pairing again")
        } catch {
            #expect((error as? T3SessionError) == .notPaired)
        }
        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected pairing recovery to take precedence over offline")
            return
        }
        #expect(recovery == .pair)

        network.emit(true)
        try await Task.sleep(for: .milliseconds(50))
        guard case .blocked(_, let recoveryAfterNetworkReturn) = await client.phase else {
            Issue.record("Expected the client to remain blocked after network return")
            return
        }
        #expect(recoveryAfterNetworkReturn == .pair)
        #expect(await transport.requestCount == 1)
        await client.disconnect()
    }

    @Test func offlinePathWinsOverAnInFlightPollFailure() async throws {
        let network = T3NetworkPathStub()
        let transport = T3OfflinePollTransport(shellJSON: Self.shellJSON())
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil,
            networkObserver: network
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let poll = Task { await client.setApplicationActive(true) }
        await transport.waitForPollRequest()
        network.emit(false)
        for _ in 0..<100 {
            if await client.phase == .offline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .offline)

        await transport.failPollRequest()
        await poll.value
        #expect(await client.phase == .offline)

        network.emit(true)
        for _ in 0..<100 {
            if await client.phase == .connected { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.phase == .connected)
        #expect(await transport.requestCount == 3)
        await client.disconnect()
    }

    @Test func connectsWithBearerTokenAndTranslatesTheShellProjection() async throws {
        let stub = T3HTTPStub(
            descriptorJSON:
                #"{"environmentId":"t3-environment","capabilities":{"threadSettlement":true,"threadSnooze":true}}"#
        ) { request, _ in
            if request.httpMethod == "POST" {
                // The live catalog is additive. This legacy-host fixture does
                // not expose T3 RPC, so listModels must fall back to the
                // persisted shell selection after the capability probe.
                return Self.response(for: request, json: #"{}"#, status: 404)
            }
            #expect(request.httpMethod == "GET")
            #expect(
                request.url?.path == "/api/orchestration/shell"
                    || request.url?.path == "/api/orchestration/snapshot"
            )
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        let events = await client.eventStream()

        try await client.connect(to: profile, credential: Self.credential(for: profile))

        var iterator = events.makeAsyncIterator()
        let ready = try #require(await iterator.next())
        guard case .connectionReady(let info) = ready.event else {
            Issue.record("Expected the T3 connection-ready event")
            return
        }
        #expect(info.capabilities.supportsTerminal)
        #expect(info.capabilities.supportsFiles)
        #expect(info.capabilities.supportsThreadSettlement == true)
        #expect(info.capabilities.supportsThreadSnooze == true)

        let projects = try T3WorkspaceAdapter.decodeProjects(
            await client.perform(.listProjects),
            localProfileID: profile.id
        )
        let tasks = try T3WorkspaceAdapter.decodeTasks(
            await client.perform(.listTasks(projectID: "project-1"))
        )
        let models = try T3WorkspaceAdapter.decodeModelOptions(
            await client.perform(.listModels(projectID: "project-1"))
        )
        #expect(projects.map(\.name) == ["T3"])
        #expect(tasks.map(\.model) == ["gpt-5.6"])
        #expect(tasks.map(\.status) == [.running])
        #expect(models.map(\.model) == ["gpt-5.6"])
        #expect(models.first?.supportedReasoningEfforts == [.medium])
        let shellRequest = try #require(
            stub.requests().first {
                $0.url?.path == "/api/orchestration/shell"
            })
        #expect(shellRequest.value(forHTTPHeaderField: "Authorization") == "Bearer t3-token")
        #expect(shellRequest.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(shellRequest.cachePolicy == .reloadIgnoringLocalCacheData)
        let descriptorRequest = try #require(
            stub.requests().first {
                $0.url?.path == "/.well-known/t3/environment"
            })
        #expect(descriptorRequest.value(forHTTPHeaderField: "Authorization") == nil)
        await client.disconnect()
    }

    @Test func connectionReadyDoesNotInventUnsupportedLifecycleCapabilities() async throws {
        let stub = T3HTTPStub(
            descriptorJSON:
                #"{"environmentId":"t3-environment","capabilities":{"threadSettlement":false,"threadSnooze":false}}"#
        ) { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        let events = await client.eventStream()

        try await client.connect(to: profile, credential: Self.credential(for: profile))

        var iterator = events.makeAsyncIterator()
        let ready = try #require(await iterator.next())
        guard case .connectionReady(let info) = ready.event else {
            Issue.record("Expected the T3 connection-ready event")
            return
        }
        #expect(info.capabilities.supportsThreadSettlement == false)
        #expect(info.capabilities.supportsThreadSnooze == false)
        await client.disconnect()
    }

    @Test func environmentIdentityIsVerifiedBeforeSendingTheBearer() async {
        let stub = T3HTTPStub(environmentID: "different-environment") {
            request,
            _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )

        do {
            try await client.connect(
                to: profile,
                credential: Self.credential(for: profile)
            )
            Issue.record("Expected the changed T3 environment to be rejected")
        } catch {
            #expect((error as? T3SessionError) == .environmentMismatch)
        }

        #expect(
            stub.requests().map(\.url?.path) == [
                "/.well-known/t3/environment"
            ])
        #expect(
            stub.requests().allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization") == nil
            })
        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected an environment mismatch to require pairing")
            return
        }
        #expect(recovery == .pair)
        await client.disconnect()
    }

    @Test func staleConnectResponseCannotReplaceANewerEnvironment() async throws {
        let transport = T3CrossSessionTransport(
            shellA: Self.shellJSON().replacingOccurrences(
                of: #""title":"T3""#,
                with: #""title":"Environment A""#
            ),
            shellB: Self.shellJSON().replacingOccurrences(
                of: #""title":"T3""#,
                with: #""title":"Environment B""#
            )
        )
        var profileA = Self.profile()
        profileA.name = "Environment A"
        profileA.baseURL = URL(string: "https://a.example.test")!
        profileA.t3EnvironmentID = "environment-a"
        var profileB = Self.profile()
        profileB.name = "Environment B"
        profileB.baseURL = URL(string: "https://b.example.test")!
        profileB.t3EnvironmentID = "environment-b"
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )

        let firstConnect = Task {
            try await client.connect(
                to: profileA,
                credential: Self.credential(for: profileA)
            )
        }
        await transport.waitForEnvironmentAShell()
        try await client.connect(
            to: profileB,
            credential: Self.credential(for: profileB)
        )
        await transport.releaseEnvironmentAShell()
        try await firstConnect.value

        let projects = try T3WorkspaceAdapter.decodeProjects(
            await client.perform(.listProjects),
            localProfileID: profileB.id
        )
        #expect(await client.phase == .connected)
        #expect(projects.map(\.name) == ["Environment B"])
        #expect(
            await transport.authorizationHosts == [
                "a.example.test",
                "b.example.test",
            ])
        await client.disconnect()
    }

    @Test func environmentSwitchCancelsACompositeCommandBeforeItsNextRequest() async throws {
        let transport = T3CompositeSwitchTransport(shellJSON: Self.shellJSON())
        var profileA = Self.profile()
        profileA.baseURL = URL(string: "https://a.example.test")!
        profileA.t3EnvironmentID = "environment-a"
        var profileB = Self.profile()
        profileB.baseURL = URL(string: "https://b.example.test")!
        profileB.t3EnvironmentID = "environment-b"
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(
            to: profileA,
            credential: Self.credential(for: profileA)
        )

        let sending = Task {
            try await client.perform(Self.sendMessageCommand())
        }
        await transport.waitForEnvironmentAPost()
        try await client.connect(
            to: profileB,
            credential: Self.credential(for: profileB)
        )
        await transport.releaseEnvironmentAPost()
        do {
            _ = try await sending.value
            Issue.record("Expected the superseded command to be cancelled")
        } catch {
            #expect((error as? T3SessionError) == .cancelled)
        }

        #expect(await transport.postHosts == ["a.example.test"])
        #expect(await client.phase == .connected)
        await client.disconnect()
    }

    @Test func existingThreadRuntimeModeIsPersistedBeforeStartingTheTurn() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(10 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(Self.sendMessageCommand())

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map { request in
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require(request.httpBody)
                )
            }
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.runtime-mode.set",
                "thread.turn.start",
            ])
        let runtimeCommand = try #require(commands.first)
        guard case .object(let runtimeFields) = runtimeCommand else {
            Issue.record("Expected a runtime-mode command object")
            return
        }
        #expect(
            Set(runtimeFields.keys)
                == Set([
                    "type", "commandId", "threadId", "runtimeMode", "createdAt",
                ]))
        #expect(runtimeCommand["threadId"]?.stringValue == "thread-1")
        #expect(runtimeCommand["runtimeMode"]?.stringValue == "auto-accept-edits")
        #expect(runtimeCommand["commandId"]?.stringValue?.isEmpty == false)
        #expect(
            runtimeCommand["createdAt"]?.stringValue
                .flatMap { ISO8601DateFormatter().date(from: $0) } != nil
        )
        #expect(commands.last?["runtimeMode"]?.stringValue == "auto-accept-edits")
        await client.disconnect()
    }

    @Test func existingPlanModeIsPreservedWhenStartingAFollowUpTurn() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(10 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(Self.sendMessageCommand())

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        let turnStart = try #require(
            commands.first { $0["type"]?.stringValue == "thread.turn.start" }
        )
        #expect(turnStart["interactionMode"]?.stringValue == "plan")
        await client.disconnect()
    }

    @Test func planRefinementSetsPlanModeBeforeStartingTheTurn() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(100 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.actionablePlanThreadJSON())
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            Self.planMessageCommand(
                .refine(planID: "plan-1")
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.compactMap { $0["type"]?.stringValue } == [
                "thread.runtime-mode.set",
                "thread.interaction-mode.set",
                "thread.turn.start",
            ])
        #expect(commands[1]["threadId"]?.stringValue == "thread-1")
        #expect(commands[1]["interactionMode"]?.stringValue == "plan")
        #expect(commands[2]["interactionMode"]?.stringValue == "plan")
        #expect(commands[2]["sourceProposedPlan"] == nil)
        #expect(commands[2]["message"]?["text"]?.stringValue == "Continue with this plan")
        await client.disconnect()
    }

    @Test func planImplementationSetsDefaultModeAndIncludesPlanProvenance() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(100 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.actionablePlanThreadJSON())
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            Self.planMessageCommand(
                .implement(planID: "plan-1")
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.compactMap { $0["type"]?.stringValue } == [
                "thread.runtime-mode.set",
                "thread.interaction-mode.set",
                "thread.turn.start",
            ])
        #expect(commands[1]["interactionMode"]?.stringValue == "default")
        #expect(commands[2]["interactionMode"]?.stringValue == "default")
        #expect(commands[2]["sourceProposedPlan"]?["threadId"]?.stringValue == "thread-1")
        #expect(commands[2]["sourceProposedPlan"]?["planId"]?.stringValue == "plan-1")
        #expect(
            commands[2]["message"]?["text"]?.stringValue
                == "PLEASE IMPLEMENT THIS PLAN:\n1. Inspect\n2. Implement"
        )
        await client.disconnect()
    }

    @Test func implementedPlanIsRejectedBeforeAnyMutation() async throws {
        let implementedThread = Self.actionablePlanThreadJSON().replacingOccurrences(
            of: #""implementedAt":null"#,
            with: #""implementedAt":"2026-07-30T18:10:00Z""#
        )
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(100 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: implementedThread)
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(
                Self.planMessageCommand(
                    .implement(planID: "plan-1")
                ))
            Issue.record("Expected the implemented plan to be rejected")
        } catch {
            #expect(error.localizedDescription == "This plan has already been implemented.")
        }

        #expect(stub.requests().allSatisfy { $0.httpMethod != "POST" })
        await client.disconnect()
    }

    @Test func historicalPlanIsRejectedBeforeAnyMutation() async throws {
        let historicalThread = Self.actionablePlanThreadJSON().replacingOccurrences(
            of: #""proposedPlans":[{"#,
            with: """
                "proposedPlans":[{
                  "id":"plan-2",
                  "turnId":"turn-1",
                  "planMarkdown":"1. Use the latest plan",
                  "implementedAt":null,
                  "createdAt":"2026-07-30T18:02:30Z",
                  "updatedAt":"2026-07-30T18:02:30Z"
                },{
                """
        )
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(100 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: historicalThread)
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(
                Self.planMessageCommand(
                    .implement(planID: "plan-1")
                ))
            Issue.record("Expected the historical plan to be rejected")
        } catch {
            #expect(error.localizedDescription == "This is no longer the active T3 plan.")
        }

        #expect(stub.requests().allSatisfy { $0.httpMethod != "POST" })
        await client.disconnect()
    }

    @Test func ambiguousPlanModeUpdateReplaysTheSameCommandBeforeStarting() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                if requestIndex == 4 {
                    return Self.response(
                        for: request,
                        json: #"{"message":"response lost"}"#,
                        status: 500
                    )
                }
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(100 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.actionablePlanThreadJSON())
            }
            return Self.response(for: request, json: Self.planModeShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            Self.planMessageCommand(
                .implement(planID: "plan-1")
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.compactMap { $0["type"]?.stringValue } == [
                "thread.runtime-mode.set",
                "thread.interaction-mode.set",
                "thread.interaction-mode.set",
                "thread.turn.start",
            ])
        #expect(commands[1]["commandId"]?.stringValue == commands[2]["commandId"]?.stringValue)
        await client.disconnect()
    }

    @Test func runtimeModeFailurePreventsTheTurnFromStarting() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"message":"runtime rejected"}"#,
                    status: 409
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(Self.sendMessageCommand())
            Issue.record("Expected the runtime-mode update to fail")
        } catch {
            #expect(error.localizedDescription == "runtime rejected")
        }

        let commandTypes = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )["type"]?.stringValue
            }
        #expect(commandTypes == ["thread.runtime-mode.set"])
        await client.disconnect()
    }

    @Test func runtimeModeIsRepersistedAfterAnEarlierTurnFailure() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST", requestIndex == 3 {
                return Self.response(
                    for: request,
                    json: #"{"message":"turn rejected"}"#,
                    status: 409
                )
            }
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(10 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(Self.sendMessageCommand())
            Issue.record("Expected the first turn start to fail")
        } catch {
            #expect(error.localizedDescription == "turn rejected")
        }
        _ = try await client.perform(Self.sendMessageCommand())

        let commandTypes = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )["type"]?.stringValue
            }
        #expect(
            commandTypes == [
                "thread.runtime-mode.set",
                "thread.turn.start",
                "thread.runtime-mode.set",
                "thread.turn.start",
            ])
        await client.disconnect()
    }

    @Test func stalePostDispatchDetailCannotReportThePreviousTurn() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(10 + requestIndex)}"#
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(includeStaleActiveTurn: true)
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let result = try await client.perform(Self.sendMessageCommand())
        let turn = try T3WorkspaceAdapter.decodeTurnState(result)
        let turnStart = try #require(
            stub.requests()
                .filter { $0.httpMethod == "POST" }
                .compactMap { request -> JSONValue? in
                    guard let body = request.httpBody else { return nil }
                    return try? JSONDecoder().decode(JSONValue.self, from: body)
                }
                .first { $0["type"]?.stringValue == "thread.turn.start" }
        )
        #expect(turnStart["commandId"]?.stringValue?.isEmpty == false)
        #expect(turn.turnID == nil)
        #expect(turn.turnID != "turn-1")
        await client.disconnect()
    }

    @Test func interruptDispatchCarriesTheProjectedTurnID() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .interruptTask(
                taskID: "thread-1",
                turnID: "turn-1"
            ))
        let request = try #require(
            stub.requests().first { $0.httpMethod == "POST" }
        )
        let command = try JSONDecoder().decode(
            JSONValue.self,
            from: try #require(request.httpBody)
        )

        #expect(command["type"]?.stringValue == "thread.turn.interrupt")
        #expect(command["threadId"]?.stringValue == "thread-1")
        #expect(command["turnId"]?.stringValue == "turn-1")
        await client.disconnect()
    }

    @Test func immediateInterruptOmitsAnUnprojectedTurnID() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .interruptTask(
                taskID: "thread-1",
                turnID: nil
            ))
        let request = try #require(
            stub.requests().first { $0.httpMethod == "POST" }
        )
        let command = try JSONDecoder().decode(
            JSONValue.self,
            from: try #require(request.httpBody)
        )

        #expect(command["type"]?.stringValue == "thread.turn.interrupt")
        #expect(command["threadId"]?.stringValue == "thread-1")
        #expect(command["turnId"] == nil)
        await client.disconnect()
    }

    @Test func pollingFollowsOnlyTheMostRecentlyLoadedActiveThread() async throws {
        let stub = T3HTTPStub { request, _ in
            switch request.url?.path {
            case "/api/orchestration/threads/thread-1":
                return Self.response(
                    for: request,
                    json: Self.threadJSON(threadID: "thread-1")
                )
            case "/api/orchestration/threads/thread-2":
                return Self.response(
                    for: request,
                    json: Self.threadJSON(threadID: "thread-2")
                )
            default:
                return Self.response(
                    for: request,
                    json: Self.shellJSON(includeSecondThread: true)
                )
            }
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        let events = await client.eventStream()
        var iterator = events.makeAsyncIterator()
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try #require(await iterator.next())

        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        for _ in 0..<4 {
            _ = try #require(await iterator.next())
        }
        _ = try await client.perform(.loadTask(taskID: "thread-2"))
        var removedApproval = false
        var removedInput = false
        for _ in 0..<7 {
            switch try #require(await iterator.next()).event {
            case .approvalRemoved(id: "approval-1"):
                removedApproval = true
            case .userInputRemoved(id: "input-1"):
                removedInput = true
            default:
                break
            }
        }
        #expect(removedApproval)
        #expect(removedInput)

        let beforePoll = stub.requests().count
        await client.setApplicationActive(true)
        let pollPaths = stub.requests().dropFirst(beforePoll).compactMap(\.url?.path)
        #expect(
            pollPaths == [
                "/api/orchestration/shell",
                "/api/orchestration/threads/thread-2",
            ])
        await client.disconnect()
    }

    @Test func concurrentTaskAndTimelineLoadsShareOneDetailRead() async throws {
        let transport = T3CoalescedDetailTransport(
            shellJSON: Self.shellJSON(),
            threadJSON: Self.threadJSON()
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let taskLoad = Task {
            try await client.perform(.loadTask(taskID: "thread-1"))
        }
        await transport.waitForDetailRequest()
        let timelineLoad = Task {
            try await client.perform(.listTimeline(taskID: "thread-1"))
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await transport.detailRequestCount == 1)

        await transport.releaseDetailRequest()
        let task = try T3WorkspaceAdapter.decodeTask(try await taskLoad.value)
        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            try await timelineLoad.value
        )

        #expect(task.id == "thread-1")
        #expect(timeline.contains { $0.body == "On it." })
        #expect(await transport.detailRequestCount == 1)
        await client.disconnect()
    }

    @Test func newerShellRefetchesAnOlderDetailAndFreshDetailModeWinsOnSend() async throws {
        let shell21 = Self.shellJSON()
            .replacingOccurrences(
                of: #""snapshotSequence":11"#,
                with: #""snapshotSequence":21"#
            )
            .replacingOccurrences(
                of: #""runtimeMode":"approval-required""#,
                with: #""runtimeMode":"approval-required","interactionMode":"default""#
            )
            .replacingOccurrences(
                of: #""title":"T3""#,
                with: #""title":"Newer shell""#
            )
        let staleDetail = Self.threadJSON()
            .replacingOccurrences(of: "On it.", with: "Stale response.")
        let freshDetail = Self.threadJSON()
            .replacingOccurrences(
                of: #""snapshotSequence":20"#,
                with: #""snapshotSequence":22"#
            )
            .replacingOccurrences(of: "On it.", with: "Fresh response.")
            .replacingOccurrences(
                of: #""runtimeMode":"approval-required""#,
                with: #""runtimeMode":"approval-required","interactionMode":"plan""#
            )
        let transport = T3ProjectionRaceTransport(
            initialShellJSON: Self.shellJSON(),
            newerShellJSON: shell21,
            staleThreadJSON: staleDetail,
            freshThreadJSON: freshDetail
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let load = Task {
            try await client.perform(.loadTask(taskID: "thread-1"))
        }
        await transport.waitForFirstDetailRequest()
        let timelineLoad = Task {
            try await client.perform(.listTimeline(taskID: "thread-1"))
        }
        let poll = Task {
            await client.setApplicationActive(true)
        }
        await transport.waitForNewerShellRequest()
        await transport.releaseNewerShellRequest()
        var appliedNewerShell = false
        for _ in 0..<100 {
            let projects = try T3WorkspaceAdapter.decodeProjects(
                await client.perform(.listProjects),
                localProfileID: profile.id
            )
            if projects.first?.name == "Newer shell" {
                appliedNewerShell = true
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(appliedNewerShell)
        await transport.releaseFirstDetailRequest()

        do {
            _ = try await load.value
        } catch {
            Issue.record(
                "Task load failed after \(await transport.detailRequestCount) detail reads: \(error)"
            )
            throw error
        }
        await poll.value
        let timelineValue: JSONValue
        do {
            timelineValue = try await timelineLoad.value
        } catch {
            Issue.record(
                "Timeline load failed after \(await transport.detailRequestCount) detail reads: \(error)"
            )
            throw error
        }
        let timeline = try T3WorkspaceAdapter.decodeTimeline(timelineValue)
        #expect(timeline.contains { $0.body == "Fresh response." })
        #expect(!timeline.contains { $0.body == "Stale response." })
        #expect(await transport.detailRequestCount >= 2)

        do {
            _ = try await client.perform(
                .sendMessage(
                    taskID: "thread-1",
                    text: "Continue in plan mode",
                    model: "gpt-5.6",
                    reasoningEffort: .high,
                    serviceTier: "priority",
                    sandboxMode: .readOnly,
                    approvalPolicy: .untrusted,
                    attachments: []
                ))
        } catch {
            Issue.record(
                "Send failed after \(await transport.detailRequestCount) detail reads: \(error)"
            )
            throw error
        }
        let commands = await transport.commands
        let turnStart = try #require(
            commands.first {
                $0["type"]?.stringValue == "thread.turn.start"
            }
        )
        #expect(turnStart["interactionMode"]?.stringValue == "plan")
        await client.disconnect()
    }

    @Test func olderDetailSnapshotCannotReplaceNewerCachedProjection() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            guard request.url?.path == "/api/orchestration/threads/thread-1" else {
                return Self.response(for: request, json: Self.shellJSON())
            }
            let detailRequest = requestIndex - 1
            let json =
                detailRequest == 1
                ? Self.threadJSON()
                : Self.threadJSON()
                    .replacingOccurrences(
                        of: #""snapshotSequence":20"#,
                        with: #""snapshotSequence":19"#
                    )
                    .replacingOccurrences(of: "On it.", with: "Stale response.")
            return Self.response(for: request, json: json)
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            await client.perform(.listTimeline(taskID: "thread-1"))
        )

        #expect(timeline.contains { $0.body == "On it." })
        #expect(!timeline.contains { $0.body == "Stale response." })
        await client.disconnect()
    }

    @Test func failedCompletionDetailIsRetriedOnTheNextPoll() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            switch requestIndex {
            case 1:
                return Self.response(for: request, json: Self.shellJSON())
            case 2:
                return Self.response(for: request, json: Self.threadJSON())
            case 3, 5:
                return Self.response(
                    for: request,
                    json: Self.completedShellJSON()
                )
            case 4:
                throw URLError(.networkConnectionLost)
            default:
                return Self.response(
                    for: request,
                    json: Self.completedThreadJSON()
                )
            }
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        await client.setApplicationActive(true)
        #expect(await client.phase == .connected)
        await client.setApplicationActive(true)

        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 3
        )
        #expect(await client.phase == .connected)
        await client.disconnect()
    }

    @Test func globalDetailSequenceAdvanceDoesNotRepublishUnchangedHistory() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            switch request.url?.path {
            case "/api/orchestration/threads/thread-1":
                let sequence = requestIndex >= 5 ? 21 : 20
                let json = Self.threadJSON().replacingOccurrences(
                    of: #""snapshotSequence":20"#,
                    with: #""snapshotSequence":\#(sequence)"#
                )
                return Self.response(for: request, json: json)
            case "/api/orchestration/snapshot":
                return Self.response(for: request, json: Self.fullSnapshotJSON())
            default:
                return Self.response(for: request, json: Self.shellJSON())
            }
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        let before = try await client.perform(.snapshot)

        await client.setApplicationActive(true)
        let after = try await client.perform(.snapshot)

        #expect(before["sequence"] == after["sequence"])
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func newerDetailPreventsAnOlderShellFromRegressingTheSession() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.threadJSON())
            }
            if requestIndex >= 3 {
                let regressed = Self.shellJSON()
                    .replacingOccurrences(
                        of: #""snapshotSequence":11"#,
                        with: #""snapshotSequence":12"#
                    )
                    .replacingOccurrences(
                        of: #""title":"T3""#,
                        with: #""title":"Regressed shell""#
                    )
                return Self.response(for: request, json: regressed)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        await client.setApplicationActive(true)
        let projects = try T3WorkspaceAdapter.decodeProjects(
            await client.perform(.listProjects),
            localProfileID: profile.id
        )

        #expect(projects.map(\.name) == ["T3"])
        await client.disconnect()
    }

    @Test func taskListsUseTheBoundedShellWithoutLoadingFullHistory() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.url?.path == "/api/orchestration/snapshot" {
                return Self.response(for: request, json: Self.fullSnapshotJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let first = try T3WorkspaceAdapter.decodeTasks(
            await client.perform(.listTasks(projectID: "project-1"))
        )
        let second = try T3WorkspaceAdapter.decodeTasks(
            await client.perform(.listTasks(projectID: "project-1"))
        )

        #expect(first.map(\.id) == ["thread-1"])
        #expect(second.map(\.id) == first.map(\.id))
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/snapshot"
            }.count == 0
        )
        await client.disconnect()
    }

    @Test func bootstrapSnapshotUsesShellAndOnlyLoadedThreadDetail() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.url?.path == "/api/orchestration/snapshot" {
                return Self.response(for: request, json: Self.fullSnapshotJSON())
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(for: request, json: Self.threadJSON())
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let initial = try T3WorkspaceAdapter.decodeSnapshot(
            await client.perform(.snapshot),
            localProfileID: profile.id
        )
        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        let withDetail = try T3WorkspaceAdapter.decodeSnapshot(
            await client.perform(.snapshot),
            localProfileID: profile.id
        )

        #expect(initial.tasks.map(\.id) == ["thread-1"])
        #expect(initial.approvals.isEmpty)
        #expect(withDetail.approvals.map(\.id) == ["approval-1"])
        #expect(withDetail.userInputRequests.map(\.id) == ["input-1"])
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/snapshot"
            }.count == 0
        )
        await client.disconnect()
    }

    @Test func mapsMessagesPlansApprovalsAndUserInputEvidenceIntoTheNativeTimeline() throws {
        let snapshot = try JSONDecoder().decode(
            T3ThreadDetailSnapshot.self,
            from: Data(Self.threadJSON().utf8)
        )
        let timeline = try T3WorkspaceAdapter.decodeTimeline(
            T3ModelAdapter.timeline(snapshot.thread)
        )
        let approvals = T3ModelAdapter.pendingApprovals(in: snapshot.thread)
        let userInputs = T3ModelAdapter.pendingUserInputs(in: snapshot.thread)

        #expect(timeline.contains { $0.kind == .userMessage && $0.body == "Please inspect this." })
        #expect(timeline.contains { $0.kind == .assistantMessage && $0.body == "On it." })
        #expect(timeline.contains { $0.kind == .plan && $0.body.contains("Inspect") })
        #expect(
            timeline.contains {
                $0.kind == .notice
                    && $0.metadata["t3_kind"] == "user-input.requested"
                    && $0.body.contains("Which target?")
            })
        #expect(approvals.map(\.id) == ["approval-1"])
        #expect(approvals.first?.threadID == "thread-1")
        #expect(userInputs.map(\.id) == ["input-1"])
        #expect(userInputs.first?.questions.first?.id == "target")

        let shell = try JSONDecoder().decode(
            T3ShellSnapshot.self,
            from: Data(Self.shellJSON().utf8)
        )
        let profileID = UUID()
        let nativeSnapshot = try T3WorkspaceAdapter.decodeSnapshot(
            T3ModelAdapter.snapshot(
                shell,
                details: ["thread-1": snapshot],
                profileID: profileID,
                sequence: 7
            ),
            localProfileID: profileID
        )
        #expect(nativeSnapshot.userInputRequests.map(\.id) == ["input-1"])
    }

    @Test func mapsFreeFormUserInputWithoutPresetOptions() throws {
        let snapshot = try JSONDecoder().decode(
            T3ThreadDetailSnapshot.self,
            from: Data(Self.freeFormThreadJSON().utf8)
        )

        let request = try #require(
            T3ModelAdapter.pendingUserInputs(in: snapshot.thread).first
        )
        let question = try #require(request.questions.first)

        #expect(question.id == "target")
        #expect(question.options.isEmpty)
        #expect(!question.multiSelect)
        #expect(
            request.normalizedAnswers(from: ["target": .text("Physical iPad")])
                == ["target": .text("Physical iPad")]
        )
    }

    @Test func createTaskDispatchesCreateBeforeTurnStartOverHTTP() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            let includesCreatedThread = requestIndex >= 2
            return Self.response(
                for: request,
                json: Self.shellJSON(includeCreatedThread: includesCreatedThread)
            )
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let result = try await client.perform(
            .createTask(
                projectID: "project-1",
                prompt: "Implement the native adapter",
                model: "gpt-5.6",
                reasoningEffort: .high,
                serviceTier: "priority",
                sandboxMode: .workspaceWrite,
                approvalPolicy: .onRequest,
                baseBranch: nil,
                createWorktree: false,
                attachments: []
            ))
        let task = try T3WorkspaceAdapter.decodeTask(result)
        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.create",
                "thread.turn.start",
            ])
        let create = try #require(commands.first)
        let turn = try #require(commands.last)
        guard case .object(let createFields) = create,
            case .object(let turnFields) = turn
        else {
            Issue.record("Expected T3 command objects")
            return
        }
        #expect(
            Set(createFields.keys)
                == Set([
                    "type", "commandId", "threadId", "projectId", "title",
                    "modelSelection", "runtimeMode", "interactionMode", "branch",
                    "worktreePath", "createdAt",
                ]))
        #expect(
            Set(turnFields.keys)
                == Set([
                    "type", "commandId", "threadId", "message", "modelSelection",
                    "titleSeed", "runtimeMode", "interactionMode", "createdAt",
                ]))
        #expect(create["threadId"] == turn["threadId"])
        #expect(create["createdAt"] == turn["createdAt"])
        #expect(create["projectId"]?.stringValue == "project-1")
        #expect(create["runtimeMode"]?.stringValue == "auto-accept-edits")
        #expect(create["worktreePath"] == .null)
        #expect(turn["runtimeMode"]?.stringValue == "auto-accept-edits")
        #expect(turn["modelSelection"]?["instanceId"]?.stringValue == "codex-main")
        #expect(turn["modelSelection"]?["model"]?.stringValue == "gpt-5.6")
        #expect(turn["bootstrap"] == nil)
        #expect(task.projectID == "project-1")
        #expect(task.title == "Implement the native adapter")
        await client.disconnect()
    }

    @Test func failedThreadCreatePreventsTurnStart() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"message":"create rejected"}"#,
                    status: 409
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(Self.createTaskCommand())
            Issue.record("Expected T3 thread creation to fail")
        } catch {
            #expect(error.localizedDescription == "create rejected")
        }

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(commands.map { $0["type"]?.stringValue } == ["thread.create"])
        await client.disconnect()
    }

    @Test func failedInitialTurnArchivesThePartiallyCreatedThread() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                let command = try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require(request.httpBody)
                )
                if command["type"]?.stringValue == "thread.turn.start" {
                    return Self.response(
                        for: request,
                        json: #"{"message":"turn rejected"}"#,
                        status: 409
                    )
                }
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(Self.createTaskCommand())
            Issue.record("Expected the initial turn to fail")
        } catch {
            #expect(error.localizedDescription == "turn rejected")
        }

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.create",
                "thread.turn.start",
                "thread.archive",
            ])
        #expect(commands.first?["threadId"] == commands.last?["threadId"])
        await client.disconnect()
    }

    @Test func acceptedTurnWithLostResponsesIsRecoveredWithoutArchiving() async throws {
        let transport = T3AcceptedLostStartTransport(
            shellJSON: Self.shellJSON(),
            threadJSON: Self.threadJSON()
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let result = try await client.perform(Self.createTaskCommand())
        let task = try T3WorkspaceAdapter.decodeTask(result)

        #expect(task.title == "Implement the native adapter")
        let commandTypes = await transport.commandTypes
        #expect(
            commandTypes == [
                "thread.create",
                "thread.turn.start",
                "thread.turn.start",
            ])
        #expect(!commandTypes.contains("thread.archive"))
        await client.disconnect()
    }

    @Test func settlingAndUnsettlingUseTheNativeT3LifecycleCommands() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            // Exercise the optimistic projection: the server shell remains
            // stale immediately after both lifecycle mutations.
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let settled = try T3WorkspaceAdapter.decodeTask(
            await client.perform(.setTaskSettled(taskID: "thread-1", settled: true))
        )
        let settledCached = try #require(
            T3WorkspaceAdapter.decodeTasks(
                await client.perform(.listTasks(projectID: "project-1"))
            ).first
        )
        let active = try T3WorkspaceAdapter.decodeTask(
            await client.perform(.setTaskSettled(taskID: "thread-1", settled: false))
        )
        let activeCached = try #require(
            T3WorkspaceAdapter.decodeTasks(
                await client.perform(.listTasks(projectID: "project-1"))
            ).first
        )

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.settle",
                "thread.unsettle",
            ])
        #expect(commands.allSatisfy { $0["threadId"]?.stringValue == "thread-1" })
        #expect(commands[0]["reason"] == nil)
        #expect(commands[1]["reason"]?.stringValue == "user")
        #expect(settled.settledOverride == "settled")
        #expect(settled.settledAt != nil)
        #expect(settledCached.settledOverride == "settled")
        #expect(settledCached.settledAt != nil)
        #expect(active.settledOverride == "active")
        #expect(active.settledAt == nil)
        #expect(activeCached.settledOverride == "active")
        #expect(activeCached.settledAt == nil)
        await client.disconnect()
    }

    @Test func acceptedThreadCreateWithLostResponsesContinuesWithTheSameThread() async throws {
        let transport = T3AcceptedLostDispatchTransport(
            loss: .threadCreate,
            shellJSON: Self.shellJSON(),
            threadJSON: Self.threadJSON()
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let result = try await client.perform(Self.createTaskCommand())
        let task = try T3WorkspaceAdapter.decodeTask(result)
        let commands = await transport.commands
        let bodies = await transport.commandBodies

        #expect(task.projectID == "project-1")
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.create",
                "thread.create",
                "thread.turn.start",
            ])
        let firstCreate = try #require(commands.first)
        let secondCreate = try #require(commands.dropFirst().first)
        let turnStart = try #require(commands.last)
        let firstBody = try #require(bodies.first)
        let secondBody = try #require(bodies.dropFirst().first)
        #expect(firstBody == secondBody)
        #expect(firstCreate["commandId"] == secondCreate["commandId"])
        #expect(firstCreate["threadId"] == turnStart["threadId"])
        await client.disconnect()
    }

    @Test func acceptedExistingTurnWithLostResponsesReusesTheSameMessage() async throws {
        let transport = T3AcceptedLostDispatchTransport(
            loss: .existingTurnStart,
            shellJSON: Self.shellJSON(),
            threadJSON: Self.threadJSON()
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let result = try await client.perform(
            .sendMessage(
                taskID: "thread-1",
                text: "Continue with the native adapter",
                model: "gpt-5.6",
                reasoningEffort: .high,
                serviceTier: "priority",
                sandboxMode: .readOnly,
                approvalPolicy: .untrusted,
                attachments: []
            ))
        let turn = try T3WorkspaceAdapter.decodeTurnState(result)
        let commands = await transport.commands
        let bodies = await transport.commandBodies

        #expect(turn.turnID == "accepted-turn")
        #expect(
            commands.map { $0["type"]?.stringValue } == [
                "thread.runtime-mode.set",
                "thread.turn.start",
                "thread.turn.start",
            ])
        let turnBodies = zip(commands, bodies).compactMap { command, body in
            command["type"]?.stringValue == "thread.turn.start" ? body : nil
        }
        let firstBody = try #require(turnBodies.first)
        let secondBody = try #require(turnBodies.dropFirst().first)
        #expect(firstBody == secondBody)
        let turnCommands = commands.filter {
            $0["type"]?.stringValue == "thread.turn.start"
        }
        let firstTurn = try #require(turnCommands.first)
        let secondTurn = try #require(turnCommands.last)
        #expect(
            firstTurn["message"]?["messageId"]
                == secondTurn["message"]?["messageId"]
        )
        await client.disconnect()
    }

    @Test func createTaskUsesAtomicT3WorktreeBootstrapRPC() async throws {
        let rpc = T3RPCStub(responses: [
            "orchestration.dispatchCommand": .object(["sequence": .number(12)])
        ])
        let stub = T3HTTPStub { request, _ in
            Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let task = try T3WorkspaceAdapter.decodeTask(
            await client.perform(Self.createTaskCommand(createWorktree: true))
        )
        #expect(task.gitBranch?.hasPrefix("t3code/") == true)
        #expect(stub.requests().filter { $0.httpMethod == "POST" }.isEmpty)
        let dispatch = try #require(
            await rpc.calls().first {
                $0.tag == "orchestration.dispatchCommand"
            })
        #expect(dispatch.payload["type"]?.stringValue == "thread.turn.start")
        #expect(
            dispatch.payload["bootstrap"]?["prepareWorktree"]?["baseBranch"]?.stringValue
                == "main"
        )
        #expect(
            dispatch.payload["bootstrap"]?["runSetupScript"] == .bool(true)
        )
        await client.disconnect()
    }

    @Test func firstThreadLoadPublishesPendingApprovalAndUserInputAndCanAnswerInput() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":21}"#)
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 4
                            ? Self.userInputResolvedActivityJSON()
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        let events = await client.eventStream()
        var iterator = events.makeAsyncIterator()
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try #require(await iterator.next())

        _ = try await client.perform(.loadTask(taskID: "thread-1"))
        var sawApproval = false
        var sawUserInput = false
        for _ in 0..<4 {
            let event = try #require(await iterator.next()).event
            if case .approvalUpsert(let request) = event {
                sawApproval = request.id == "approval-1"
            }
            if case .userInputUpsert(let request) = event {
                sawUserInput = request.id == "input-1"
            }
        }
        #expect(sawApproval)
        #expect(sawUserInput)

        _ = try await client.perform(
            .resolveUserInput(
                taskID: "thread-1",
                requestID: "input-1",
                answers: ["target": .selections(["Device", "Simulator"])]
            ))
        let post = try #require(stub.requests().first(where: { $0.httpMethod == "POST" }))
        let command = try JSONDecoder().decode(
            JSONValue.self,
            from: try #require(post.httpBody)
        )
        #expect(command["type"]?.stringValue == "thread.user-input.respond")
        #expect(
            command["answers"]?["target"]
                == .array([
                    .string("Simulator"),
                    .string("Device"),
                ]))
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func ambiguousApprovalResponseReplaysTheSameCommandAndConfirmsProjection() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"message":"response lost"}"#,
                    status: 500
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 5
                            ? Self.approvalResolvedActivityJSON()
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        _ = try await client.perform(
            .resolveApproval(
                id: "approval-1",
                decision: .allowOnce
            ))

        let posts = stub.requests().filter { $0.httpMethod == "POST" }
        #expect(posts.count == 2)
        #expect(posts.first?.httpBody == posts.last?.httpBody)
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func ambiguousUserInputResponseReplaysTheSameCommandAndConfirmsProjection() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"message":"response lost"}"#,
                    status: 500
                )
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 5
                            ? Self.userInputResolvedActivityJSON()
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        _ = try await client.perform(
            .resolveUserInput(
                taskID: "thread-1",
                requestID: "input-1",
                answers: ["target": .selections(["Simulator"])]
            ))

        let posts = stub.requests().filter { $0.httpMethod == "POST" }
        #expect(posts.count == 2)
        #expect(posts.first?.httpBody == posts.last?.httpBody)
        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func providerFailureKeepsApprovalPendingAndSurfacesItsDetail() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":21}"#)
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 4
                            ? Self.approvalResponseFailedActivityJSON()
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        do {
            _ = try await client.perform(
                .resolveApproval(
                    id: "approval-1",
                    decision: .allowOnce
                ))
            Issue.record("Expected the provider response failure to be surfaced")
        } catch {
            #expect(
                error.localizedDescription
                    == "No active provider session is bound to this thread."
            )
        }

        #expect(
            stub.requests().filter {
                $0.url?.path == "/api/orchestration/threads/thread-1"
            }.count == 2
        )
        await client.disconnect()
    }

    @Test func staleApprovalFailureIsSurfacedAfterTheProviderRemovesTheCard() async throws {
        let detail =
            "Stale pending approval request approval-1 cannot be resolved."
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":21}"#)
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 4
                            ? Self.approvalResponseFailedActivityJSON(detail: detail)
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        do {
            _ = try await client.perform(
                .resolveApproval(
                    id: "approval-1",
                    decision: .allowOnce
                ))
            Issue.record("Expected the stale provider failure to be surfaced")
        } catch {
            #expect(error.localizedDescription == detail)
        }
        await client.disconnect()
    }

    @Test func unknownUserInputFailureIsSurfacedAfterTheProviderRemovesTheCard() async throws {
        let detail =
            "Unknown pending Codex user input request input-1."
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":21}"#)
            }
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: Self.threadJSON(
                        trailingActivityJSON: requestIndex >= 4
                            ? Self.userInputResponseFailedActivityJSON(detail: detail)
                            : nil
                    )
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        _ = try await client.perform(.loadTask(taskID: "thread-1"))

        do {
            _ = try await client.perform(
                .resolveUserInput(
                    taskID: "thread-1",
                    requestID: "input-1",
                    answers: ["target": .selections(["Simulator"])]
                ))
            Issue.record("Expected the unknown provider failure to be surfaced")
        } catch {
            #expect(error.localizedDescription == detail)
        }
        await client.disconnect()
    }

    @Test func expiredBearerOnDetailRequiresPairingAgain() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.url?.path == "/api/orchestration/threads/thread-1" {
                return Self.response(
                    for: request,
                    json: #"{"message":"expired bearer"}"#,
                    status: 401
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(.loadTask(taskID: "thread-1"))
            Issue.record("Expected the expired bearer to require pairing again")
        } catch {
            #expect((error as? T3SessionError) == .notPaired)
        }
        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected the T3 environment to enter a blocked phase")
            return
        }
        #expect(recovery == .pair)
        await client.disconnect()
    }

    @Test func rejectedBearerOnCommandRequiresPairingAgain() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"message":"bearer rejected"}"#,
                    status: 403
                )
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(
                .interruptTask(
                    taskID: "thread-1",
                    turnID: "turn-1"
                ))
            Issue.record("Expected the rejected bearer to require pairing again")
        } catch {
            #expect((error as? T3SessionError) == .notPaired)
        }
        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected the T3 environment to enter a blocked phase")
            return
        }
        #expect(recovery == .pair)
        await client.disconnect()
    }

    @Test func rejectedCompositeTurnDoesNotContinueIntoRecoveryReads() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                let command = try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require(request.httpBody)
                )
                if command["type"]?.stringValue == "thread.turn.start" {
                    return Self.response(
                        for: request,
                        json: #"{"message":"bearer rejected"}"#,
                        status: 403
                    )
                }
                return Self.response(for: request, json: #"{"sequence":12}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))
        let requestCountBeforeCommand = stub.requests().count

        do {
            _ = try await client.perform(Self.createTaskCommand())
            Issue.record("Expected the rejected bearer to require pairing again")
        } catch {
            #expect((error as? T3SessionError) == .notPaired)
        }

        let commandRequests = Array(
            stub.requests().dropFirst(requestCountBeforeCommand)
        )
        #expect(commandRequests.count == 2)
        #expect(commandRequests.allSatisfy { $0.httpMethod == "POST" })
        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected the T3 environment to enter a blocked phase")
            return
        }
        #expect(recovery == .pair)
        await client.disconnect()
    }

    @Test func rejectedBearerCancelsASiblingDetailResponseFromTheOldEpoch() async throws {
        let transport = T3ConcurrentAuthTransport(
            shellJSON: Self.shellJSON(),
            threadJSON: Self.threadJSON()
        )
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await transport.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        let detail = Task {
            try await client.perform(.loadTask(taskID: "thread-1"))
        }
        await transport.waitForDetailRequest()

        do {
            _ = try await client.perform(
                .interruptTask(
                    taskID: "thread-1",
                    turnID: "turn-1"
                ))
            Issue.record("Expected the rejected bearer to require pairing again")
        } catch {
            #expect((error as? T3SessionError) == .notPaired)
        }
        await transport.releaseDetailRequest()
        do {
            _ = try await detail.value
            Issue.record("Expected the sibling detail response to be cancelled")
        } catch {
            #expect((error as? T3SessionError) == .cancelled)
        }

        guard case .blocked(_, let recovery) = await client.phase else {
            Issue.record("Expected the T3 environment to remain blocked")
            return
        }
        #expect(recovery == .pair)
        await client.disconnect()
    }

    @Test func lostDispatchResponseRetriesTheSameIdempotentCommandOnce() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST", requestIndex == 2 {
                throw URLError(.networkConnectionLost)
            }
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":22}"#)
            }
            return Self.response(for: request, json: Self.shellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(.interruptTask(taskID: "thread-1", turnID: "turn-1"))

        let posts = stub.requests().filter { $0.httpMethod == "POST" }
        #expect(posts.count == 2)
        #expect(posts.first?.httpBody == posts.last?.httpBody)
        await client.disconnect()
    }

    @Test func composerPermissionsAndUnchangedModelOptionsMapWithoutInventingCapabilities() throws {
        #expect(
            T3ModelAdapter.runtimeMode(
                sandboxMode: .workspaceWrite,
                approvalPolicy: .onRequest
            ) == "auto-accept-edits")
        #expect(
            T3ModelAdapter.runtimeMode(
                sandboxMode: .workspaceWrite,
                approvalPolicy: .untrusted
            ) == "auto")
        #expect(
            T3ModelAdapter.runtimeMode(
                sandboxMode: .readOnly,
                approvalPolicy: .untrusted
            ) == "approval-required")
        #expect(
            T3ModelAdapter.runtimeMode(
                sandboxMode: .dangerFullAccess,
                approvalPolicy: .never
            ) == "full-access")

        let base = try JSONDecoder().decode(
            T3ModelSelection.self,
            from: Data(
                """
                {
                  "instanceId":"codex-main",
                  "model":"gpt-5.6",
                  "options":[
                    {"id":"reasoningEffort","value":"medium"},
                    {"id":"fastMode","value":true}
                  ]
                }
                """.utf8)
        )
        let unchanged = T3ModelAdapter.modelSelectionObject(
            base: base,
            requestedModel: nil,
            reasoningEffort: nil,
            serviceTier: nil
        )
        guard case .array(let options)? = unchanged["options"] else {
            Issue.record("Expected canonical T3 model options")
            return
        }
        #expect(options.count == 2)
    }

    @Test func existingThreadCannotSwitchToAnotherProviderSelection() async throws {
        let stub = T3HTTPStub { request, _ in
            if request.httpMethod == "POST" {
                return Self.response(for: request, json: #"{"sequence":22}"#)
            }
            return Self.response(for: request, json: Self.mixedProviderShellJSON())
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        do {
            _ = try await client.perform(
                .sendMessage(
                    taskID: "thread-1",
                    text: "Do not cross provider instances",
                    model: "claude-sonnet-4",
                    reasoningEffort: nil,
                    serviceTier: nil,
                    sandboxMode: .workspaceWrite,
                    approvalPolicy: .onRequest,
                    attachments: []
                ))
            Issue.record("Expected the provider-bound task to reject another model")
        } catch {
            #expect(
                error.localizedDescription
                    == "This T3 task is bound to its current provider. Start a new task to use another model."
            )
        }

        #expect(stub.requests().allSatisfy { $0.httpMethod != "POST" })
        await client.disconnect()
    }

    @Test func existingThreadCanSwitchToTheProjectDefaultOnItsBoundProvider() async throws {
        let rpc = T3RPCStub(responses: [
            "server.getConfig": Self.liveCodexServerConfig()
        ])
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(20 + requestIndex)}"#
                )
            }
            return Self.response(
                for: request,
                json: Self.alternateProjectDefaultShellJSON()
            )
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil,
            rpcClient: rpc
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .sendMessage(
                taskID: "thread-1",
                text: "Use the compatible model",
                model: "gpt-5.5",
                reasoningEffort: .high,
                serviceTier: nil,
                sandboxMode: .workspaceWrite,
                approvalPolicy: .onRequest,
                attachments: []
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        let turnStart = try #require(
            commands.first { $0["type"]?.stringValue == "thread.turn.start" }
        )
        #expect(
            turnStart["modelSelection"]?["instanceId"]?.stringValue
                == "codex-main"
        )
        #expect(
            turnStart["modelSelection"]?["model"]?.stringValue
                == "gpt-5.5"
        )
        await client.disconnect()
    }

    @Test func newThreadSelectionKeepsProviderIdentityForDuplicateModelNames() async throws {
        let stub = T3HTTPStub { request, requestIndex in
            if request.httpMethod == "POST" {
                return Self.response(
                    for: request,
                    json: #"{"sequence":\#(20 + requestIndex)}"#
                )
            }
            return Self.response(
                for: request,
                json: Self.duplicateModelProvidersShellJSON()
            )
        }
        let profile = Self.profile()
        let client = T3SessionClient(
            transport: { try await stub.respond(to: $0) },
            pollInterval: nil
        )
        try await client.connect(to: profile, credential: Self.credential(for: profile))

        _ = try await client.perform(
            .createTask(
                projectID: "project-1",
                prompt: "Use the selected provider",
                model: "gpt-5.6",
                reasoningEffort: .high,
                serviceTier: nil,
                sandboxMode: .workspaceWrite,
                approvalPolicy: .onRequest,
                baseBranch: nil,
                createWorktree: false,
                attachments: [],
                providerInstanceID: "claude-main"
            ))

        let commands = try stub.requests()
            .filter { $0.httpMethod == "POST" }
            .map {
                try JSONDecoder().decode(
                    JSONValue.self,
                    from: try #require($0.httpBody)
                )
            }
        let create = try #require(
            commands.first { $0["type"]?.stringValue == "thread.create" }
        )
        #expect(
            create["modelSelection"]?["instanceId"]?.stringValue
                == "claude-main"
        )
        #expect(create["modelSelection"]?["model"]?.stringValue == "gpt-5.6")

        let catalog = try T3WorkspaceAdapter.decodeModelOptions(
            T3ModelAdapter.models(
                try JSONDecoder().decode(
                    T3ShellSnapshot.self,
                    from: Data(Self.duplicateModelProvidersShellJSON().utf8)
                ),
                projectID: "project-1"
            )
        )
        #expect(
            Set(catalog.map(\.id)) == [
                "codex-main|gpt-5.6",
                "claude-main|gpt-5.6",
                "codex-main|gpt-5.5",
            ])
        await client.disconnect()
    }

    @Test func queuedTurnStartStatusUsesTheBoundedT3AdoptionGrace() throws {
        let shell = try JSONDecoder().decode(
            T3ShellSnapshot.self,
            from: Data(Self.shellJSON().utf8)
        )
        var thread = try #require(shell.threads.first)
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        let formatter = ISO8601DateFormatter()
        let oldTurnDate = formatter.string(from: now.addingTimeInterval(-300))
        let freshMessageDate = formatter.string(from: now.addingTimeInterval(-30))
        thread.hasPendingApprovals = false
        thread.hasPendingUserInput = false
        thread.session = nil
        thread.latestTurn = T3LatestTurn(
            turnId: "old-turn",
            state: "completed",
            requestedAt: oldTurnDate,
            startedAt: oldTurnDate,
            completedAt: oldTurnDate,
            assistantMessageId: "old-message"
        )
        thread.latestUserMessageAt = freshMessageDate

        #expect(T3ModelAdapter.hasQueuedTurnStart(thread, now: now))
        #expect(T3ModelAdapter.status(for: thread, now: now) == "running")

        thread.latestUserMessageAt = formatter.string(
            from: now.addingTimeInterval(-121)
        )
        #expect(!T3ModelAdapter.hasQueuedTurnStart(thread, now: now))
        #expect(T3ModelAdapter.status(for: thread, now: now) == "completed")

        thread.latestUserMessageAt = freshMessageDate
        thread.session = T3Session(
            status: "error",
            activeTurnId: nil,
            lastError: "boom"
        )
        #expect(!T3ModelAdapter.hasQueuedTurnStart(thread, now: now))
        #expect(T3ModelAdapter.status(for: thread, now: now) == "failed")

        thread.session = nil
        thread.latestTurn = T3LatestTurn(
            turnId: "adopted-turn",
            state: "completed",
            requestedAt: freshMessageDate,
            startedAt: freshMessageDate,
            completedAt: freshMessageDate,
            assistantMessageId: "adopted-message"
        )
        #expect(!T3ModelAdapter.hasQueuedTurnStart(thread, now: now))
        #expect(T3ModelAdapter.status(for: thread, now: now) == "completed")
    }

    private static func liveCodexServerConfig() -> JSONValue {
        .object([
            "providers": .array([
                .object([
                    "instanceId": .string("codex-main"),
                    "driver": .string("codex"),
                    "requiresNewThreadForModelChange": .bool(false),
                    "enabled": .bool(true),
                    "installed": .bool(true),
                    "version": .string("1.0.0"),
                    "status": .string("ready"),
                    "auth": .object(["status": .string("authenticated")]),
                    "checkedAt": .string("2026-07-31T12:00:00Z"),
                    "models": .array([
                        .object([
                            "slug": .string("gpt-5.6"),
                            "name": .string("GPT-5.6"),
                            "isCustom": .bool(false),
                            "isDefault": .bool(false),
                            "capabilities": .null,
                        ]),
                        .object([
                            "slug": .string("gpt-5.5"),
                            "name": .string("GPT-5.5"),
                            "isCustom": .bool(false),
                            "isDefault": .bool(true),
                            "capabilities": .null,
                        ]),
                    ]),
                ])
            ]),
            "settings": .object([
                "providers": .object(["codex": .object(["enabled": .bool(true)])]),
                "providerInstances": .object([:]),
            ]),
        ])
    }

    private static func serverProvider(
        instanceID: String,
        driver: String,
        model: String,
        descriptors: [T3ServerProviderOptionDescriptor]
    ) -> T3ServerProvider {
        T3ServerProvider(
            instanceId: instanceID,
            driver: driver,
            displayName: nil,
            accentColor: nil,
            badgeLabel: nil,
            continuation: nil,
            showInteractionModeToggle: false,
            requiresNewThreadForModelChange: false,
            enabled: true,
            installed: true,
            version: "test",
            status: "ready",
            auth: T3ServerProviderAuth(
                status: "authenticated",
                type: nil,
                label: nil,
                email: nil
            ),
            checkedAt: "2026-08-04T12:00:00Z",
            message: nil,
            availability: "available",
            unavailableReason: nil,
            models: [
                T3ServerProviderModel(
                    slug: model,
                    name: model,
                    shortName: nil,
                    subProvider: nil,
                    isCustom: false,
                    isDefault: true,
                    capabilities: T3ServerProviderModelCapabilities(
                        optionDescriptors: descriptors
                    )
                )
            ]
        )
    }

    private static func selectDescriptor(
        id: String,
        values: [String],
        current: String
    ) -> T3ServerProviderOptionDescriptor {
        T3ServerProviderOptionDescriptor(
            id: id,
            label: id,
            description: nil,
            type: "select",
            options: values.map {
                T3ServerProviderOptionChoice(
                    id: $0,
                    label: $0,
                    description: nil,
                    isDefault: $0 == current
                )
            },
            currentValue: .string(current),
            promptInjectedValues: nil
        )
    }

    private static func booleanDescriptor(
        id: String,
        current: Bool
    ) -> T3ServerProviderOptionDescriptor {
        T3ServerProviderOptionDescriptor(
            id: id,
            label: id.capitalized,
            description: nil,
            type: "boolean",
            options: nil,
            currentValue: .bool(current),
            promptInjectedValues: nil
        )
    }

    private static func liveClaudeServerConfig() -> JSONValue {
        .object([
            "providers": .array([
                .object([
                    "instanceId": .string("claude-main"),
                    "driver": .string("claudeAgent"),
                    "displayName": .string("Claude"),
                    "accentColor": .string("#D97757"),
                    "showInteractionModeToggle": .bool(true),
                    "requiresNewThreadForModelChange": .bool(false),
                    "enabled": .bool(true),
                    "installed": .bool(true),
                    "version": .string("5.0.0"),
                    "status": .string("ready"),
                    "auth": .object([
                        "status": .string("authenticated"),
                        "email": .string("agent@example.test"),
                    ]),
                    "checkedAt": .string("2026-07-31T12:00:00Z"),
                    "availability": .string("available"),
                    "models": .array([
                        .object([
                            "slug": .string("claude-sonnet-new"),
                            "name": .string("Claude Sonnet New"),
                            "shortName": .string("Sonnet New"),
                            "isCustom": .bool(false),
                            "isDefault": .bool(true),
                            "capabilities": .object([
                                "optionDescriptors": .array([
                                    .object([
                                        "id": .string("effort"),
                                        "label": .string("Effort"),
                                        "type": .string("select"),
                                        "currentValue": .string("ultrathink"),
                                        "options": .array([
                                            .object(["id": .string("low"), "label": .string("Low")]),
                                            .object([
                                                "id": .string("medium"),
                                                "label": .string("Medium"),
                                                "isDefault": .bool(true),
                                            ]),
                                            .object(["id": .string("high"), "label": .string("High")]),
                                            .object(["id": .string("xhigh"), "label": .string("Extra high")]),
                                            .object(["id": .string("ultrathink"), "label": .string("Ultrathink")]),
                                        ]),
                                    ]),
                                    .object([
                                        "id": .string("thinking"),
                                        "label": .string("Thinking"),
                                        "type": .string("boolean"),
                                        "currentValue": .bool(true),
                                    ]),
                                    .object([
                                        "id": .string("fastMode"),
                                        "label": .string("Fast mode"),
                                        "type": .string("boolean"),
                                        "currentValue": .bool(false),
                                    ]),
                                ])
                            ]),
                        ])
                    ]),
                ])
            ]),
            "settings": .object([
                "providers": .object([
                    "claudeAgent": .object(["enabled": .bool(true)])
                ]),
                "providerInstances": .object([
                    "claude-main": .object([
                        "driver": .string("claudeAgent"),
                        "displayName": .string("Claude Team"),
                        "accentColor": .string("#D97757"),
                        "enabled": .bool(true),
                        "environment": .array([
                            .object([
                                "name": .string("ANTHROPIC_API_KEY"),
                                "value": .string(""),
                                "sensitive": .bool(true),
                                "valueRedacted": .bool(true),
                            ])
                        ]),
                        "config": .object([
                            "binaryPath": .string("/opt/t3/claude")
                        ]),
                    ])
                ]),
            ]),
        ])
    }

    private static func liveGrokServerConfig() -> JSONValue {
        .object([
            "providers": .array([
                .object([
                    "instanceId": .string("grok"),
                    "driver": .string("grok"),
                    "requiresNewThreadForModelChange": .bool(true),
                    "enabled": .bool(true),
                    "installed": .bool(true),
                    "version": .string("1.0.0"),
                    "status": .string("ready"),
                    "auth": .object(["status": .string("authenticated")]),
                    "checkedAt": .string("2026-07-31T12:00:00Z"),
                    "models": .array([
                        .object([
                            "slug": .string("grok-old"),
                            "name": .string("Grok Old"),
                            "isCustom": .bool(false),
                            "isDefault": .bool(true),
                            "capabilities": .null,
                        ]),
                        .object([
                            "slug": .string("grok-build"),
                            "name": .string("Grok Build"),
                            "isCustom": .bool(false),
                            "capabilities": .null,
                        ]),
                    ]),
                ])
            ]),
            "settings": .object([
                "providers": .object([
                    "grok": .object(["enabled": .bool(true)])
                ]),
                "providerInstances": .object([:]),
            ]),
        ])
    }

    private static func sendMessageCommand() -> T3WorkspaceCommand {
        .sendMessage(
            taskID: "thread-1",
            text: "Continue with the native adapter",
            model: "gpt-5.6",
            reasoningEffort: .high,
            serviceTier: "priority",
            sandboxMode: .workspaceWrite,
            approvalPolicy: .onRequest,
            attachments: []
        )
    }

    private static func planMessageCommand(
        _ action: T3PlanAction
    ) -> T3WorkspaceCommand {
        .sendMessage(
            taskID: "thread-1",
            text: "Continue with this plan",
            model: "gpt-5.6",
            reasoningEffort: .high,
            serviceTier: "priority",
            sandboxMode: .readOnly,
            approvalPolicy: .onRequest,
            attachments: [],
            planAction: action
        )
    }

    private static func createTaskCommand(
        createWorktree: Bool = false
    ) -> T3WorkspaceCommand {
        .createTask(
            projectID: "project-1",
            prompt: "Implement the native adapter",
            model: "gpt-5.6",
            reasoningEffort: .high,
            serviceTier: "priority",
            sandboxMode: .workspaceWrite,
            approvalPolicy: .onRequest,
            baseBranch: createWorktree ? "main" : nil,
            createWorktree: createWorktree,
            attachments: []
        )
    }

    private static func profile() -> HostProfile {
        HostProfile(
            name: "T3",
            baseURL: URL(string: "https://t3.example.test")!,
            capabilities: T3ModelAdapter.capabilities,
            t3EnvironmentID: "t3-environment"
        )
    }

    private static func credential(for profile: HostProfile) -> PairingCredential {
        PairingCredential(
            profileID: profile.id,
            accessToken: "t3-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )
    }

    private static func response(
        for request: URLRequest,
        json: String,
        status: Int = 200
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }

    private static func shellJSON(
        includeCreatedThread: Bool = false,
        includeSecondThread: Bool = false
    ) -> String {
        let createdThread =
            includeCreatedThread
            ? """
            ,{
              "id":"00000000-0000-0000-0000-000000000002",
              "projectId":"project-1",
              "title":"Implement the native adapter",
              "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
              "runtimeMode":"approval-required",
              "branch":null,
              "worktreePath":null,
              "latestTurn":null,
              "createdAt":"2026-07-30T19:05:00Z",
              "updatedAt":"2026-07-30T19:05:00Z",
              "archivedAt":null,
              "session":{"status":"starting","activeTurnId":null,"lastError":null},
              "latestUserMessageAt":"2026-07-30T19:05:00Z",
              "hasPendingApprovals":false,
              "hasPendingUserInput":false,
              "hasActionableProposedPlan":false
            }
            """
            : ""
        let secondThread =
            includeSecondThread
            ? """
            ,{
              "id":"thread-2",
              "projectId":"project-1",
              "title":"Second thread",
              "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
              "runtimeMode":"approval-required",
              "branch":"main",
              "worktreePath":null,
              "latestTurn":null,
              "createdAt":"2026-07-30T19:10:00Z",
              "updatedAt":"2026-07-30T19:10:00Z",
              "archivedAt":null,
              "session":null,
              "latestUserMessageAt":"2026-07-30T19:10:00Z",
              "hasPendingApprovals":true,
              "hasPendingUserInput":true,
              "hasActionableProposedPlan":true
            }
            """
            : ""
        return """
            {
              "snapshotSequence":11,
              "projects":[{
                "id":"project-1",
                "title":"T3",
                "workspaceRoot":"/workspace/t3",
                "defaultModelSelection":{
                  "instanceId":"codex-main",
                  "model":"gpt-5.6",
                  "options":[{"id":"reasoningEffort","value":"medium"}]
                },
                "createdAt":"2026-07-30T18:00:00Z",
                "updatedAt":"2026-07-30T18:00:00Z"
              }],
              "threads":[{
                "id":"thread-1",
                "projectId":"project-1",
                "title":"Existing thread",
                "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
                "runtimeMode":"approval-required",
                "branch":"main",
                "worktreePath":null,
                "latestTurn":{
                  "turnId":"turn-1",
                  "state":"running",
                  "requestedAt":"2026-07-30T18:30:00Z",
                  "startedAt":"2026-07-30T18:30:01Z",
                  "completedAt":null,
                  "assistantMessageId":null
                },
                "createdAt":"2026-07-30T18:00:00Z",
                "updatedAt":"2026-07-30T18:30:01Z",
                "archivedAt":null,
                "session":{"status":"running","activeTurnId":"turn-1","lastError":null},
                "latestUserMessageAt":"2026-07-30T18:30:00Z",
                "hasPendingApprovals":false,
                "hasPendingUserInput":false,
                "hasActionableProposedPlan":false
              }\(createdThread)\(secondThread)],
              "updatedAt":"2026-07-30T19:05:00Z"
            }
            """
    }

    private static func threadJSON(
        threadID: String = "thread-1",
        includeStaleActiveTurn: Bool = false,
        trailingActivityJSON: String? = nil
    ) -> String {
        var json = """
            {
              "snapshotSequence":20,
              "thread":{
                "id":"thread-1",
                "projectId":"project-1",
                "title":"Existing thread",
                "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
                "runtimeMode":"approval-required",
                "branch":"main",
                "worktreePath":null,
                "latestTurn":null,
                "createdAt":"2026-07-30T18:00:00Z",
                "updatedAt":"2026-07-30T18:05:00Z",
                "archivedAt":null,
                "session":null,
                "messages":[
                  {
                    "id":"message-1",
                    "role":"user",
                    "text":"Please inspect this.",
                    "turnId":"turn-1",
                    "streaming":false,
                    "createdAt":"2026-07-30T18:01:00Z",
                    "updatedAt":"2026-07-30T18:01:00Z"
                  },
                  {
                    "id":"message-2",
                    "role":"assistant",
                    "text":"On it.",
                    "turnId":"turn-1",
                    "streaming":false,
                    "createdAt":"2026-07-30T18:01:01Z",
                    "updatedAt":"2026-07-30T18:01:01Z"
                  }
                ],
                "proposedPlans":[{
                  "id":"plan-1",
                  "turnId":"turn-1",
                  "planMarkdown":"1. Inspect\\n2. Implement",
                  "implementedAt":null,
                  "createdAt":"2026-07-30T18:02:00Z",
                  "updatedAt":"2026-07-30T18:02:00Z"
                }],
                "activities":[
                  {
                    "id":"approval-event",
                    "tone":"approval",
                    "kind":"approval.requested",
                    "summary":"Command approval requested",
                    "payload":{
                      "requestId":"approval-1",
                      "requestKind":"command",
                      "detail":"bun test"
                    },
                    "turnId":"turn-1",
                    "sequence":1,
                    "createdAt":"2026-07-30T18:03:00Z"
                  },
                  {
                    "id":"input-event",
                    "tone":"approval",
                    "kind":"user-input.requested",
                    "summary":"Input requested",
                    "payload":{
                      "requestId":"input-1",
                      "detail":"Which target?",
                      "questions":[{
                        "id":"target",
                        "header":"Target",
                        "question":"Which target?",
                        "options":[
                          {"label":"Simulator","description":"Run on iPad simulator"},
                          {"label":"Device","description":"Run on the connected iPad"}
                        ],
                        "multiSelect":true
                      }]
                    },
                    "turnId":"turn-1",
                    "sequence":2,
                    "createdAt":"2026-07-30T18:04:00Z"
                  }
                ]
              }
            }
            """
        if let trailingActivityJSON {
            var root = try! #require(
                JSONSerialization.jsonObject(with: Data(json.utf8))
                    as? [String: Any]
            )
            var thread = try! #require(root["thread"] as? [String: Any])
            var activities = try! #require(
                thread["activities"] as? [[String: Any]]
            )
            activities.append(
                try! #require(
                    JSONSerialization.jsonObject(with: Data(trailingActivityJSON.utf8))
                        as? [String: Any]
                ))
            thread["activities"] = activities
            root["thread"] = thread
            json = String(
                data: try! JSONSerialization.data(withJSONObject: root),
                encoding: .utf8
            )!
        }
        if includeStaleActiveTurn {
            json =
                json
                .replacingOccurrences(
                    of: #""latestTurn":null"#,
                    with: """
                        "latestTurn":{
                          "turnId":"turn-1",
                          "state":"running",
                          "requestedAt":"2026-07-30T18:30:00Z",
                          "startedAt":"2026-07-30T18:30:01Z",
                          "completedAt":null,
                          "assistantMessageId":null
                        }
                        """
                )
                .replacingOccurrences(
                    of: #""session":null"#,
                    with: """
                        "session":{
                          "status":"running",
                          "activeTurnId":"turn-1",
                          "lastError":null
                        }
                        """
                )
        }
        let suffix = threadID == "thread-1" ? "1" : "2"
        return
            json
            .replacingOccurrences(of: "thread-1", with: threadID)
            .replacingOccurrences(of: "approval-1", with: "approval-\(suffix)")
            .replacingOccurrences(of: "input-1", with: "input-\(suffix)")
    }

    private static func userInputResolvedActivityJSON() -> String {
        """
        {
          "id":"input-resolved-event",
          "tone":"approval",
          "kind":"user-input.resolved",
          "summary":"Input resolved",
          "payload":{"requestId":"input-1"},
          "turnId":"turn-1",
          "sequence":3,
          "createdAt":"2026-07-30T18:04:01Z"
        }
        """
    }

    private static func approvalResolvedActivityJSON() -> String {
        """
        {
          "id":"approval-resolved-event",
          "tone":"approval",
          "kind":"approval.resolved",
          "summary":"Approval resolved",
          "payload":{"requestId":"approval-1"},
          "turnId":"turn-1",
          "sequence":3,
          "createdAt":"2026-07-30T18:04:01Z"
        }
        """
    }

    private static func freeFormThreadJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(threadJSON().utf8)
            ) as! [String: Any]
        var thread = root["thread"] as! [String: Any]
        var activities = thread["activities"] as! [[String: Any]]
        let inputIndex = activities.firstIndex {
            $0["kind"] as? String == "user-input.requested"
        }!
        var input = activities[inputIndex]
        var payload = input["payload"] as! [String: Any]
        var questions = payload["questions"] as! [[String: Any]]
        questions[0]["options"] = []
        questions[0]["multiSelect"] = false
        payload["questions"] = questions
        input["payload"] = payload
        activities[inputIndex] = input
        thread["activities"] = activities
        root["thread"] = thread
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func completedShellJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(shellJSON().utf8)
            ) as! [String: Any]
        root["snapshotSequence"] = 21
        var threads = root["threads"] as! [[String: Any]]
        var thread = threads[0]
        var latestTurn = thread["latestTurn"] as! [String: Any]
        latestTurn["state"] = "completed"
        latestTurn["completedAt"] = "2026-07-30T18:31:00Z"
        latestTurn["assistantMessageId"] = "message-final"
        thread["latestTurn"] = latestTurn
        thread["session"] = NSNull()
        thread["updatedAt"] = "2026-07-30T18:31:00Z"
        threads[0] = thread
        root["threads"] = threads
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func planModeShellJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(shellJSON().utf8)
            ) as! [String: Any]
        var threads = root["threads"] as! [[String: Any]]
        threads[0]["interactionMode"] = "plan"
        root["threads"] = threads
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func actionablePlanThreadJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(threadJSON().utf8)
            ) as! [String: Any]
        var thread = root["thread"] as! [String: Any]
        thread["interactionMode"] = "plan"
        thread["latestTurn"] = [
            "turnId": "turn-1",
            "state": "completed",
            "requestedAt": "2026-07-30T18:01:00Z",
            "startedAt": "2026-07-30T18:01:01Z",
            "completedAt": "2026-07-30T18:05:00Z",
            "assistantMessageId": "message-2",
        ]
        thread["session"] = NSNull()
        thread["activities"] = []
        root["thread"] = thread
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func mixedProviderShellJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(shellJSON().utf8)
            ) as! [String: Any]
        var threads = root["threads"] as! [[String: Any]]
        var compatible = threads[0]
        compatible["id"] = "thread-codex-alt"
        compatible["title"] = "Another Codex model"
        compatible["modelSelection"] = [
            "instanceId": "codex-main",
            "model": "gpt-5.5",
            "options": [],
        ]
        var incompatible = threads[0]
        incompatible["id"] = "thread-claude"
        incompatible["title"] = "Claude task"
        incompatible["modelSelection"] = [
            "instanceId": "claude-main",
            "model": "claude-sonnet-4",
            "options": [],
        ]
        threads.append(compatible)
        threads.append(incompatible)
        root["threads"] = threads
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func alternateProjectDefaultShellJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(shellJSON().utf8)
            ) as! [String: Any]
        var projects = root["projects"] as! [[String: Any]]
        var selection = projects[0]["defaultModelSelection"] as! [String: Any]
        selection["model"] = "gpt-5.5"
        projects[0]["defaultModelSelection"] = selection
        root["projects"] = projects
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func duplicateModelProvidersShellJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(mixedProviderShellJSON().utf8)
            ) as! [String: Any]
        var threads = root["threads"] as! [[String: Any]]
        let index = threads.firstIndex {
            ($0["id"] as? String) == "thread-claude"
        }!
        var selection = threads[index]["modelSelection"] as! [String: Any]
        selection["model"] = "gpt-5.6"
        threads[index]["modelSelection"] = selection
        root["threads"] = threads
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func completedThreadJSON() -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(threadJSON().utf8)
            ) as! [String: Any]
        root["snapshotSequence"] = 22
        var thread = root["thread"] as! [String: Any]
        var messages = thread["messages"] as! [[String: Any]]
        messages.append([
            "id": "message-final",
            "role": "assistant",
            "text": "Final answer.",
            "turnId": "turn-1",
            "streaming": false,
            "createdAt": "2026-07-30T18:31:00Z",
            "updatedAt": "2026-07-30T18:31:00Z",
        ])
        thread["messages"] = messages
        thread["latestTurn"] = [
            "turnId": "turn-1",
            "state": "completed",
            "requestedAt": "2026-07-30T18:30:00Z",
            "startedAt": "2026-07-30T18:30:01Z",
            "completedAt": "2026-07-30T18:31:00Z",
            "assistantMessageId": "message-final",
        ]
        thread["session"] = NSNull()
        thread["updatedAt"] = "2026-07-30T18:31:00Z"
        root["thread"] = thread
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func approvalResponseFailedActivityJSON(
        detail: String = "No active provider session is bound to this thread."
    ) -> String {
        """
        {
          "id":"approval-response-failed-event",
          "tone":"error",
          "kind":"provider.approval.respond.failed",
          "summary":"Provider approval response failed",
          "payload":{
            "requestId":"approval-1",
            "detail":"\(detail)"
          },
          "turnId":"turn-1",
          "sequence":3,
          "createdAt":"2026-07-30T18:04:01Z"
        }
        """
    }

    private static func userInputResponseFailedActivityJSON(
        detail: String
    ) -> String {
        """
        {
          "id":"user-input-response-failed-event",
          "tone":"error",
          "kind":"provider.user-input.respond.failed",
          "summary":"Provider user input response failed",
          "payload":{
            "requestId":"input-1",
            "detail":"\(detail)"
          },
          "turnId":"turn-1",
          "sequence":3,
          "createdAt":"2026-07-30T18:04:01Z"
        }
        """
    }

    private static func fullSnapshotJSON() -> String {
        """
        {
          "snapshotSequence":24,
          "projects":[{
            "id":"project-1",
            "title":"T3",
            "workspaceRoot":"/workspace/t3",
            "defaultModelSelection":{
              "instanceId":"codex-main",
              "model":"gpt-5.6",
              "options":[{"id":"reasoningEffort","value":"medium"}]
            },
            "createdAt":"2026-07-30T18:00:00Z",
            "updatedAt":"2026-07-30T18:00:00Z",
            "deletedAt":null
          }],
          "threads":[
            {
              "id":"thread-1",
              "projectId":"project-1",
              "title":"Existing thread",
              "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
              "runtimeMode":"approval-required",
              "branch":"main",
              "worktreePath":null,
              "latestTurn":{
                "turnId":"turn-1",
                "state":"running",
                "requestedAt":"2026-07-30T18:30:00Z",
                "startedAt":"2026-07-30T18:30:01Z",
                "completedAt":null,
                "assistantMessageId":null
              },
              "createdAt":"2026-07-30T18:00:00Z",
              "updatedAt":"2026-07-30T18:30:01Z",
              "archivedAt":null,
              "deletedAt":null,
              "session":{"status":"running","activeTurnId":"turn-1","lastError":null},
              "messages":[],
              "proposedPlans":[],
              "activities":[]
            },
            {
              "id":"thread-archived",
              "projectId":"project-1",
              "title":"Archived thread",
              "modelSelection":{"instanceId":"codex-main","model":"gpt-5.6","options":[]},
              "runtimeMode":"approval-required",
              "branch":"main",
              "worktreePath":null,
              "latestTurn":{
                "turnId":"turn-archived",
                "state":"completed",
                "requestedAt":"2026-07-29T18:30:00Z",
                "startedAt":"2026-07-29T18:30:01Z",
                "completedAt":"2026-07-29T18:31:00Z",
                "assistantMessageId":"message-archived"
              },
              "createdAt":"2026-07-29T18:00:00Z",
              "updatedAt":"2026-07-29T18:31:00Z",
              "archivedAt":"2026-07-30T08:00:00Z",
              "deletedAt":null,
              "session":null,
              "messages":[],
              "proposedPlans":[],
              "activities":[]
            }
          ],
          "updatedAt":"2026-07-30T19:20:00Z"
        }
        """
    }
}

private final class T3NetworkPathStub: NetworkPathObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<Bool>.Continuation?
    private var bufferedValues: [Bool] = []

    func updates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let buffered = lock.withLock {
                self.continuation = continuation
                defer { bufferedValues.removeAll() }
                return bufferedValues
            }
            buffered.forEach { continuation.yield($0) }
        }
    }

    func emit(_ available: Bool) {
        let continuation = lock.withLock { () -> AsyncStream<Bool>.Continuation? in
            guard let continuation else {
                bufferedValues.append(available)
                return nil
            }
            return continuation
        }
        continuation?.yield(available)
    }
}

private actor T3OfflineStartupTransport {
    private let shellJSON: String
    private var firstRequestStarted = false
    private var firstRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstRequestFailure: CheckedContinuation<Void, Never>?
    private(set) var requestCount = 0

    init(shellJSON: String) {
        self.shellJSON = shellJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        requestCount += 1
        if requestCount == 1 {
            firstRequestStarted = true
            let waiters = firstRequestWaiters
            firstRequestWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                firstRequestFailure = continuation
            }
            throw URLError(.notConnectedToInternet)
        }
        return Self.response(request: request, json: shellJSON)
    }

    func waitForFirstRequest() async {
        guard !firstRequestStarted else { return }
        await withCheckedContinuation { continuation in
            firstRequestWaiters.append(continuation)
        }
    }

    func failFirstRequest() {
        firstRequestFailure?.resume()
        firstRequestFailure = nil
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3OfflineStartupAuthTransport {
    private var shellRequestStarted = false
    private var shellRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var shellRequestRelease: CheckedContinuation<Void, Never>?
    private(set) var requestCount = 0

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#,
                status: 200
            )
        }
        requestCount += 1
        shellRequestStarted = true
        let waiters = shellRequestWaiters
        shellRequestWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            shellRequestRelease = continuation
        }
        return Self.response(
            request: request,
            json: #"{"message":"bearer rejected"}"#,
            status: 401
        )
    }

    func waitForShellRequest() async {
        guard !shellRequestStarted else { return }
        await withCheckedContinuation { continuation in
            shellRequestWaiters.append(continuation)
        }
    }

    func rejectShellRequest() {
        shellRequestRelease?.resume()
        shellRequestRelease = nil
    }

    private static func response(
        request: URLRequest,
        json: String,
        status: Int
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3OfflinePollTransport {
    private let shellJSON: String
    private var pollRequestStarted = false
    private var pollRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var pollRequestFailure: CheckedContinuation<Void, Never>?
    private(set) var requestCount = 0

    init(shellJSON: String) {
        self.shellJSON = shellJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        requestCount += 1
        if requestCount == 2 {
            pollRequestStarted = true
            let waiters = pollRequestWaiters
            pollRequestWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                pollRequestFailure = continuation
            }
            throw URLError(.notConnectedToInternet)
        }
        return Self.response(request: request, json: shellJSON)
    }

    func waitForPollRequest() async {
        guard !pollRequestStarted else { return }
        await withCheckedContinuation { continuation in
            pollRequestWaiters.append(continuation)
        }
    }

    func failPollRequest() {
        pollRequestFailure?.resume()
        pollRequestFailure = nil
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3CoalescedDetailTransport {
    private let shellJSON: String
    private let threadJSON: String
    private var detailRequestStarted = false
    private var detailRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var detailRequestRelease: CheckedContinuation<Void, Never>?
    private(set) var detailRequestCount = 0

    init(shellJSON: String, threadJSON: String) {
        self.shellJSON = shellJSON
        self.threadJSON = threadJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return (
                Data(#"{"environmentId":"t3-environment"}"#.utf8),
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
            )
        }
        let isDetail = request.url?.path == "/api/orchestration/threads/thread-1"
        if isDetail {
            detailRequestCount += 1
            detailRequestStarted = true
            let waiters = detailRequestWaiters
            detailRequestWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                detailRequestRelease = continuation
            }
        }
        return (
            Data((isDetail ? threadJSON : shellJSON).utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }

    func waitForDetailRequest() async {
        guard !detailRequestStarted else { return }
        await withCheckedContinuation { continuation in
            detailRequestWaiters.append(continuation)
        }
    }

    func releaseDetailRequest() {
        detailRequestRelease?.resume()
        detailRequestRelease = nil
    }
}

private actor T3CrossSessionTransport {
    private let shellA: String
    private let shellB: String
    private var environmentAShellStarted = false
    private var environmentAShellWaiters: [CheckedContinuation<Void, Never>] = []
    private var environmentAShellRelease: CheckedContinuation<Void, Never>?
    private(set) var authorizationHosts: [String] = []

    init(shellA: String, shellB: String) {
        self.shellA = shellA
        self.shellB = shellB
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        let host = request.url?.host ?? ""
        if request.url?.path == "/.well-known/t3/environment" {
            let environmentID =
                host == "a.example.test"
                ? "environment-a"
                : "environment-b"
            return Self.response(
                request: request,
                json: #"{"environmentId":"\#(environmentID)"}"#
            )
        }
        if request.value(forHTTPHeaderField: "Authorization") != nil {
            authorizationHosts.append(host)
        }
        if host == "a.example.test",
            request.url?.path == "/api/orchestration/shell"
        {
            environmentAShellStarted = true
            let waiters = environmentAShellWaiters
            environmentAShellWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                environmentAShellRelease = continuation
            }
        }
        return Self.response(
            request: request,
            json: host == "a.example.test" ? shellA : shellB
        )
    }

    func waitForEnvironmentAShell() async {
        guard !environmentAShellStarted else { return }
        await withCheckedContinuation { continuation in
            environmentAShellWaiters.append(continuation)
        }
    }

    func releaseEnvironmentAShell() {
        environmentAShellRelease?.resume()
        environmentAShellRelease = nil
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3AcceptedLostDispatchTransport {
    enum Loss: Equatable {
        case threadCreate
        case existingTurnStart
    }

    private let loss: Loss
    private let shellJSON: String
    private let threadJSON: String
    private var createdThreadID: String?
    private var acceptedMessageID: String?
    private(set) var commands: [JSONValue] = []
    private(set) var commandBodies: [Data] = []

    init(loss: Loss, shellJSON: String, threadJSON: String) {
        self.loss = loss
        self.shellJSON = shellJSON
        self.threadJSON = threadJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        if request.httpMethod == "POST" {
            let body = request.httpBody ?? Data()
            let command = try JSONDecoder().decode(JSONValue.self, from: body)
            commands.append(command)
            commandBodies.append(body)
            let type = command["type"]?.stringValue
            if loss == .threadCreate, type == "thread.create" {
                createdThreadID = command["threadId"]?.stringValue
                throw URLError(.networkConnectionLost)
            }
            if loss == .existingTurnStart, type == "thread.turn.start" {
                acceptedMessageID = command["message"]?["messageId"]?.stringValue
                throw URLError(.networkConnectionLost)
            }
            return Self.response(request: request, json: #"{"sequence":23}"#)
        }

        let projectedThreadID =
            createdThreadID
            ?? (loss == .existingTurnStart ? "thread-1" : nil)
        if let projectedThreadID,
            request.url?.path
                == "/api/orchestration/threads/\(projectedThreadID)"
        {
            return Self.response(
                request: request,
                json: acceptedThreadJSON(threadID: projectedThreadID)
            )
        }
        return Self.response(request: request, json: shellJSON)
    }

    private func acceptedThreadJSON(threadID: String) -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(threadJSON.utf8)
            ) as! [String: Any]
        root["snapshotSequence"] = 22
        var thread = root["thread"] as! [String: Any]
        thread["id"] = threadID
        if loss == .threadCreate {
            thread["title"] = "Implement the native adapter"
        }
        if let acceptedMessageID {
            var messages = thread["messages"] as! [[String: Any]]
            messages.append([
                "id": acceptedMessageID,
                "role": "user",
                "text": "Continue with the native adapter",
                "turnId": "accepted-turn",
                "streaming": false,
                "createdAt": "2026-07-30T19:05:00Z",
                "updatedAt": "2026-07-30T19:05:00Z",
            ])
            thread["messages"] = messages
            thread["latestTurn"] = [
                "turnId": "accepted-turn",
                "state": "running",
                "requestedAt": "2026-07-30T19:05:00Z",
                "startedAt": "2026-07-30T19:05:01Z",
                "completedAt": NSNull(),
                "assistantMessageId": NSNull(),
            ]
            thread["session"] = [
                "status": "running",
                "activeTurnId": "accepted-turn",
                "lastError": NSNull(),
            ]
        }
        root["thread"] = thread
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3ProjectionRaceTransport {
    private let initialShellJSON: String
    private let newerShellJSON: String
    private let staleThreadJSON: String
    private let freshThreadJSON: String
    private var shellRequestCount = 0
    private var firstDetailStarted = false
    private var firstDetailWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstDetailRelease: CheckedContinuation<Void, Never>?
    private var newerShellStarted = false
    private var newerShellWaiters: [CheckedContinuation<Void, Never>] = []
    private var newerShellRelease: CheckedContinuation<Void, Never>?
    private(set) var detailRequestCount = 0
    private(set) var commands: [JSONValue] = []

    init(
        initialShellJSON: String,
        newerShellJSON: String,
        staleThreadJSON: String,
        freshThreadJSON: String
    ) {
        self.initialShellJSON = initialShellJSON
        self.newerShellJSON = newerShellJSON
        self.staleThreadJSON = staleThreadJSON
        self.freshThreadJSON = freshThreadJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        if request.httpMethod == "POST" {
            let command = try JSONDecoder().decode(
                JSONValue.self,
                from: request.httpBody ?? Data()
            )
            commands.append(command)
            return Self.response(request: request, json: #"{"sequence":23}"#)
        }
        if request.url?.path == "/api/orchestration/threads/thread-1" {
            detailRequestCount += 1
            if detailRequestCount == 1 {
                firstDetailStarted = true
                let waiters = firstDetailWaiters
                firstDetailWaiters.removeAll()
                waiters.forEach { $0.resume() }
                await withCheckedContinuation { continuation in
                    firstDetailRelease = continuation
                }
                return Self.response(request: request, json: staleThreadJSON)
            }
            return Self.response(request: request, json: freshThreadJSON)
        }
        if request.url?.path == "/api/orchestration/shell" {
            shellRequestCount += 1
            if shellRequestCount == 1 {
                return Self.response(request: request, json: initialShellJSON)
            }
            if shellRequestCount == 2 {
                newerShellStarted = true
                let waiters = newerShellWaiters
                newerShellWaiters.removeAll()
                waiters.forEach { $0.resume() }
                await withCheckedContinuation { continuation in
                    newerShellRelease = continuation
                }
            }
            return Self.response(request: request, json: newerShellJSON)
        }
        return Self.response(request: request, json: newerShellJSON)
    }

    func waitForFirstDetailRequest() async {
        guard !firstDetailStarted else { return }
        await withCheckedContinuation { continuation in
            firstDetailWaiters.append(continuation)
        }
    }

    func releaseFirstDetailRequest() {
        firstDetailRelease?.resume()
        firstDetailRelease = nil
    }

    func waitForNewerShellRequest() async {
        guard !newerShellStarted else { return }
        await withCheckedContinuation { continuation in
            newerShellWaiters.append(continuation)
        }
    }

    func releaseNewerShellRequest() {
        newerShellRelease?.resume()
        newerShellRelease = nil
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3ConcurrentAuthTransport {
    private let shellJSON: String
    private let threadJSON: String
    private var detailStarted = false
    private var detailWaiters: [CheckedContinuation<Void, Never>] = []
    private var detailRelease: CheckedContinuation<Void, Never>?

    init(shellJSON: String, threadJSON: String) {
        self.shellJSON = shellJSON
        self.threadJSON = threadJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        if request.httpMethod == "POST" {
            return Self.response(
                request: request,
                json: #"{"message":"bearer rejected"}"#,
                status: 403
            )
        }
        if request.url?.path == "/api/orchestration/threads/thread-1" {
            detailStarted = true
            let waiters = detailWaiters
            detailWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                detailRelease = continuation
            }
            return Self.response(request: request, json: threadJSON)
        }
        return Self.response(request: request, json: shellJSON)
    }

    func waitForDetailRequest() async {
        guard !detailStarted else { return }
        await withCheckedContinuation { continuation in
            detailWaiters.append(continuation)
        }
    }

    func releaseDetailRequest() {
        detailRelease?.resume()
        detailRelease = nil
    }

    private static func response(
        request: URLRequest,
        json: String,
        status: Int = 200
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3AcceptedLostStartTransport {
    private let shellJSON: String
    private let threadJSON: String
    private var createdThreadID: String?
    private var acceptedMessageID: String?
    private(set) var commandTypes: [String] = []

    init(shellJSON: String, threadJSON: String) {
        self.shellJSON = shellJSON
        self.threadJSON = threadJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path == "/.well-known/t3/environment" {
            return Self.response(
                request: request,
                json: #"{"environmentId":"t3-environment"}"#
            )
        }
        if request.httpMethod == "POST" {
            let command = try JSONDecoder().decode(
                JSONValue.self,
                from: request.httpBody ?? Data()
            )
            let type = command["type"]?.stringValue ?? ""
            commandTypes.append(type)
            if type == "thread.create" {
                createdThreadID = command["threadId"]?.stringValue
                return Self.response(request: request, json: #"{"sequence":12}"#)
            }
            if type == "thread.turn.start" {
                acceptedMessageID = command["message"]?["messageId"]?.stringValue
                throw URLError(.networkConnectionLost)
            }
            return Self.response(request: request, json: #"{"sequence":13}"#)
        }
        if let createdThreadID,
            request.url?.path == "/api/orchestration/threads/\(createdThreadID)"
        {
            return Self.response(
                request: request,
                json: acceptedThreadJSON(threadID: createdThreadID)
            )
        }
        return Self.response(request: request, json: shellJSON)
    }

    private func acceptedThreadJSON(threadID: String) -> String {
        var root =
            try! JSONSerialization.jsonObject(
                with: Data(threadJSON.utf8)
            ) as! [String: Any]
        var thread = root["thread"] as! [String: Any]
        thread["id"] = threadID
        thread["title"] = "Implement the native adapter"
        var messages = thread["messages"] as! [[String: Any]]
        messages.append([
            "id": acceptedMessageID ?? "accepted-message",
            "role": "user",
            "text": "Implement the native adapter",
            "turnId": "accepted-turn",
            "streaming": false,
            "createdAt": "2026-07-30T19:05:00Z",
            "updatedAt": "2026-07-30T19:05:00Z",
        ])
        thread["messages"] = messages
        thread["latestTurn"] = [
            "turnId": "accepted-turn",
            "state": "running",
            "requestedAt": "2026-07-30T19:05:00Z",
            "startedAt": "2026-07-30T19:05:01Z",
            "completedAt": NSNull(),
            "assistantMessageId": NSNull(),
        ]
        thread["session"] = [
            "status": "running",
            "activeTurnId": "accepted-turn",
            "lastError": NSNull(),
        ]
        root["thread"] = thread
        return String(
            data: try! JSONSerialization.data(withJSONObject: root),
            encoding: .utf8
        )!
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private actor T3CompositeSwitchTransport {
    private let shellJSON: String
    private var environmentAPostStarted = false
    private var environmentAPostWaiters: [CheckedContinuation<Void, Never>] = []
    private var environmentAPostRelease: CheckedContinuation<Void, Never>?
    private(set) var postHosts: [String] = []

    init(shellJSON: String) {
        self.shellJSON = shellJSON
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        let host = request.url?.host ?? ""
        if request.url?.path == "/.well-known/t3/environment" {
            let environmentID =
                host == "a.example.test"
                ? "environment-a"
                : "environment-b"
            return Self.response(
                request: request,
                json: #"{"environmentId":"\#(environmentID)"}"#
            )
        }
        if request.httpMethod == "POST" {
            postHosts.append(host)
            if host == "a.example.test", !environmentAPostStarted {
                environmentAPostStarted = true
                let waiters = environmentAPostWaiters
                environmentAPostWaiters.removeAll()
                waiters.forEach { $0.resume() }
                await withCheckedContinuation { continuation in
                    environmentAPostRelease = continuation
                }
            }
            return Self.response(request: request, json: #"{"sequence":12}"#)
        }
        return Self.response(request: request, json: shellJSON)
    }

    func waitForEnvironmentAPost() async {
        guard !environmentAPostStarted else { return }
        await withCheckedContinuation { continuation in
            environmentAPostWaiters.append(continuation)
        }
    }

    func releaseEnvironmentAPost() {
        environmentAPostRelease?.resume()
        environmentAPostRelease = nil
    }

    private static func response(
        request: URLRequest,
        json: String
    ) -> (Data, URLResponse) {
        (
            Data(json.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }
}

private final class T3HTTPStub: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Int) throws -> (Data, URLResponse)

    private let lock = NSLock()
    private let handler: Handler
    private let environmentID: String
    private let descriptorJSON: String?
    private var captured: [URLRequest] = []
    private var handledRequestCount = 0

    init(
        environmentID: String = "t3-environment",
        descriptorJSON: String? = nil,
        handler: @escaping Handler
    ) {
        self.environmentID = environmentID
        self.descriptorJSON = descriptorJSON
        self.handler = handler
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        let isDescriptor =
            request.url?.path == "/.well-known/t3/environment"
        let index: Int = lock.withLock {
            captured.append(request)
            if !isDescriptor {
                handledRequestCount += 1
            }
            return handledRequestCount
        }
        if isDescriptor {
            let json =
                descriptorJSON
                ?? #"{"environmentId":"\#(environmentID)"}"#
            return (
                Data(json.utf8),
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
            )
        }
        return try handler(request, index)
    }

    func requests() -> [URLRequest] {
        lock.withLock { captured }
    }
}

private struct T3RPCCall: Sendable {
    var tag: String
    var payload: JSONValue
}

private final class T3ReviewResponseState: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 1

    func advance() {
        lock.withLock { generation += 1 }
    }

    func response() -> JSONValue {
        let value = lock.withLock { generation }
        return .object([
            "cwd": .string("/workspace/t3"),
            "generatedAt": .string("2026-07-31T12:00:0\(value)Z"),
            "sources": .array([
                .object([
                    "id": .string("working-tree"),
                    "kind": .string("working-tree"),
                    "title": .string("Dirty worktree"),
                    "baseRef": .string("HEAD"),
                    "headRef": .null,
                    "diff": .string(
                        "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-old\n+new-\(value)\n"
                    ),
                    "diffHash": .string("review-hash-\(value)"),
                    "truncated": .bool(false),
                ])
            ]),
        ])
    }
}

private struct T3RPCStubSubscription: Sendable {
    var id: Int
    var tag: String
    var payload: JSONValue
    var onValue: @Sendable (JSONValue) async -> Void
    var onTermination: @Sendable (T3RPCError?) async -> Void
}

private actor T3RPCStub: T3RPCServicing {
    typealias DynamicResponse = @Sendable (String, JSONValue) -> JSONValue?

    private let responses: [String: JSONValue]
    private let dynamicResponse: DynamicResponse?
    private var recordedCalls: [T3RPCCall] = []
    private var subscriptions: [Int: T3RPCStubSubscription] = [:]
    private var subscriptionHistory: [Int: T3RPCStubSubscription] = [:]
    private var nextSubscriptionID = 100
    private var cancelled: [Int] = []

    init(
        responses: [String: JSONValue],
        dynamicResponse: DynamicResponse? = nil
    ) {
        self.responses = responses
        self.dynamicResponse = dynamicResponse
    }

    func connect(baseURL: URL, bearerToken: String) async throws {
        _ = baseURL
        _ = bearerToken
    }

    func disconnect() async {
        let active = subscriptions.values
        subscriptions.removeAll()
        for subscription in active {
            await subscription.onTermination(.disconnected)
        }
    }

    func request(tag: String, payload: JSONValue) async throws -> JSONValue {
        recordedCalls.append(T3RPCCall(tag: tag, payload: payload))
        if let dynamic = dynamicResponse?(tag, payload) { return dynamic }
        guard let response = responses[tag] else {
            throw T3RPCError.remote("Missing test response for \(tag)")
        }
        return response
    }

    func subscribe(
        tag: String,
        payload: JSONValue,
        onValue: @escaping @Sendable (JSONValue) async -> Void,
        onTermination: @escaping @Sendable (T3RPCError?) async -> Void
    ) async throws -> Int {
        let id = nextSubscriptionID
        nextSubscriptionID += 1
        subscriptions[id] = T3RPCStubSubscription(
            id: id,
            tag: tag,
            payload: payload,
            onValue: onValue,
            onTermination: onTermination
        )
        subscriptionHistory[id] = subscriptions[id]
        return id
    }

    func cancelSubscription(_ requestID: Int) async {
        guard let subscription = subscriptions.removeValue(forKey: requestID) else { return }
        cancelled.append(requestID)
        await subscription.onTermination(nil)
    }

    func emit(subscriptionID: Int, value: JSONValue) async {
        await subscriptions[subscriptionID]?.onValue(value)
    }

    func fireRetiredTermination(
        subscriptionID: Int,
        error: T3RPCError?
    ) async {
        await subscriptionHistory[subscriptionID]?.onTermination(error)
    }

    func firstSubscription(tag: String? = nil) -> T3RPCStubSubscription? {
        subscriptions.values
            .filter { tag == nil || $0.tag == tag }
            .sorted { $0.id < $1.id }
            .first
    }

    func activeSubscriptionIDs() -> [Int] {
        subscriptions.keys.sorted()
    }

    func calls() -> [T3RPCCall] {
        recordedCalls
    }

    func cancelledSubscriptions() -> [Int] {
        cancelled
    }
}
