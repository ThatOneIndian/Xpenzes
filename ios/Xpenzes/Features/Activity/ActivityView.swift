import SwiftUI

/// The group's activity log (specs/activity-log.md), shown as a sheet from group detail.
struct ActivitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: ActivityModel

    init(groupID: UUID, service: ActivityService = .live) {
        _model = State(initialValue: ActivityModel(groupID: groupID, service: service))
    }

    var body: some View {
        NavigationStack {
            content
                .screenBackground()
                .navigationTitle("Activity")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("group_activity_done")
                    }
                }
        }
        .task { await model.load() }
        .screenIdentifier("group_activity_screen")
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(Theme.Colors.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 12) {
                MessageText(text: String(localized: "Couldn't load activity.", bundle: .ui), kind: .error, id: "group_activity_error")
                LinkButton(title: "Try again", id: "group_activity_retry") { Task { await model.load() } }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            list
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if model.entries.isEmpty {
                    Text("No activity yet")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                        .accessibilityIdentifier("group_activity_empty")
                }
                ForEach(model.entries) { entry in
                    ActivityRow(entry: entry)
                }
                if model.moreFailed {
                    VStack(spacing: 4) {
                        MessageText(text: String(localized: "Couldn't load activity.", bundle: .ui), kind: .error, id: "group_activity_error")
                        LinkButton(title: "Try again", id: "group_activity_retry") { Task { await model.loadMore() } }
                    }
                    .padding(.vertical, 8)
                } else if model.hasMore {
                    Button {
                        Task { await model.loadMore() }
                    } label: {
                        ZStack {
                            Text("Load more").opacity(model.isLoadingMore ? 0 : 1)
                            if model.isLoadingMore { ProgressView().tint(Theme.Colors.accent) }
                        }
                        .font(Theme.body(Theme.FontSize.body, .medium))
                        .foregroundStyle(Theme.Colors.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(model.isLoadingMore)
                    .accessibilityIdentifier("group_activity_load_more")
                }
            }
            .padding(20)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("group_activity_list")
        }
    }
}

private struct ActivityRow: View {
    let entry: ActivityEntry

    var body: some View {
        let color = entry.isSettlement ? Theme.Colors.success
            : (entry.action == ActivityEntry.Action.deleted.rawValue ? Theme.Colors.danger : Theme.Colors.accent)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ActivityLogic.systemImage(entry))
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(ActivityLogic.sentence(entry))
                    .font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(ActivityLogic.details(entry), id: \.self) { line in
                    Text(line).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                Text(CommentsLogic.relativeTime(from: entry.createdAt))
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("group_activity_row_\(entry.id)")
    }
}
