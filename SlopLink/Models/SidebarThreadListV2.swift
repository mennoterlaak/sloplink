import Foundation

struct SidebarThreadListV2Item: Identifiable, Equatable, Sendable {
    enum Variant: Equatable, Sendable {
        case active
        case settled
    }

    var profileID: UUID?
    var task: CodexTask
    var variant: Variant
    var showsSettledDivider: Bool

    var id: String {
        profileID.map {
            ScopedEnvironmentThread.identifier(profileID: $0, threadID: task.id)
        } ?? task.id
    }
}

struct SidebarThreadListV2Layout: Equatable, Sendable {
    static let initialSettledCount = 10
    static let settledPageCount = 25

    var items: [SidebarThreadListV2Item]
    var hiddenSettledCount: Int
    var snoozedCount: Int

    init(
        tasks: [CodexTask],
        now: Date = .now,
        autoSettleAfterDays: Int = 3,
        settledLimit: Int = .max,
        supportsSettlement: Bool = true,
        supportsSnooze: Bool = true
    ) {
        self.init(
            scopedTasks: tasks.map { (profileID: Optional<UUID>.none, task: $0) },
            now: now,
            autoSettleAfterDays: autoSettleAfterDays,
            settledLimit: settledLimit,
            supportsSettlement: { _ in supportsSettlement },
            supportsSnooze: { _ in supportsSnooze }
        )
    }

    init(
        threads: [ScopedEnvironmentThread],
        now: Date = .now,
        autoSettleAfterDays: Int = 3,
        settledLimit: Int = .max
    ) {
        let capabilities = Dictionary(
            threads.map { ($0.profileID, $0.capabilities) },
            uniquingKeysWith: { current, _ in current }
        )
        self.init(
            scopedTasks: threads.map { (profileID: Optional($0.profileID), task: $0.task) },
            now: now,
            autoSettleAfterDays: autoSettleAfterDays,
            settledLimit: settledLimit,
            supportsSettlement: { profileID in
                profileID.flatMap { capabilities[$0]?.supportsThreadSettlement } ?? false
            },
            supportsSnooze: { profileID in
                profileID.flatMap { capabilities[$0]?.supportsThreadSnooze } ?? false
            }
        )
    }

    private init(
        scopedTasks: [(profileID: UUID?, task: CodexTask)],
        now: Date,
        autoSettleAfterDays: Int,
        settledLimit: Int,
        supportsSettlement: (UUID?) -> Bool,
        supportsSnooze: (UUID?) -> Bool
    ) {
        let unsnoozed = scopedTasks.filter {
            !supportsSnooze($0.profileID) || !$0.task.isSnoozed(at: now)
        }
        let active =
            unsnoozed
            .filter {
                !supportsSettlement($0.profileID)
                    || !$0.task.isSettled(at: now, autoSettleAfterDays: autoSettleAfterDays)
            }
            .sorted {
                if $0.task.createdAt != $1.task.createdAt {
                    return $0.task.createdAt > $1.task.createdAt
                }
                if $0.profileID != $1.profileID {
                    return ($0.profileID?.uuidString ?? "") < ($1.profileID?.uuidString ?? "")
                }
                return $0.task.id < $1.task.id
            }
        let settled =
            unsnoozed
            .filter {
                supportsSettlement($0.profileID)
                    && $0.task.isSettled(at: now, autoSettleAfterDays: autoSettleAfterDays)
            }
            .sorted {
                let left = $0.task.settledDisplayRecencyAt
                let right = $1.task.settledDisplayRecencyAt
                if left != right { return left > right }
                if $0.profileID != $1.profileID {
                    return ($0.profileID?.uuidString ?? "") < ($1.profileID?.uuidString ?? "")
                }
                return $0.task.id < $1.task.id
            }
        let visibleSettled = Array(settled.prefix(max(0, settledLimit)))

        items = active.map {
            SidebarThreadListV2Item(
                profileID: $0.profileID,
                task: $0.task,
                variant: .active,
                showsSettledDivider: false
            )
        }
        items.append(
            contentsOf: visibleSettled.enumerated().map { index, scopedTask in
                SidebarThreadListV2Item(
                    profileID: scopedTask.profileID,
                    task: scopedTask.task,
                    variant: .settled,
                    showsSettledDivider: index == 0
                )
            })
        hiddenSettledCount = settled.count - visibleSettled.count
        snoozedCount = scopedTasks.count - unsnoozed.count
    }
}

