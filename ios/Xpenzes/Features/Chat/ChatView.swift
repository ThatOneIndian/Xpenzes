import Network
import PhotosUI
import SwiftUI

/// Unread count capsule ("99+" above 99, hidden at 0), used on the Groups rows and the Chat button.
struct ChatUnreadBadge: View {
    let count: Int
    let id: String

    var body: some View {
        if let text = ChatLogic.badgeText(count) {
            Text(text)
                .font(Theme.body(Theme.FontSize.caption, .semibold))
                .foregroundStyle(Theme.Colors.background)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Theme.Colors.accent, in: Capsule())
                .accessibilityLabel(L10n.unreadMessages(count))
                .accessibilityIdentifier(id)
        }
    }
}

/// Online / offline changes from the system, as a stream (the first value is the current state).
enum NetworkMonitor {
    static func stream() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "chat.network"))
        }
    }
}

/// The conversation screen (specs/group-chat.md). The model owns the state.
struct ChatView: View {
    @Environment(SessionStore.self) private var session
    @Environment(ChatUnreadStore.self) private var unread
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ChatModel
    @State private var toDelete: ChatMessage?
    @State private var safety: SafetyRequest?
    @State private var scrollPosition = ScrollPosition()
    /// Content height when an older page was requested; the growth past it is the prepended rows.
    @State private var prependBaseHeight: CGFloat?
    /// Whether the list is near the top now, so a page that finishes loading there can start the next.
    @State private var isNearTop = false
    @State private var contentHeight: CGFloat = 0
    @FocusState private var composerFocused: Bool
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var photoAlert: (title: String, message: String)?
    @State private var openedPhoto: OpenedPhoto?
    let title: String

    init(groupID: UUID, title: String, me: UUID) {
        _model = State(initialValue: ChatModel(groupID: groupID, me: me,
                                               loadDirectory: { try await MentionsAPI.directory(groupID: $0, me: $1) }))
        self.title = title
    }

