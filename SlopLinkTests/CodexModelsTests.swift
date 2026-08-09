import Foundation
import Testing
import UIKit

@testable import SlopLink

struct CodexModelsTests {
    @Test func splitPaneResizeAffordanceOnlyActivatesNearItsDivider() {
        let bounds = CGRect(x: 0, y: 0, width: 288, height: 1_024)
        #expect(
            SplitPaneResizeEdge.trailing.pointerRegion(in: bounds, hotZone: 16)
                == CGRect(x: 272, y: 0, width: 16, height: 1_024)
        )
        #expect(
            SplitPaneResizeEdge.leading.pointerRegion(in: bounds, hotZone: 16)
                == CGRect(x: 0, y: 0, width: 16, height: 1_024)
        )
        #expect(
            SplitPaneResizeEdge.trailing.pointerRegion(in: bounds, hotZone: 400)
                == bounds
        )
        #expect(
            SplitPaneResizeEdge.leading.pointerRegion(in: bounds, hotZone: -1)
                == CGRect(x: 0, y: 0, width: 0, height: 1_024)
        )
    }

    @Test func modelVisualFamiliesUseExactCatalogTokensAndPreferTheIdentifier() {
        #expect(
            ModelVisualFamily(modelIdentifier: "gpt-5.6-sol", displayName: "5.6 Terra") == .sol
        )
        #expect(
            ModelVisualFamily(modelIdentifier: "gpt-5.6-terra", displayName: "5.6 Terra") == .terra
        )
        #expect(
            ModelVisualFamily(modelIdentifier: "gpt-5.6-luna", displayName: "5.6 Luna") == .luna
        )
        #expect(
            ModelVisualFamily(modelIdentifier: "gpt-5.7", displayName: "5.7 Luna") == .luna
        )
        #expect(
            ModelVisualFamily(modelIdentifier: "solution-preview", displayName: "Lunar") == .generic
        )
    }

    @Test func nonCodexHarnessesNeverAdoptCodexModelEffects() {
        #expect(
            ModelVisualFamily(
                providerDriver: "claudeAgent",
                modelIdentifier: "gpt-5.6-sol",
                displayName: "Sol"
            ) == .claude
        )
        #expect(
            ModelVisualFamily(
                providerDriver: "cursor",
                modelIdentifier: "terra",
                displayName: "Luna"
            ) == .cursor
        )
        #expect(
            ModelVisualFamily(
                providerDriver: "grok",
                modelIdentifier: "sol",
                displayName: nil
            ) == .grok
        )
        #expect(
            ModelVisualFamily(
                providerDriver: "opencode",
                modelIdentifier: "luna",
                displayName: nil
            ) == .openCode
        )
    }

    @Test func hostEndpointKeepsIdentityWithoutDisplayingCredentials() throws {
        let profile = HostProfile(
            name: "Studio Host",
            baseURL: try #require(URL(string: "https://user:secret@host.test:8443/team?token=hidden#fragment"))
        )

        #expect(profile.displayEndpoint == "https://host.test:8443/team")
        #expect(!profile.displayEndpoint.contains("secret"))
        #expect(!profile.displayEndpoint.contains("hidden"))
    }

    @Test func composerChoicesHaveDistinctActiveIcons() {
        let sandboxIcons = SandboxMode.allCases.map(\.systemImage)
        let approvalIcons = CodexApprovalPolicy.allCases.map(\.systemImage)
        let permissionIcons = ComposerPermissionMode.allCases.map(\.systemImage)
        let reasoningIcons = ReasoningEffort.allCases.map(\.systemImage)

        #expect(Set(sandboxIcons).count == sandboxIcons.count)
        #expect(Set(approvalIcons).count == approvalIcons.count)
        #expect(Set(permissionIcons).count == permissionIcons.count)
        #expect(Set(reasoningIcons).count == reasoningIcons.count)
        #expect(sandboxIcons.allSatisfy { UIImage(systemName: $0) != nil })
        #expect(approvalIcons.allSatisfy { UIImage(systemName: $0) != nil })
        #expect(permissionIcons.allSatisfy { UIImage(systemName: $0) != nil })
        #expect(reasoningIcons.allSatisfy { UIImage(systemName: $0) != nil })
        #expect(CodexApprovalPolicy.never.systemImage == "exclamationmark.triangle.fill")
        #expect(ComposerPermissionMode.askForApproval.sandboxMode == .workspaceWrite)
        #expect(ComposerPermissionMode.askForApproval.approvalPolicy == .onRequest)
        #expect(ComposerPermissionMode.approveForMe.approvalPolicy == .untrusted)
        #expect(ComposerPermissionMode.supervised.sandboxMode == .readOnly)
        #expect(ComposerPermissionMode.supervised.approvalPolicy == .onRequest)
        #expect(ComposerPermissionMode.autoAcceptEdits.sandboxMode == .workspaceWrite)
        #expect(ComposerPermissionMode.autoAcceptEdits.approvalPolicy == .onRequest)
        #expect(ComposerPermissionMode.automatic.approvalPolicy == .untrusted)
        #expect(ComposerPermissionMode.fullAccess.sandboxMode == .dangerFullAccess)
        #expect(ComposerPermissionMode.fullAccess.approvalPolicy == .never)
        #expect(ComposerPermissionMode.custom.sandboxMode == nil)
        #expect(ComposerPermissionMode.custom.approvalPolicy == nil)
    }

    @Test func forkProvenanceDoesNotMakeATaskASubagent() throws {
        var task = try #require(DemoContent.tasks().first)
        task.forkedFromTaskID = "thread-source"

        #expect(task.isRelatedTask)
        #expect(!task.isSubagent)
    }

    @Test func sourceIdentityKeepsDuplicateBasenamesFromDifferentPaths() {
        let source = InspectorSource(
            itemID: "message-1",
            index: 0,
            reference: InspectorSourceReference(
                kind: "file",
                title: "config.json",
                path: "/src/config.json",
                url: nil
            )
        )
        let testFixture = InspectorSource(
            itemID: "message-1",
            index: 1,
            reference: InspectorSourceReference(
                kind: "file",
                title: "config.json",
                path: "/tests/config.json",
                url: nil
            )
        )
        let caseDistinctSource = InspectorSource(
            itemID: "message-1",
            index: 2,
            reference: InspectorSourceReference(
                kind: "file",
                title: "config.json",
                path: "/src/Config.json",
                url: nil
            )
        )

        #expect(source.deduplicationKey != testFixture.deduplicationKey)
        #expect(source.deduplicationKey != caseDistinctSource.deduplicationKey)
    }
}