struct SidebarThreadListV2EmptyState: Equatable, Sendable {
    var title: String
    var detail: String?
    var systemImage: String

    init(searchText: String, snoozedCount: Int) {
        let hasSearch = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard snoozedCount > 0 else {
            title =
                hasSearch
                ? String(localized: "No Matching Threads")
                : String(localized: "No Threads Yet")
            detail = nil
            systemImage =
                hasSearch
                ? "magnifyingglass"
                : "bubble.left.and.text.bubble.right"
            return
        }

        if hasSearch {
            title =
                snoozedCount == 1
                ? String(localized: "1 Matching Thread Snoozed")
                : String(localized: "All Matching Threads Snoozed")
            detail = String(
                localized: "Snoozed matching threads return when their wake time passes."
            )
        } else {
            title =
                snoozedCount == 1
                ? String(localized: "1 Thread Snoozed")
                : String(localized: "\(snoozedCount) Threads Snoozed")
            detail = String(localized: "Snoozed threads return when their wake time passes.")
        }
        systemImage = "moon.zzz"
    }
}

struct SidebarThreadListV2RowActions: Equatable, Sendable {
    enum PrimaryAction: Equatable, Sendable {
        case settle
        case unsettle
        case archive
    }

    var primaryAction: PrimaryAction?
    var canArchive: Bool

    init(
        task: CodexTask,
        variant: SidebarThreadListV2Item.Variant,
        supportsSettlement: Bool,
        now: Date = .now
    ) {
        // T3 does not replace an unavailable lifecycle transition with Archive
        // while a thread is live or blocked on the user.
        guard task.canSettle(at: now) else {
            primaryAction = nil
            canArchive = false
            return
        }

        if supportsSettlement {
            primaryAction = variant == .settled ? .unsettle : .settle
        } else {
            primaryAction = .archive
        }
        canArchive = true
    }
}

extension CodexTask {
    func isSnoozed(at now: Date) -> Bool {
        guard let snoozedUntil, snoozedUntil > now else { return false }
        switch status {
        case .waitingForApproval, .awaitingInput:
            return false
        case .failed:
            guard let snoozedAt else { return false }
            return sessionUpdatedAt.map { $0 <= snoozedAt } ?? true
        case .completed:
            if let snoozedAt,
                let latestTurnCompletedAt,
                latestTurnCompletedAt > snoozedAt
            {
                return false
            }
            return true
        case .running, .planReady, .idle, .archived:
            return true
        }
    }

    func isSettled(at now: Date, autoSettleAfterDays: Int = 3) -> Bool {
        guard canSettle(at: now), !isPinned else { return false }
        if settledOverride == "settled" { return true }
        if settledOverride == "active" { return false }
        guard autoSettleAfterDays >= 0 else { return false }
        guard
            let threshold = Calendar(identifier: .gregorian).date(
                byAdding: .day,
                value: -autoSettleAfterDays,
                to: now
            )
        else { return false }
        return lastActivityAt < threshold
    }

    func canSettle(at _: Date = .now) -> Bool {
        switch status {
        case .running, .waitingForApproval, .awaitingInput:
            false
        case .idle, .planReady, .failed, .completed, .archived:
            true
        }
    }

    var lastActivityAt: Date {
        [
            latestUserMessageAt,
            latestTurnRequestedAt,
            latestTurnStartedAt,
            latestTurnCompletedAt,
        ]
        .compactMap { $0 }
        .max() ?? updatedAt
    }

    var settledDisplayRecencyAt: Date {
        latestUserMessageAt ?? updatedAt
    }
}
