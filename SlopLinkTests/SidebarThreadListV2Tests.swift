import Foundation
import Testing

@testable import SlopLink

struct SidebarThreadListV2Tests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func activeThreadsKeepCreationOrderWhenActivityChanges() {
        let older = task(
            id: "older",
            createdAt: now.addingTimeInterval(-200),
            updatedAt: now.addingTimeInterval(-10)
        )
        let newer = task(
            id: "newer",
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-90)
        )

        let layout = SidebarThreadListV2Layout(tasks: [older, newer], now: now)

        #expect(layout.items.map(\.task.id) == ["newer", "older"])
        #expect(layout.items.allSatisfy { $0.variant == .active })
    }

    @Test func explicitAndInactiveThreadsMoveToSettledTail() {
        var explicit = task(
            id: "explicit",
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-50)
        )
        explicit.settledOverride = "settled"
        explicit.settledAt = now.addingTimeInterval(-40)
        let stale = task(
            id: "stale",
            createdAt: now.addingTimeInterval(-500_000),
            updatedAt: now.addingTimeInterval(-400_000)
        )
        let active = task(
            id: "active",
            createdAt: now.addingTimeInterval(-20),
            updatedAt: now.addingTimeInterval(-10)
        )

        let layout = SidebarThreadListV2Layout(tasks: [explicit, stale, active], now: now)

        #expect(layout.items.map(\.task.id) == ["active", "explicit", "stale"])
        #expect(layout.items.map(\.variant) == [.active, .settled, .settled])
        #expect(layout.items[1].showsSettledDivider)
        #expect(!layout.items[2].showsSettledDivider)
    }

    @Test func blockingAndPinnedActiveThreadsNeverAutoSettle() {
        var approval = task(
            id: "approval",
            status: .waitingForApproval,
            createdAt: now.addingTimeInterval(-500_000),
            updatedAt: now.addingTimeInterval(-500_000)
        )
        approval.settledOverride = "settled"
        var pinned = task(
            id: "pinned",
            createdAt: now.addingTimeInterval(-500_000),
            updatedAt: now.addingTimeInterval(-500_000)
        )
        pinned.settledOverride = "active"

        let layout = SidebarThreadListV2Layout(tasks: [approval, pinned], now: now)

        #expect(layout.items.allSatisfy { $0.variant == .active })
    }

    @Test func snoozedThreadsStayHiddenUntilTheirWakeTime() {
        var snoozed = task(
            id: "snoozed",
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-50)
        )
        snoozed.snoozedUntil = now.addingTimeInterval(600)

        let hidden = SidebarThreadListV2Layout(tasks: [snoozed], now: now)
        let woken = SidebarThreadListV2Layout(
            tasks: [snoozed],
            now: now.addingTimeInterval(601)
        )

        #expect(hidden.items.isEmpty)
        #expect(hidden.snoozedCount == 1)
        #expect(woken.items.map(\.task.id) == ["snoozed"])
    }

    @Test func snoozedRunningWorkStaysHiddenUntilItRaisesAHand() {
        var running = task(
            id: "running",
            status: .running,
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-50)
        )
        running.snoozedAt = now.addingTimeInterval(-60)
        running.snoozedUntil = now.addingTimeInterval(600)

        var completed = running
        completed.id = "completed"
        completed.status = .completed
        completed.latestTurnCompletedAt = now.addingTimeInterval(-10)

        var oldFailure = running
        oldFailure.id = "old-failure"
        oldFailure.status = .failed
        oldFailure.sessionUpdatedAt = now.addingTimeInterval(-90)

        var freshFailure = oldFailure
        freshFailure.id = "fresh-failure"
        freshFailure.sessionUpdatedAt = now.addingTimeInterval(-5)

        let layout = SidebarThreadListV2Layout(
            tasks: [running, completed, oldFailure, freshFailure],
            now: now
        )

        #expect(layout.items.map(\.task.id) == ["completed", "fresh-failure"])
        #expect(layout.snoozedCount == 2)
    }

    @Test func latestTurnActivityPreventsPrematureAutoSettlement() {
        var longRunning = task(
            id: "long-running",
            status: .completed,
            createdAt: now.addingTimeInterval(-500_000),
            updatedAt: now.addingTimeInterval(-10)
        )
        longRunning.latestUserMessageAt = now.addingTimeInterval(-500_000)
        longRunning.latestTurnCompletedAt = now.addingTimeInterval(-10)

        let layout = SidebarThreadListV2Layout(tasks: [longRunning], now: now)

        #expect(layout.items.first?.variant == .active)
        #expect(longRunning.lastActivityAt == longRunning.latestTurnCompletedAt)
    }

    @Test func settledTailUsesUserMessageThenUpdatedDisplayRecency() {
        var latestUser = task(
            id: "latest-user",
            createdAt: now.addingTimeInterval(-500),
            updatedAt: now.addingTimeInterval(-500)
        )
        latestUser.settledOverride = "settled"
        latestUser.latestUserMessageAt = now.addingTimeInterval(-100)
        latestUser.latestTurnCompletedAt = now.addingTimeInterval(-400)

        var updatedFallback = task(
            id: "updated-fallback",
            createdAt: now.addingTimeInterval(-500),
            updatedAt: now.addingTimeInterval(-200)
        )
        updatedFallback.settledOverride = "settled"
        updatedFallback.latestTurnCompletedAt = now.addingTimeInterval(-2)

        var staleUserWithFreshTurn = task(
            id: "stale-user",
            createdAt: now.addingTimeInterval(-500),
            updatedAt: now.addingTimeInterval(-20)
        )
        staleUserWithFreshTurn.settledOverride = "settled"
        staleUserWithFreshTurn.latestUserMessageAt = now.addingTimeInterval(-300)
        staleUserWithFreshTurn.latestTurnCompletedAt = now.addingTimeInterval(-1)

        let layout = SidebarThreadListV2Layout(
            tasks: [staleUserWithFreshTurn, updatedFallback, latestUser],
            now: now
        )

        #expect(
            layout.items.map(\.task.id) == [
                "latest-user",
                "updated-fallback",
                "stale-user",
            ])
        #expect(updatedFallback.lastActivityAt == updatedFallback.latestTurnCompletedAt)
        #expect(staleUserWithFreshTurn.lastActivityAt == staleUserWithFreshTurn.latestTurnCompletedAt)
    }

    @Test func unsupportedLifecycleCapabilitiesDoNotReclassifyThreads() {
        var lifecycleThread = task(
            id: "lifecycle",
            createdAt: now.addingTimeInterval(-500_000),
            updatedAt: now.addingTimeInterval(-400_000)
        )
        lifecycleThread.settledOverride = "settled"
        lifecycleThread.snoozedUntil = now.addingTimeInterval(600)

        let layout = SidebarThreadListV2Layout(
            tasks: [lifecycleThread],
            now: now,
            supportsSettlement: false,
            supportsSnooze: false
        )

        #expect(layout.items.map(\.task.id) == ["lifecycle"])
        #expect(layout.items.first?.variant == .active)
        #expect(layout.snoozedCount == 0)
    }

    @Test func liveAndBlockedThreadsCannotBeSettled() {
        let running = task(
            id: "running",
            status: .running,
            createdAt: now,
            updatedAt: now
        )
        let approval = task(
            id: "approval",
            status: .waitingForApproval,
            createdAt: now,
            updatedAt: now
        )
        let ready = task(
            id: "ready",
            status: .idle,
            createdAt: now,
            updatedAt: now
        )

        #expect(!running.canSettle(at: now))
        #expect(!approval.canSettle(at: now))
        #expect(ready.canSettle(at: now))

        for supportsSettlement in [false, true] {
            let runningActions = SidebarThreadListV2RowActions(
                task: running,
                variant: .active,
                supportsSettlement: supportsSettlement,
                now: now
            )
            let approvalActions = SidebarThreadListV2RowActions(
                task: approval,
                variant: .active,
                supportsSettlement: supportsSettlement,
                now: now
            )

            #expect(runningActions.primaryAction == nil)
            #expect(!runningActions.canArchive)
            #expect(approvalActions.primaryAction == nil)
            #expect(!approvalActions.canArchive)
        }

        #expect(
            SidebarThreadListV2RowActions(
                task: ready,
                variant: .active,
                supportsSettlement: true,
                now: now
            ).primaryAction == .settle)
        #expect(
            SidebarThreadListV2RowActions(
                task: ready,
                variant: .active,
                supportsSettlement: false,
                now: now
            ).primaryAction == .archive)
    }

    @Test func emptyStateNamesAnAllSnoozedInboxTruthfully() {
        let allSnoozed = SidebarThreadListV2EmptyState(
            searchText: "",
            snoozedCount: 3
        )
        let matchingSnoozed = SidebarThreadListV2EmptyState(
            searchText: "compiler",
            snoozedCount: 2
        )
        let genuinelyEmpty = SidebarThreadListV2EmptyState(
            searchText: "",
            snoozedCount: 0
        )

        #expect(allSnoozed.title == "3 Threads Snoozed")
        #expect(allSnoozed.detail == "Snoozed threads return when their wake time passes.")
        #expect(allSnoozed.systemImage == "moon.zzz")
        #expect(matchingSnoozed.title == "All Matching Threads Snoozed")
        #expect(genuinelyEmpty.title == "No Threads Yet")
        #expect(genuinelyEmpty.detail == nil)
    }

    @Test func settledHistoryPagesWithoutDroppingCount() {
        let settled = (0..<12).map { index -> CodexTask in
            var task = task(
                id: "settled-\(index)",
                createdAt: now.addingTimeInterval(Double(-index)),
                updatedAt: now.addingTimeInterval(Double(-index))
            )
            task.settledOverride = "settled"
            return task
        }

        let layout = SidebarThreadListV2Layout(
            tasks: settled,
            now: now,
            settledLimit: 10
        )

        #expect(layout.items.count == 10)
        #expect(layout.hiddenSettledCount == 2)
    }

    private func task(
        id: String,
        status: CodexTaskStatus = .idle,
        createdAt: Date,
        updatedAt: Date
    ) -> CodexTask {
        CodexTask(
            id: id,
            projectID: "project-1",
            title: id,
            preview: "",
            status: status,
            updatedAt: updatedAt,
            createdAt: createdAt,
            model: "gpt-5.6",
            workingDirectory: "/tmp/project",
            unreadCount: 0,
            isPinned: false,
            providerInstanceID: "codex"
        )
    }
}
