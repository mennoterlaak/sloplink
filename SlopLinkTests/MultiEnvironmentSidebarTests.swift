import Foundation
import Testing

@testable import SlopLink

struct MultiEnvironmentSidebarTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let studioProfileID = UUID(
        uuidString: "9B0C77B2-34FD-48B8-9357-AE028E360101"
    )!
    private let labProfileID = UUID(
        uuidString: "9B0C77B2-34FD-48B8-9357-AE028E360102"
    )!

    @Test func duplicateRawProjectAndThreadIDsRemainDistinctScopedRows() {
        let studio = thread(
            profileID: studioProfileID,
            environmentName: "Studio",
            capabilities: HostCapabilities(
                supportsThreadSettlement: true,
                supportsThreadSnooze: true
            )
        )
        let lab = thread(
            profileID: labProfileID,
            environmentName: "Lab",
            capabilities: HostCapabilities(
                supportsThreadSettlement: false,
                supportsThreadSnooze: false
            )
        )

        let studioProject = ScopedEnvironmentProject(
            profileID: studio.profileID,
            environmentName: studio.environmentName,
            project: studio.project,
            tasks: [studio.task],
            capabilities: studio.capabilities
        )
        let labProject = ScopedEnvironmentProject(
            profileID: lab.profileID,
            environmentName: lab.environmentName,
            project: lab.project,
            tasks: [lab.task],
            capabilities: lab.capabilities
        )
        let layout = SidebarThreadListV2Layout(
            threads: [studio, lab],
            now: now
        )

        #expect(studio.project.id == lab.project.id)
        #expect(studio.task.id == lab.task.id)
        #expect(studioProject.id != labProject.id)
        #expect(layout.items.count == 2)
        #expect(Set(layout.items.map(\.id)).count == 2)
        #expect(
            Set(layout.items.compactMap(\.profileID))
                == Set([
                    studioProfileID,
                    labProfileID,
                ]))
        #expect(layout.items.allSatisfy { $0.task.id == "thread-shared" })
        #expect(
            layout.items.contains {
                $0.id
                    == ScopedEnvironmentThread.identifier(
                        profileID: studioProfileID,
                        threadID: "thread-shared"
                    )
            })
        #expect(
            layout.items.contains {
                $0.id
                    == ScopedEnvironmentThread.identifier(
                        profileID: labProfileID,
                        threadID: "thread-shared"
                    )
            })
    }

    @Test func settlementClassificationAndActionsUseTheOwningEnvironmentCapabilities() throws {
        var studio = thread(
            profileID: studioProfileID,
            environmentName: "Studio",
            capabilities: HostCapabilities(
                supportsThreadSettlement: true,
                supportsThreadSnooze: true
            )
        )
        studio.task.settledOverride = "settled"

        var lab = thread(
            profileID: labProfileID,
            environmentName: "Lab",
            capabilities: HostCapabilities(
                supportsThreadSettlement: false,
                supportsThreadSnooze: false
            )
        )
        lab.task.settledOverride = "settled"

        let layout = SidebarThreadListV2Layout(
            threads: [studio, lab],
            now: now
        )
        let studioItem = try #require(
            layout.items.first {
                $0.profileID == studioProfileID
            })
        let labItem = try #require(
            layout.items.first {
                $0.profileID == labProfileID
            })
        let studioActions = SidebarThreadListV2RowActions(
            task: studio.task,
            variant: studioItem.variant,
            supportsSettlement: studio.capabilities.supportsThreadSettlement == true,
            now: now
        )
        let labActions = SidebarThreadListV2RowActions(
            task: lab.task,
            variant: labItem.variant,
            supportsSettlement: lab.capabilities.supportsThreadSettlement == true,
            now: now
        )

        #expect(studioItem.variant == .settled)
        #expect(labItem.variant == .active)
        #expect(studioActions.primaryAction == .unsettle)
        #expect(labActions.primaryAction == .archive)
    }

    @Test func snoozeVisibilityUsesTheOwningEnvironmentCapabilities() throws {
        var studio = thread(
            profileID: studioProfileID,
            environmentName: "Studio",
            capabilities: HostCapabilities(
                supportsThreadSettlement: true,
                supportsThreadSnooze: true
            )
        )
        studio.task.snoozedAt = now.addingTimeInterval(-60)
        studio.task.snoozedUntil = now.addingTimeInterval(600)

        var lab = thread(
            profileID: labProfileID,
            environmentName: "Lab",
            capabilities: HostCapabilities(
                supportsThreadSettlement: false,
                supportsThreadSnooze: false
            )
        )
        lab.task.snoozedAt = now.addingTimeInterval(-60)
        lab.task.snoozedUntil = now.addingTimeInterval(600)

        let layout = SidebarThreadListV2Layout(
            threads: [studio, lab],
            now: now
        )
        let visible = try #require(layout.items.first)

        #expect(layout.items.count == 1)
        #expect(visible.profileID == labProfileID)
        #expect(layout.snoozedCount == 1)
    }

    private func thread(
        profileID: UUID,
        environmentName: String,
        capabilities: HostCapabilities
    ) -> ScopedEnvironmentThread {
        let project = CodexProject(
            id: "project-shared",
            profileID: profileID,
            name: "shared-project",
            rootPath: "/srv/shared-project",
            taskCount: 1,
            isFavorite: true
        )
        let task = CodexTask(
            id: "thread-shared",
            projectID: project.id,
            title: "Thread in \(environmentName)",
            preview: "Environment-scoped test fixture",
            status: .idle,
            updatedAt: now.addingTimeInterval(-60),
            createdAt: now.addingTimeInterval(-120),
            model: "gpt-5.6-sol",
            workingDirectory: project.rootPath,
            unreadCount: 0,
            isPinned: false,
            providerInstanceID: "codex"
        )
        return ScopedEnvironmentThread(
            profileID: profileID,
            environmentName: environmentName,
            project: project,
            task: task,
            capabilities: capabilities
        )
    }
}