    var body: some View {
        VStack(spacing: 0) {
            if let closed = model.closed { closedNotice(closed) } else { content }
            if model.phase != .failed, model.closed == nil {
                if !model.isOnline {
                    Text("You're offline. Messages will send when you're back online.")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(8)
                        .background(Theme.Colors.surfaceRaised)
                        .accessibilityIdentifier("chat_offline_banner")
                }
                composer
            }
        }
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.closed == nil {
                    Button { Task { await model.toggleMute() } } label: {
                        Image(systemName: model.muted ? "bell.slash" : "bell")
                    }
                    .accessibilityLabel(model.muted ? "Unmute" : "Mute")
                    .accessibilityIdentifier("chat_mute_toggle")
                }
            }
        }
        // Rule 20: the group screen behind the chat is gone too, so the only way out is the groups list.
        .navigationBarBackButtonHidden(model.closed != nil)
        .onChange(of: model.closed) {
            composerFocused = false
            showPhotoPicker = false
            showCamera = false
            photoAlert = nil
            openedPhoto = nil
            toDelete = nil
            safety = nil
        }
        .safetyDialogs($safety)
        .confirmationDialog("Delete this message?", isPresented: Binding(
            get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }
        ), titleVisibility: .visible, presenting: toDelete) { message in
            Button("Delete", role: .destructive) { Task { await model.delete(message) } }
                .accessibilityIdentifier("chat_message_delete_confirm")
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This can't be undone.") }
        .screenIdentifier("chat_screen")
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil // picking the same photo again must count as a change
            attach {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
                return await ChatPhoto.prepare(data)
            }
        }
        .sheet(isPresented: $showCamera) {
            CameraPicker { image in attach { await ChatPhoto.prepare(image) } }.ignoresSafeArea()
        }
        .alert(photoAlert?.title ?? "", isPresented: Binding(
            get: { photoAlert != nil }, set: { if !$0 { photoAlert = nil } }
        )) { Button("OK") {} } message: { Text(photoAlert?.message ?? "") }
        .task {
            model.onMarkedRead = { [unread, groupID = model.groupID] in
                unread.markReadLocally(groupID)
                unread.refresh()
            }
            await model.load()
        }
        .task { await model.startLive() }
        .task { for await online in NetworkMonitor.stream() { await model.setOnline(online) } }
        // Rule 13: presence while visible and active; rule 10: mark read when returning to the foreground.
        .task(id: scenePhase) {
            if scenePhase == .active {
                model.isVisible = true
                await model.markRead()
                await model.runPresence()
            } else {
                model.deactivate()
            }
        }
        .onAppear { model.isVisible = scenePhase == .active }
        .onDisappear {
            model.deactivate()
            unread.refresh()
            Task { await model.stopLive() }
        }
    }

    private func attach(_ prepare: @escaping @Sendable () async -> ChatPhotoDraft?) {
        Task {
            if await model.attachPhoto(prepare) { return }
            photoAlert = (String(localized: "Couldn't Open Photo", bundle: .ui),
                          String(localized: "That photo couldn't be loaded. Try another one.", bundle: .ui))
        }
    }

    // MARK: States

    private func closedNotice(_ reason: ChatModel.Closed) -> some View {
        VStack(spacing: 16) {
            (reason == .deleted ? Text("This group was deleted.") : Text("This group was deleted, or you're no longer in it."))
                .font(Theme.body()).foregroundStyle(Theme.Colors.text)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("chat_closed")
            Button("Back to groups") { router.groupsPath = [] }
                .font(Theme.body(Theme.FontSize.body, .medium))
                .accessibilityIdentifier("chat_closed_back")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(Theme.Colors.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 12) {
                Text("Couldn't load messages.").font(Theme.body()).foregroundStyle(Theme.Colors.danger)
                    .accessibilityIdentifier("chat_error")
                Button("Try again") { Task { await model.load() } }
                    .font(Theme.body(Theme.FontSize.body, .medium))
                    .accessibilityIdentifier("chat_retry")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded:
            let rows = model.rows(hiding: BlockStore.shared.ids)
            if rows.isEmpty {
                Text("No messages yet. Say hello!").font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("chat_empty")
            } else {
                list(rows)
            }
        }
    }

    private func list(_ rows: [ChatRow]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: estimated heights of unrendered rows made scrollTo(bottom) overshoot and
                // leave blank space under the newest message. Pages are 50 rows, so this is cheap.
                VStack(spacing: 6) {
                    if model.hasMore { loadOlderRow }
                    ForEach(rows) { row in
                        rowView(row).id(row.id)
                    }
                    Color.clear.frame(height: 1).id("chat_bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chat_message_list")
            }
            // A sheet, not a full-screen cover: the chat stays on screen (live updates, presence).
            .sheet(item: $openedPhoto) { ChatPhotoViewer(image: $0.image) }
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            // "At the bottom" follows the user's scrolling only (rule 8). A size change (new rows,
            // keyboard) is not a scroll: if the user was at the bottom they stay pinned there, so a
            // burst of rows arriving before the previous scrollTo ran can't unstick the list.
            .onScrollGeometryChange(for: ChatScrollState.self) { geometry in
                // containerSize excludes the insets (nav bar on top, composer below), so the
                // bottom is reached at offset = content - container - top inset.
                let distance = geometry.contentSize.height - geometry.contentOffset.y
                    - geometry.containerSize.height - geometry.contentInsets.top
                return ChatScrollState(contentHeight: geometry.contentSize.height,
                                       containerHeight: geometry.containerSize.height,
                                       offsetY: geometry.contentOffset.y,
                                       nearBottom: distance < 80,
                                       gapBelow: distance,
                                       nearTop: geometry.contentOffset.y + geometry.contentInsets.top < 200)
            } action: { old, new in
                // Rule 7: the older page loads when the user scrolls up to the top, not when the
                // list is built (the stack isn't lazy, so the loader row's onAppear fires at once).
                // A level, not an edge: reaching the top while a page is still loading (a fast fling)
                // must still load the next one once that page is in.
                if new.nearTop != isNearTop { isNearTop = new.nearTop }
                if new.contentHeight != contentHeight { contentHeight = new.contentHeight }
                if new.nearTop, prependBaseHeight == nil, model.hasMore, model.olderState == .idle {
                    prependBaseHeight = new.contentHeight
                    Task { await model.loadOlder() }
                }
                // Older page prepended: shift the offset by exactly the added height so the rows on
                // screen stay put (rule 7). Works mid-drag, unlike scrollTo(id).
                if let base = prependBaseHeight, new.contentHeight > base {
                    prependBaseHeight = nil
                    scrollPosition.scrollTo(y: new.offsetY + (new.contentHeight - base))
                    return
                }
                let resized = old.contentHeight != new.contentHeight || old.containerHeight != new.containerHeight
                if resized, model.isAtBottom {
                    // Any gap, not just one past the 80pt "near" threshold: a row's caption or the
                    // composer's error line growing by a few points must not hide the newest row.
                    if new.gapBelow > 1 { proxy.scrollTo("chat_bottom", anchor: .bottom) }
                } else {
                    model.isAtBottom = new.nearBottom
                }
            }
            .onChange(of: model.bottomToken) {
                Task { @MainActor in proxy.scrollTo("chat_bottom", anchor: .bottom) }
            }
            .onChange(of: model.olderState) {
                if model.olderState == .failed { prependBaseHeight = nil }
                // Still at the top after a page landed (and was offset), with no scroll since: go on.
                if model.olderState == .idle, isNearTop, prependBaseHeight == nil, model.hasMore {
                    Task { @MainActor in
                        // Next run loop: the landed page's geometry update (and its offset) goes first.
                        guard isNearTop, prependBaseHeight == nil, model.olderState == .idle, model.hasMore else { return }
                        prependBaseHeight = contentHeight
                        await model.loadOlder()
                    }
                }
            }
        }
    }

    private var loadOlderRow: some View {
        HStack(spacing: 8) {
            if model.olderState == .failed {
                Button("Try again") { Task { await model.loadOlder() } }
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .accessibilityIdentifier("chat_retry")
            } else {
                ProgressView().tint(Theme.Colors.accent)
                Text("Loading earlier messages…").font(Theme.body(Theme.FontSize.small))
                    .foregroundStyle(Theme.Colors.textMuted)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat_load_older")
    }

    // MARK: Rows

    @ViewBuilder private func rowView(_ row: ChatRow) -> some View {
        switch row.kind {
        case .separator(let label):
            Text(verbatim: label).font(Theme.body(Theme.FontSize.caption, .medium))
                .foregroundStyle(Theme.Colors.textMuted)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .accessibilityIdentifier(row.id)
        case .message(let message, let own, let showName):
            messageRowWithReactions(message, own: own, showName: showName, id: row.id)
        case .pending(let item):
            pendingRow(item).accessibilityIdentifier(row.id)
        }
    }

    @ViewBuilder private func messageRow(_ message: ChatMessage, own: Bool, showName: Bool) -> some View {
        // With a photo the row is a container, so the photo stays a button of its own.
        messageStack(message, own: own, showName: showName)
            .accessibilityElement(children: message.photo == nil ? .combine : .contain)
    }

    private func messageStack(_ message: ChatMessage, own: Bool, showName: Bool) -> some View {
        VStack(alignment: own ? .trailing : .leading, spacing: 3) {
            if showName, let name = model.authorLabel(message) {
                Text(verbatim: name).font(Theme.body(Theme.FontSize.caption, .semibold))
                    .foregroundStyle(Theme.Colors.textMuted)
            }
            VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                if let photo = message.photo {
                    ChatPhotoView(ref: photo, id: "chat_photo_\(message.id)") { openedPhoto = OpenedPhoto(image: $0) }
                }
                if message.photo == nil || !message.body.isEmpty { bubble(message, own: own) }
            }
            .contextMenu {
                // Reactions on any live message (specs/reactions-mentions.md); Edit / Delete on my own.
                if !message.isDeleted {
                    ReactionPickerMenuSection { emoji in Task { await model.toggleReaction(emoji, on: message) } }
                }
                if own && !message.isDeleted {
                    Button { model.beginEdit(message); composerFocused = true } label: { Label("Edit", systemImage: "pencil") }
                        .accessibilityIdentifier("chat_message_edit")
                    Button(role: .destructive) { toDelete = message } label: { Label("Delete", systemImage: "trash") }
                        .accessibilityIdentifier("chat_message_delete")
                } else if !own && !message.isDeleted {
                    SafetyMenuItems(idPrefix: "chat_message", target: .message(message.id, by: SafetyPerson(
                        id: message.authorID, name: model.authorLabel(message) ?? String(localized: "Unknown", bundle: .ui))), request: $safety)
                }
            }
            HStack(spacing: 4) {
                Text(verbatim: ChatLogic.timeText(message.createdAt))
                if message.editedAt != nil && !message.isDeleted { Text("(edited)") }
            }
            .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
    }

    private func bubble(_ message: ChatMessage, own: Bool) -> some View {
        Group {
            if message.isDeleted {
                Text("Message deleted").italic().foregroundStyle(Theme.Colors.textMuted)
            } else {
                Text(MentionStyle.attributed(message.body, names: model.mentionNames(message), onAccent: own))
                    .foregroundStyle(own ? Theme.Colors.background : Theme.Colors.text)
            }
        }
        .font(Theme.body())
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(own && !message.isDeleted ? Theme.Colors.accent : Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.md))
    }

    /// The bubble row, then its reaction chips (separate elements, so each chip stays a button).
    private func messageRowWithReactions(_ message: ChatMessage, own: Bool, showName: Bool, id: String) -> some View {
        VStack(alignment: own ? .trailing : .leading, spacing: 4) {
            messageRow(message, own: own, showName: showName).accessibilityIdentifier(id)
            ReactionChipsView(chips: model.chips(message), idPrefix: "chat_reaction_\(message.id)") { emoji in
                Task { await model.toggleReaction(emoji, on: message) }
            }
        }
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
    }

    private func pendingRow(_ item: PendingMessage) -> some View {
        let failed = item.status != .sending
        return VStack(alignment: .trailing, spacing: 3) {
            if let photo = item.photo {
                let size = ChatPhoto.displaySize(width: photo.width, height: photo.height)
                LocalPhotoView(draft: photo, width: CGFloat(size.width), height: CGFloat(size.height)).opacity(failed ? 1 : 0.6)
            }
            if !item.body.isEmpty {
                Text(verbatim: item.body).font(Theme.body()).foregroundStyle(Theme.Colors.background)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.Colors.accentPending, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }
            Group {
                if failed { Text("Not sent. Tap to retry.").foregroundStyle(Theme.Colors.danger) } else { Text("Sending…") }
            }
            .font(Theme.body(Theme.FontSize.caption))
            .foregroundStyle(Theme.Colors.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onTapGesture { if failed { Task { await model.retry(item.localID) } } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(failed ? .isButton : [])
    }

    // MARK: Composer

    private var composer: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            MentionSuggestionsView(suggestions: model.suggestions) { model.pickMention($0) }
            if model.editing == nil, let photo = model.draftPhoto { photoPreview(photo) }
            HStack(alignment: .bottom, spacing: 10) {
                if model.editing == nil { photoMenu }
                TextField("", text: $model.draft, prompt: Text("Message").foregroundColor(Theme.Colors.textMuted), axis: .vertical)
                    .lineLimit(1...5)
                    .focused($composerFocused)
                    .font(Theme.body(Theme.FontSize.bodyLarge))
                    .foregroundStyle(Theme.Colors.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
                    .accessibilityIdentifier("chat_composer_field")
                Button { Task { await model.send() } } label: {
                    Text(model.editing == nil ? "Send" : "Save").font(Theme.body(Theme.FontSize.body, .semibold))
                }
                .disabled(!model.canSend)
                .padding(.vertical, 10)
                .accessibilityIdentifier("chat_send")
            }
            if model.editing != nil {
                Button("Cancel") { model.cancelEdit() }
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .accessibilityIdentifier("chat_cancel_edit")
            }
            if let message = model.lengthError ?? model.actionError {
                Text(message).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.danger)
                    .accessibilityIdentifier("chat_composer_error")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.Colors.background)
    }

    private var photoMenu: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { takePhoto() } label: { Label("Take photo", systemImage: "camera") }
                    .accessibilityIdentifier("chat_photo_take")
            }
            Button { showPhotoPicker = true } label: { Label("Choose photo", systemImage: "photo.on.rectangle") }
                .accessibilityIdentifier("chat_photo_choose")
        } label: {
            Group {
                if model.isPreparingPhoto { ProgressView().tint(Theme.Colors.accent) } else { Image(systemName: "photo").font(.title3) }
            }
            .frame(width: 32, height: 40)
        }
        .disabled(model.isPreparingPhoto)
        .accessibilityLabel("Add photo")
        .accessibilityIdentifier("chat_photo_button")
    }

    private func takePhoto() {
        switch AVCaptureDeviceAuthorization.status {
        case .denied, .restricted:
            photoAlert = (String(localized: "Camera Access Needed", bundle: .ui),
                          String(localized: "Allow camera access in Settings to take photos.", bundle: .ui))
        default: showCamera = true
        }
    }

    private func photoPreview(_ photo: ChatPhotoDraft) -> some View {
        LocalPhotoView(draft: photo, width: 72, height: 72)
            .accessibilityIdentifier("chat_photo_preview")
            .overlay(alignment: .topTrailing) {
                Button { model.removePhoto() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                        .frame(width: 32, height: 32)
                }
                .offset(x: 10, y: -10)
                .accessibilityLabel("Remove photo")
                .accessibilityIdentifier("chat_photo_remove")
            }
            .padding(.top, 6)
    }
}

/// What the chat list watches in its scroll geometry: sizes (to tell content/keyboard changes from
/// user scrolls) and whether the bottom edge is within reach.
private struct ChatScrollState: Equatable {
    var contentHeight: CGFloat
    var containerHeight: CGFloat
    var offsetY: CGFloat
    var nearBottom: Bool
    var gapBelow: CGFloat
    var nearTop: Bool
}
