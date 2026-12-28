import SwiftUI

/// Comments under the splits in the expense sheet (specs/expense-comments.md). The model owns the state.
struct CommentsSection: View {
    let model: CommentsModel
    let me: UUID?
    /// The sheet's scroll view, to keep the composer above the keyboard.
    let scroll: ScrollViewProxy
    /// Changes whenever the sheet's content or the space above the keyboard changed size.
    let layoutChange: Int
    @State private var commentToDelete: ExpenseComment?
    @State private var safety: SafetyRequest?
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Comments").font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
            content
            composer
                .id(Self.composerID)
                // SwiftUI only keeps the caret visible, so the suggestions, Send and messages ended up
                // behind the keyboard, and it scrolls only once: a sheet that resizes, or comments that
                // load, after that could hide the field too. So follow the composer on every layout change.
                .onChange(of: layoutChange) { revealComposer() }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    revealComposer()
                }
                .onChange(of: composerFocused) { revealComposer() }
        }
        .confirmationDialog("Delete this comment?", isPresented: Binding(
            get: { commentToDelete != nil }, set: { if !$0 { commentToDelete = nil } }
        ), titleVisibility: .visible, presenting: commentToDelete) { comment in
            Button("Delete", role: .destructive) { Task { await model.delete(comment) } }
                .accessibilityIdentifier("expense_comment_delete_confirm")
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This can't be undone.") }
        .safetyDialogs($safety)
        .screenIdentifier("expense_comments_section")
    }

    /// Without the people I blocked (specs/chat-safety.md rule 2).
    private var comments: [ExpenseComment] {
        model.comments.filter { !BlockStore.shared.ids.contains($0.authorID) }
    }

    private static let composerID = "expense_comment_composer"

    private func revealComposer() {
        guard composerFocused else { return }
        // Next turn of the run loop: the composer has its new height by then.
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(Self.composerID, anchor: .bottom) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
        case .failed:
            VStack(spacing: 8) {
                Text("Couldn't load comments.").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.danger)
                    .accessibilityIdentifier("expense_comments_error")
                Button("Try again") { Task { await model.load() } }
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .accessibilityIdentifier("expense_comments_retry")
            }
            .frame(maxWidth: .infinity)
        case .loaded:
            if comments.isEmpty {
                Text("No comments yet").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("expense_comments_empty")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(comments) { comment in rowWithReactions(comment) }
                }
                .screenIdentifier("expense_comments_list")
            }
        }
    }

    private func row(_ comment: ExpenseComment) -> some View {
        let own = me != nil && comment.authorID == me
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(CommentsLogic.authorName(comment.author)).font(Theme.body(Theme.FontSize.small, .semibold))
                    .foregroundStyle(Theme.Colors.text)
                Text(CommentsLogic.relativeTime(from: comment.createdAt))
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                if comment.editedAt != nil {
                    Text("(edited)").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
            }
            Text(MentionStyle.attributed(comment.body, names: model.mentionNames(comment)))
                .font(Theme.body()).foregroundStyle(Theme.Colors.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        // Reactions for every comment (specs/reactions-mentions.md); Edit / Delete only for my own (rule 4).
        .contextMenu {
            ReactionPickerMenuSection { emoji in Task { await model.toggleReaction(emoji, on: comment) } }
            if own {
                Button { model.beginEdit(comment); composerFocused = true } label: { Label("Edit", systemImage: "pencil") }
                    .accessibilityIdentifier("expense_comment_edit")
                Button(role: .destructive) { commentToDelete = comment } label: { Label("Delete", systemImage: "trash") }
                    .accessibilityIdentifier("expense_comment_delete")
            } else if me != nil {
                SafetyMenuItems(idPrefix: "expense_comment", target: .comment(comment.id, by: SafetyPerson(
                    id: comment.authorID, name: CommentsLogic.authorName(comment.author))), request: $safety)
            }
        }
        // One VoiceOver element per comment: "Ana, 5 min ago, (edited), <body>".
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("expense_comment_row_\(comment.id)")
    }

    /// The comment card, then its reaction chips (outside the combined element, so each chip stays a button).
    private func rowWithReactions(_ comment: ExpenseComment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            row(comment)
            ReactionChipsView(chips: model.chips(comment), idPrefix: "expense_comment_reaction_\(comment.id)") { emoji in
                Task { await model.toggleReaction(emoji, on: comment) }
            }
        }
    }

    private var composer: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            MentionSuggestionsView(suggestions: model.suggestions) { model.pickMention($0) }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("", text: $model.draft, prompt: Text("Add a comment").foregroundColor(Theme.Colors.textMuted), axis: .vertical)
                    .lineLimit(1...5)
                    .focused($composerFocused)
                    .font(Theme.body(Theme.FontSize.bodyLarge))
                    .foregroundStyle(Theme.Colors.text)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
                    .accessibilityIdentifier("expense_comment_field")
                Button { Task { await model.send() } } label: {
                    Text(model.editing == nil ? "Send" : "Save").font(Theme.body(Theme.FontSize.body, .semibold))
                }
                .disabled(!model.canSend)
                .padding(.vertical, 12)
                .accessibilityIdentifier("expense_comment_send")
            }
            if model.editing != nil {
                Button("Cancel") { model.cancelEdit() }
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .accessibilityIdentifier("expense_comment_cancel_edit")
            }
            if let message = model.lengthError ?? model.actionError {
                MessageText(text: message, kind: .error, id: "expense_comment_error")
            }
        }
    }
}

/// What can move the composer behind the keyboard: the content's height and the height left to show it.
struct CommentsLayout: Equatable, Sendable {
    var contentHeight: CGFloat
    var visibleHeight: CGFloat

    /// More room is left alone, so dragging the keyboard away doesn't fight the user's scroll.
    func needsReveal(after old: CommentsLayout) -> Bool {
        contentHeight != old.contentHeight || visibleHeight < old.visibleHeight
    }
}
