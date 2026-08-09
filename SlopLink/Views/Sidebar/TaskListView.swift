import SwiftUI

struct ThreadListV2TaskRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let task: CodexTask
    let projectName: String
    let environmentName: String?
    let providerDriver: String?
    let providerName: String?
    let variant: SidebarThreadListV2Item.Variant
    let isSelected: Bool

    var body: some View {
        Group {
            switch variant {
            case .active:
                activeCard
            case .settled:
                settledRow
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, variant == .active ? 10 : 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(task.title)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Opens thread")
    }

    private var activeCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.caption2)
                    .accessibilityHidden(true)
                Text(projectName)
                    .font(.caption.weight(.medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                statusOrTimeLabel
            }
            .foregroundStyle(metadataColor)

            Text(task.title)
                .font(.body.weight(.medium))
                .foregroundStyle(primaryColor)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                if let branch = task.gitBranch, !branch.isEmpty {
                    Text(branch)
                        .font(.caption2.monospaced())
                        .lineLimit(1)
                }
                if let environmentName, !environmentName.isEmpty {
                    if task.gitBranch?.isEmpty == false {
                        Text("·")
                            .accessibilityHidden(true)
                    }
                    Text(environmentName)
                        .font(.caption2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                providerLogo(size: 15)
            }
            .foregroundStyle(metadataColor)
        }
    }

    private var settledRow: some View {
        HStack(spacing: 10) {
            providerLogo(size: 16)
                .opacity(isSelected ? 1 : 0.55)
            Text(task.title)
                .font(.body)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(task.latestUserMessageAt ?? task.updatedAt, style: .relative)
                .font(.caption.monospacedDigit())
                .foregroundStyle(metadataColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var statusOrTimeLabel: some View {
        if let statusLabel {
            Text(verbatim: statusLabel.title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? Color.white : statusLabel.color)
        } else {
            Text(task.latestUserMessageAt ?? task.updatedAt, style: .relative)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func providerLogo(size: CGFloat) -> some View {
        HarnessLogoView(
            driver: providerDriver ?? "codex",
            accessibilityName: providerName,
            size: size,
            renderingStyle: .thread(isSelected: isSelected)
        )
        .padding(3)
        .background(
            isSelected ? Color.white.opacity(0.2) : Color.primary.opacity(0.06),
            in: Circle()
        )
    }

    private var statusLabel: (title: String, color: Color)? {
        switch task.status {
        case .waitingForApproval:
            (String(localized: "Approval"), .orange)
        case .awaitingInput:
            (String(localized: "Input"), .indigo)
        case .running:
            (String(localized: "Working"), .blue)
        case .failed:
            (String(localized: "Failed"), .red)
        case .planReady:
            (String(localized: "Plan ready"), .purple)
        case .idle, .completed, .archived:
            nil
        }
    }

    private var rowBackground: Color {
        if isSelected { return .accentColor }
        return variant == .active
            ? Color(uiColor: .secondarySystemGroupedBackground)
            : .clear
    }

    private var primaryColor: Color { isSelected ? .white : .primary }
    private var metadataColor: Color { isSelected ? .white.opacity(0.82) : .secondary }

    private var accessibilityValue: String {
        var values = [projectName]
        if let statusLabel {
            values.append(statusLabel.title)
        } else {
            values.append(variant == .settled ? String(localized: "Settled") : String(localized: "Ready"))
        }
        if task.isWorktree { values.append(String(localized: "Worktree")) }
        if let branch = task.gitBranch, !branch.isEmpty { values.append(branch) }
        if let providerName, !providerName.isEmpty { values.append(providerName) }
        if let environmentName, !environmentName.isEmpty { values.append(environmentName) }
        return values.joined(separator: ", ")
    }
}

struct TaskRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let task: CodexTask
    var providerDriver: String? = nil
    var providerName: String? = nil
    var isSelected = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            HarnessLogoView(
                driver: providerDriver ?? "codex",
                accessibilityName: providerName,
                size: dynamicTypeSize.isAccessibilitySize ? 24 : 20,
                renderingStyle: .thread(isSelected: isSelected)
            )
            .padding(.top, dynamicTypeSize.isAccessibilitySize ? 1 : 0)

            VStack(alignment: .leading, spacing: 2) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 3) {
                        title
                        if task.unreadCount > 0 {
                            Text("\(task.unreadCount) unread")
                                .font(.caption)
                                .foregroundStyle(.tint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        title
                        taskKindIcons
                        Spacer(minLength: 0)
                    }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 3) {
                        statusLabel
                        worktreeLabel
                        updatedAtLabel
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 7) {
                        statusLabel
                        Spacer(minLength: 8)
                        updatedAtLabel
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSelected ? Color.accentColor : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(task.title)
        .accessibilityValue(taskAccessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Opens task")
    }

    @ViewBuilder
    private var title: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(task.title)
                .font(.subheadline.weight(titleWeight))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        } else {
            Text(task.title)
                .font(.subheadline.weight(titleWeight))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .help(task.title)
        }
    }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(task.status.title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
    }

    @ViewBuilder
    private var taskKindIcons: some View {
        if task.isWorktree {
            Image(systemName: "arrow.triangle.branch")
                .help("Worktree")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var worktreeLabel: some View {
        if task.isWorktree {
            if dynamicTypeSize.isAccessibilitySize {
                Label("Worktree", systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
            } else {
                Image(systemName: "arrow.triangle.branch")
                    .help("Worktree")
                    .accessibilityHidden(true)
            }
        }
    }

    private var updatedAtLabel: some View {
        Text(task.updatedAt, style: .relative)
            .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var taskAccessibilityValue: String {
        var values = [task.status.title]
        if let providerName, !providerName.isEmpty { values.insert(providerName, at: 0) }
        if task.isWorktree { values.append(String(localized: "Worktree")) }
        if task.unreadCount > 0 {
            values.append("\(task.unreadCount) unread")
        }
        return values.joined(separator: ", ")
    }

    private var titleWeight: Font.Weight {
        task.unreadCount > 0 ? .semibold : .regular
    }

    private var statusColor: Color {
        switch task.status {
        case .running: .blue
        case .waitingForApproval: .orange
        case .awaitingInput: .purple
        case .planReady: .indigo
        case .failed: .red
        case .completed: .green
        default: .secondary
        }
    }
}

/// Provider marks are bundled vectors, never synthesized from text or SF
/// Symbols. Unknown fork drivers deliberately get a neutral app glyph so the
/// UI does not misrepresent another company's mark.
enum HarnessLogoRenderingStyle {
    case original
    case thread(isSelected: Bool)
}

struct HarnessLogoView: View {
    @Environment(\.colorScheme) private var colorScheme
    let driver: String
    var accessibilityName: String? = nil
    var size: CGFloat = 20
    var renderingStyle: HarnessLogoRenderingStyle = .original

    var body: some View {
        Group {
            if let assetName {
                if let threadColor, driver == "claudeAgent" {
                    Image(assetName)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .foregroundStyle(threadColor)
                } else {
                    Image(assetName)
                        .resizable()
                        .renderingMode(.original)
                        .scaledToFit()
                        .environment(\.colorScheme, usesSelectedThreadMark ? .dark : colorScheme)
                }
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(threadColor ?? .secondary)
                    .padding(size * 0.14)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(accessibilityName ?? fallbackName)
    }

    private var threadColor: Color? {
        guard case .thread(let isSelected) = renderingStyle else { return nil }
        return isSelected ? .white : .primary
    }

    private var usesSelectedThreadMark: Bool {
        guard case .thread(let isSelected) = renderingStyle else { return false }
        return isSelected
    }

    private var assetName: String? {
        switch driver {
        case "codex": "ProviderLogoCodex"
        case "claudeAgent": "ProviderLogoClaude"
        case "cursor": "ProviderLogoCursor"
        case "grok": "ProviderLogoGrok"
        case "opencode": "ProviderLogoOpenCode"
        default: nil
        }
    }

    private var fallbackName: String {
        switch driver {
        case "codex": String(localized: "Codex")
        case "claudeAgent": String(localized: "Claude")
        case "cursor": String(localized: "Cursor")
        case "grok": String(localized: "Grok")
        case "opencode": String(localized: "OpenCode")
        default: driver
        }
    }
}
