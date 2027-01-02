import CoreImage.CIFilterBuiltins
import SwiftUI

struct GroupDetailView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(AppRouter.self) private var router
    @Environment(ChatUnreadStore.self) private var chatUnread
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: GroupDetailModel
    private let initialName: String?

    @State private var selectedExpense: GroupExpense?
    @State private var showInviteFriends = false
    @State private var showInviteLink = false
    @State private var showEdit = false
    @State private var memberToRemove: GroupMember?
    @State private var cardMember: GroupMember?
    @State private var settling: PairDebt?
    @State private var recurring: [RecurringExpense] = []
    @State private var exportFile: ShareFile?
    @State private var nothingToExport = false
    @State private var notInvolved = false
    /// specs/activity-log.md
    @State private var showActivity = false
    /// Rule 5: right after joining by invite, suggest adding the members as friends (once).
    @State private var showJoinHint = false
    @State private var showSummary = false
    /// Tapped in Stats; opens once that sheet is gone (one sheet at a time).
    @State private var expenseFromStats: Int?

    init(groupID: UUID, name: String?) {
        _model = State(initialValue: GroupDetailModel(groupID: groupID))
        initialName = name
    }

    private var me: UUID? { session.userID }
    private var info: GroupInfo? { model.data?.info }
    private var isOwner: Bool { info?.createdBy != nil && info?.createdBy == me }
    private var isDirect: Bool { info?.isDirect ?? false }

    /// Direct (1:1) groups are named after the other person.
    private var title: String {
        guard let data = model.data else { return initialName ?? String(localized: "Group", bundle: .ui) }
        if data.info.isDirect {
            let friend = data.members.first { $0.userID != me }?.firstName ?? String(localized: "Friend", bundle: .ui)
            return String(localized: "You & \(friend)", bundle: .ui)
        }
        return data.info.name
    }

    var body: some View {
        content
            .screenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task {
                if router.justJoinedGroupID == model.groupID {
                    showJoinHint = true
                    router.justJoinedGroupID = nil
                }
                await model.load()
                // A tapped chat push (notifications.md P5): open the chat once the title is known.
                if model.data != nil, router.takePendingChat(for: model.groupID) {
                    router.groupsPath.append(.chat(groupID: model.groupID, title: title))
                } else if model.data == nil, router.pendingChatGroupID == model.groupID {
                    router.pendingChatGroupID = nil // couldn't load: don't jump into the chat later
                }
                // A tapped comment push or row (notifications.md P13): open that expense's sheet.
                openPendingExpense()
                await model.loadFriendLinks(me: me)
                await model.startLive()
            }
            // A chat push tapped while this group is already showing.
            .onChange(of: router.pendingChatGroupID) { _, id in
                guard id == model.groupID, model.data != nil, router.takePendingChat(for: model.groupID) else { return }
                router.groupsPath.append(.chat(groupID: model.groupID, title: title))
            }
            // A comment push or row tapped while this group is already showing.
            .onChange(of: router.pendingExpense) { _, pending in
                guard pending?.groupID == model.groupID, model.data != nil else { return }
                openPendingExpense()
            }
            // Coming back from add/edit: show the change right away (realtime also catches it).
            .onAppear {
                chatUnread.refresh()
                if model.phase == .loaded { Task { await model.load(); await model.loadFriendLinks(me: me) } }
            }
            .onDisappear {
                Task { await model.stopLive() }
                finishDeletes()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { finishDeletes() }
                // What happened meanwhile never arrives live, the group being deleted included (rule 9).
                if phase == .active, model.phase == .loaded { Task { await model.load() } }
            }
            .refreshable {
                await model.load()
                await model.loadFriendLinks(me: me)
            }
            .sheet(item: $selectedExpense) { expense in
                ExpenseDetailSheet(expense: expense, model: model, me: me, owner: info?.createdBy,
                                   onEdit: { router.groupsPath.append(.addExpense(groupID: model.groupID, expenseID: expense.id)) },
                                   onAddAgain: { router.groupsPath.append(.copyExpense(groupID: model.groupID, expenseID: expense.id)) })
            }
            .sheet(isPresented: $showInviteFriends) { InviteFriendsSheet(model: model) }
            .sheet(item: $cardMember) { MemberPayCardSheet(member: $0) }
            .sheet(item: $exportFile) { ShareSheet(url: $0.url) }
            .alert("Nothing to Export", isPresented: $nothingToExport) { Button("OK") {} } message: {
                Text("This group has no expenses yet.")
            }
            .sheet(item: $settling) { debt in SettleUpSheet(debt: debt, groupName: title, model: model, me: me) }
            .alert("Permission Denied", isPresented: $notInvolved) { Button("OK") {} } message: {
                Text("Only the two people in this debt can settle it.")
            }
            .sheet(isPresented: $showSummary, onDismiss: openExpenseFromStats) {
                GroupSummarySheet(model: model, me: me, title: title) { expenseFromStats = $0 }
            }
            .sheet(isPresented: $showInviteLink) { InviteLinkSheet(model: model, isOwner: isOwner) }
            .sheet(isPresented: $showActivity) { ActivitySheet(groupID: model.groupID) }
            .sheet(isPresented: $showEdit) {
                EditGroupSheet(model: model, isOwner: isOwner, title: title, recurring: $recurring) { router.backToGroups() }
            }
            .confirmationDialog("Remove member", isPresented: .constant(memberToRemove != nil), presenting: memberToRemove) { member in
                Button("Remove \(member.firstName)", role: .destructive) {
                    Task { await model.removeMember(member); memberToRemove = nil }
                }
                Button("Cancel", role: .cancel) { memberToRemove = nil }
            } message: { member in
                Text("Remove \(member.displayName) from the group?")
            }
            // The edit sheet shows its own: an alert can't open under a sheet.
            .alert("Something went wrong", isPresented: .constant(model.actionError != nil && !showEdit)) {
                Button("OK") { model.actionError = nil }
            } message: { Text(model.actionError ?? "") }
            .screenIdentifier("group_detail_screen")
    }

    /// undo-delete.md rule 5: leaving the screen or the app runs a waiting delete now. The
    /// background task keeps the app alive until the request is done.
    private func finishDeletes() {
        guard model.balancesUpdating else { return }
        let time = BackgroundTime(name: "delete-expense")
        Task {
            await model.finishDeletes()
            time.end()
        }
    }

    /// P13: shows the waiting expense once the list is loaded. Not in the list (deleted since) or
    /// the group couldn't load: stay on the group, no sheet.
    private func openPendingExpense() {
        guard let id = router.takePendingExpense(for: model.groupID) else { return }
        if let expense = model.data?.expenses.first(where: { $0.id == id }) { selectedExpense = expense }
    }

    private func openExpenseFromStats() {
        guard let id = expenseFromStats else { return }
        expenseFromStats = nil
        if let expense = model.data?.expenses.first(where: { $0.id == id }) { selectedExpense = expense }
    }

    /// Rule 4: the group's expenses as CSV, then the share sheet.
    private func export(_ data: GroupDetailData) {
        guard !data.expenses.isEmpty else { nothingToExport = true; return }
        let csv = GroupCSV.build(expenses: data.expenses, members: data.people, shares: data.shares)
        do { exportFile = ShareFile(url: try GroupCSV.write(csv, name: GroupCSV.fileName(group: title))) }
        catch { model.actionError = String(localized: "Could not create the CSV file.", bundle: .ui) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let data = openData {
                Button { export(data) } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Export CSV")
                    .accessibilityIdentifier("export_csv_button")
            }
            if openData != nil {
                Button { showActivity = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("Activity")
                    .accessibilityIdentifier("group_activity_button")
            }
            if openData != nil, !isDirect {
                Button { showInviteLink = true } label: { Image(systemName: "qrcode") }
                    .accessibilityLabel("Invite link")
                    .accessibilityIdentifier("invite_link_button")
                if isOwner {
                    Button("Edit") { showEdit = true }
                        .accessibilityIdentifier("group_edit_button")
                } else {
                    // Everyone else: the same sheet with only Archive and Leave.
                    Button { showEdit = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Group settings")
                        .accessibilityIdentifier("group_settings_button")
                }
            }
        }
    }

    /// Nil once the group is gone: nothing in the toolbar works any more.
    private var openData: GroupDetailData? { model.closed == nil ? model.data : nil }

    /// Rule 9: nothing stays open over the notice.
    private func closeSheets() {
        selectedExpense = nil
        expenseFromStats = nil
        settling = nil
        cardMember = nil
        memberToRemove = nil
        exportFile = nil
        showInviteFriends = false
        showInviteLink = false
        showEdit = false
        showActivity = false
        showSummary = false
        nothingToExport = false
        notInvolved = false
    }

    private var content: some View {
        Group {
            if let closed = model.closed {
                GroupGoneNotice(reason: closed, idPrefix: "group") { router.backToGroups() }
            } else {
                openContent
            }
        }
        .onChange(of: model.closed) { closeSheets() }
    }

    @ViewBuilder private var openContent: some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(Theme.Colors.accent)
        case .failed(let message):
            VStack(spacing: 12) {
                MessageText(text: message, kind: .error)
                PrimaryButton(title: "Try again", id: "retry_button") { Task { await model.load() } }
            }
            .padding(20)
        case .loaded:
            if let data = model.data { loaded(data) }
        }
    }

    private func loaded(_ data: GroupDetailData) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    header
                    if let description = data.info.description, !isDirect {
                        Text(description).font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
                    }
                    membersSection(data)
                    // undo-delete.md: these still include the expense until its delete is done.
                    balancesSection(data)
                        .opacity(model.balancesUpdating ? 0.4 : 1)
                        .disabled(model.balancesUpdating)
                    RecurringSection(groupID: model.groupID,
                                     refreshKey: ["\(data.expenses.count)"] + data.members.map(\.userID.uuidString), items: $recurring)
                    expensesSection(data)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 96)
            }

            VStack(alignment: .trailing, spacing: 12) {
                if let undoable = model.undoable {
                    UndoDeleteBar(waiting: undoable) { model.undoDelete() }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                NavigationLink(value: GroupsRoute.addExpense(groupID: model.groupID, expenseID: nil)) {
                    Label("Add expense", systemImage: "plus")
                        .font(Theme.body(Theme.FontSize.body, .semibold))
                        .foregroundStyle(Theme.Colors.background)
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .background(Theme.Colors.accent, in: Capsule())
                }
                .accessibilityIdentifier("add_expense_button")
            }
            .padding(20)
            .animation(.default, value: model.undoable)
        }
    }

    // MARK: Header

    /// At the accessibility text sizes the title gets its own line, with the buttons under it: side
    /// by side there is no room for a word, and they broke letter by letter.
    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                // Capped like the system's own large titles, so an ordinary word still fits on a line.
                titleText.dynamicTypeSize(...DynamicTypeSize.accessibility3)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 20) { statsButton; chatButton }
                    VStack(alignment: .leading, spacing: 12) { statsButton; chatButton }
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                titleText
                Spacer()
                statsButton
                chatButton
            }
        }
    }

    private var titleText: some View {
        Text(title).font(Theme.display(30, .semibold)).foregroundStyle(Theme.Colors.text)
            .accessibilityIdentifier("group_title")
    }

    /// specs/group-summary.md
    private var statsButton: some View {
        Button { showSummary = true } label: {
            Label("Stats", systemImage: "chart.pie")
                .font(Theme.body(Theme.FontSize.small, .medium))
        }
        .accessibilityIdentifier("group_summary_button")
    }

    private var chatButton: some View {
        HStack(spacing: 6) {
            NavigationLink(value: GroupsRoute.chat(groupID: model.groupID, title: title)) {
                Label("Chat", systemImage: "bubble.left.and.bubble.right")
                    .font(Theme.body(Theme.FontSize.small, .medium))
            }
            .accessibilityIdentifier("group_chat_button")
            ChatUnreadBadge(count: chatUnread.count(for: model.groupID), id: "group_chat_unread_badge")
        }
    }

    // MARK: Members (sub-slice 5)

    private func membersSection(_ data: GroupDetailData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if showJoinHint && !isDirect && model.friendLinksLoaded
                && data.members.contains(where: { model.friendState(of: $0, me: me) == MemberFriendState.notFriends }) {
                joinFriendsHint
            }
            HStack {
                SectionTitle("Members")
                Spacer()
                if !isDirect {
                    Button { showInviteFriends = true } label: { Label("Invite", systemImage: "person.badge.plus") }
                        .font(Theme.body(Theme.FontSize.small, .medium))
                        .accessibilityIdentifier("invite_friend_button")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(data.members) { member in
                        let removable = isOwner && !isDirect && member.userID != me
                        // Chip and its friend control stay together, so it's clear whose button it is.
                        HStack(spacing: 4) {
                            Button {
                                if removable { memberToRemove = member }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(member.userID == me ? String(localized: "You", bundle: .ui) : member.firstName)
                                        .font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text)
                                    if member.userID == data.info.createdBy && !isDirect {
                                        Image(systemName: "crown.fill").font(.caption2).foregroundStyle(Theme.Colors.warning)
                                    }
                                    if removable {
                                        Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(Theme.Colors.textMuted)
                                    }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Theme.Colors.fill, in: Capsule())
                            }
                            .disabled(!removable)
                            .accessibilityIdentifier(removable ? "remove_member_button_\(member.userID.uuidString.lowercased())" : "member_\(member.userID.uuidString.lowercased())")
                            if member.hasPayCard(me: me) {
                                Button { cardMember = member } label: {
                                    Image(systemName: "creditcard").font(.caption).foregroundStyle(Theme.Colors.accent)
                                        .padding(6)
                                }
                                .accessibilityLabel("How \(member.firstName) likes to be paid")
                                .accessibilityIdentifier("member_card_button_\(member.userID.uuidString.lowercased())")
                            }
                            if !isDirect { friendControl(for: member) }
                        }
                    }
                }
            }
            .accessibilityIdentifier("members_button")
        }
    }

    /// Rule 5: add / accept / pending next to each member who isn't already a friend.
    @ViewBuilder private func friendControl(for member: GroupMember) -> some View {
        let id = member.userID.uuidString.lowercased()
        // Nothing until my friendships have loaded, so existing friends never flash "+ Friend".
        switch model.friendLinksLoaded ? model.friendState(of: member, me: me) : nil {
        case .notFriends:
            Button { Task { await model.sendFriendRequest(to: member, me: me) } } label: {
                friendPill("+ Friend")
            }
            .accessibilityLabel("Add \(member.firstName) as a friend")
            .accessibilityIdentifier("member_add_friend_button_\(id)")
        case .incoming(let requestID):
            Button { Task { await model.acceptFriendRequest(requestID, from: member, me: me) } } label: {
                friendPill("Accept")
            }
            .accessibilityLabel("Accept \(member.firstName)'s friend request")
            .accessibilityIdentifier("member_accept_friend_button_\(id)")
        case .requested:
            Text("Requested").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                .accessibilityIdentifier("member_friend_status_\(id)")
        case .friends, nil:
            EmptyView()
        }
    }

    /// Text button sized for a 44 pt tap target (the visible pill is smaller).
    private func friendPill(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.Colors.accent.opacity(0.12), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private var joinFriendsHint: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.2.fill").foregroundStyle(Theme.Colors.accent)
            Text("You joined this group. Tap + next to someone to send them a friend request.")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.text)
            Spacer(minLength: 0)
            Button { showJoinHint = false } label: { Image(systemName: "xmark").font(.caption).foregroundStyle(Theme.Colors.textMuted) }
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("join_friends_hint_dismiss")
        }
        .padding(12)
        .background(Theme.Colors.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .screenIdentifier("join_friends_hint")
    }

    // MARK: Balances (sub-slice 2; Settle Up and Remind come with settle-up)

    private func balancesSection(_ data: GroupDetailData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Balances")
            if data.debts.isEmpty && !data.expenses.contains(where: \.isPending) {
                Text("Everyone is square! No open debts. ✓")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            }
            ForEach(data.debts) { debt in
                let name: (UUID) -> String = { id in
                    id == me ? String(localized: "You", bundle: .ui) : data.members.first { $0.userID == id }?.firstName ?? String(localized: "Someone", bundle: .ui)
                }
                let involved = debt.debtorID == me || debt.creditorID == me
                let color = debt.creditorID == me ? Theme.Colors.success : (debt.debtorID == me ? Theme.Colors.danger : Theme.Colors.text)
                let detail: String? = debt.currency == nil
                    ? GroupDetailLogic.formula(debt.breakdown)
                    : (debt.currency != prefs.homeCurrency
                        ? "≈ \(Money.format(prefs.converter.value(debt), prefs.homeCurrency)) \(prefs.homeCurrency.code)"
                        : nil)
                Button {
                    // Rule 2: only the two people in the debt.
                    if involved { settling = debt } else { notInvolved = true }
                } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.debt(debtor: name(debt.debtorID), creditor: name(debt.creditorID),
                                       debtorIsMe: debt.debtorID == me, creditorIsMe: debt.creditorID == me))
                            .font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                        if let detail { Text(detail).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted) }
                    }
                    Spacer()
                    Text(Money.format(debt.amount, debt.amountCurrency))
                        .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(color)
                }
                .padding(14)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .stroke(involved ? Theme.Colors.accent.opacity(0.4) : Theme.Colors.border, lineWidth: 1))
                }
                .accessibilityIdentifier("debt_row_\(debt.debtorID.uuidString.lowercased())_\(debt.creditorID.uuidString.lowercased())")
                if let note = PendingLogic.pairNote(debt.debtorID, debt.creditorID, expenses: data.expenses, shares: data.shares) {
                    pendingNote(note)
                }
            }
            // pending-expenses.md rule 7: a pair with only pending expenses between them (no Settle Up).
            ForEach(PendingLogic.pendingOnlyPairs(expenses: data.expenses, shares: data.shares, debts: data.debts,
                                                  members: Set(data.members.map(\.userID)))) { pair in
                let name: (UUID) -> String = { id in
                    id == me ? String(localized: "You", bundle: .ui) : data.members.first { $0.userID == id }?.firstName ?? String(localized: "Someone", bundle: .ui)
                }
                if let note = PendingLogic.pairNote(pair.a, pair.b, expenses: data.expenses, shares: data.shares) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(name(pair.a)) & \(name(pair.b))")
                            .font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                        pendingNote(note)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pending_pair_\(pair.a.uuidString.lowercased())_\(pair.b.uuidString.lowercased())")
                }
            }
        }
    }

    private func pendingNote(_ note: PendingLogic.PairNote) -> some View {
        Label(PendingLogic.noteText(note), systemImage: "hourglass")
            .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.warning)
            .padding(.horizontal, 4)
    }

    // MARK: Expenses (sub-slices 1, 3, 4)

    private func expensesSection(_ data: GroupDetailData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Expenses")
            if !data.expenses.isEmpty {
                @Bindable var model = model
                XTextField(placeholder: "Search expenses", text: $model.query, id: "expense_search_field")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(GroupDetailLogic.usedCategories(data.expenses)) { category in
                            let on = model.categoryFilter == category.id
                            Button {
                                model.categoryFilter = on ? nil : category.id
                            } label: {
                                Label(category.label, systemImage: category.systemImage)
                                    .font(Theme.body(Theme.FontSize.small, .medium))
                                    .foregroundStyle(on ? Theme.Colors.background : category.color)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(on ? category.color : category.color.opacity(0.12), in: Capsule())
                            }
                            .accessibilityIdentifier("category_filter_\(category.id)")
                        }
                    }
                }
            }
            // The empty text sits inside the list so expense_list exists when empty too (as on Android).
            LazyVStack(spacing: 8) {
                if data.expenses.isEmpty {
                    Text("No expenses yet. Add the first one!")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                } else if model.visibleExpenses.isEmpty {
                    Text("No expenses match.").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                ForEach(model.visibleExpenses) { expense in
                    Button { selectedExpense = expense } label: { ExpenseRow(expense: expense, members: data.people, me: me) }
                        .accessibilityIdentifier("expense_row_\(expense.id)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("expense_list")
        }
    }
}

// MARK: - Pieces

private struct SectionTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
    }
}

private struct ExpenseRow: View {
    let expense: GroupExpense
    let members: [GroupMember]
    let me: UUID?

    var body: some View {
        let category = ExpenseCategory.of(expense.isSettlement ? "settlement" : expense.category)
        let mainPayer = expense.paidBy == me ? String(localized: "You", bundle: .ui) : members.first { $0.userID == expense.paidBy }?.firstName ?? String(localized: "Someone", bundle: .ui)
        let payer = GroupDetailLogic.payerLabel(expense, mainPayer: mainPayer)
        HStack(spacing: 12) {
            Image(systemName: category.systemImage)
                .foregroundStyle(category.color)
                .frame(width: 40, height: 40)
                .background(category.color.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.description).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text).lineLimit(1)
                Text("\(payer) paid · \(expense.createdAt.formatted(.dateTime.day().month().year().locale(L10n.locale)))")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                if expense.isPending {
                    Text("Not in balances yet").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.warning)
                }
            }
            Spacer()
            if expense.receiptPath != nil { Image(systemName: "paperclip").font(.caption).foregroundStyle(Theme.Colors.textMuted) }
            if expense.commentCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "bubble.left")
                    Text("\(expense.commentCount)")
                }
                .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.comments(expense.commentCount))
                .accessibilityIdentifier("expense_comment_count_\(expense.id)")
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(PendingLogic.amountText(expense.amount, expense.currency, pending: expense.isPending))
                    .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                if expense.isPending { PendingChip(id: "pending_chip_\(expense.id)") }
            }
        }
        .padding(12)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
    }
}

/// Sub-slice 4: details, splits, receipt photo, delete (edit arrives with add-expense).
private struct ExpenseDetailSheet: View {
    let expense: GroupExpense
    let model: GroupDetailModel
    let me: UUID?
    let owner: UUID?
    let onEdit: () -> Void
    let onAddAgain: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var receiptURL: URL?
    @State private var receiptError: String?
    @State private var comments: CommentsModel
    @State private var showFinalize = false
    @State private var safety: SafetyRequest?
    /// Counts the layout changes that can move the comment composer behind the keyboard.
    @State private var layoutChange = 0

    init(expense: GroupExpense, model: GroupDetailModel, me: UUID?, owner: UUID?, onEdit: @escaping () -> Void,
         onAddAgain: @escaping () -> Void) {
        self.expense = expense
        self.model = model
        self.me = me
        self.owner = owner
        self.onEdit = onEdit
        self.onAddAgain = onAddAgain
        _comments = State(initialValue: CommentsModel(expenseID: expense.id, groupID: model.groupID, me: me))
    }

    /// specs/chat-safety.md: someone else's expense can be reported.
    @ViewBuilder private func reportButton(_ members: [GroupMember]) -> some View {
        let author = expense.createdBy ?? expense.paidBy
        if let me, author != me, !expense.isSettlement {
            let person = members.first { $0.userID == author }.map { SafetyPerson(id: $0.userID, name: $0.fullName) }
            Button { safety = .report(.expense(expense.id, by: person)) } label: {
                Label("Report", systemImage: "flag").foregroundStyle(Theme.Colors.textMuted)
            }
            .font(Theme.body(Theme.FontSize.small, .medium))
            .accessibilityIdentifier("expense_report_button")
        }
    }

    private func payersList(_ members: [GroupMember]) -> some View {
        VStack(spacing: 8) {
            ForEach(expense.payers, id: \.userID) { payer in
                HStack {
                    Text(payer.userID == me ? String(localized: "You", bundle: .ui) : members.first { $0.userID == payer.userID }?.displayName ?? String(localized: "Someone", bundle: .ui))
                        .foregroundStyle(Theme.Colors.text)
                    Spacer()
                    Text(Money.format(payer.amount, expense.currency)).foregroundStyle(Theme.Colors.textMuted)
                }
                .font(Theme.body())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("expense_payer_\(payer.userID.uuidString.lowercased())")
            }
        }
        .padding(14)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("expense_payers_list")
    }

    var body: some View {
        let members = model.data?.people ?? []
        let category = ExpenseCategory.of(expense.isSettlement ? "settlement" : expense.category)
        let shares = (model.data?.shares ?? []).filter { $0.expenseID == expense.id && $0.amount > 0 }
        let mainPayer = members.first { $0.userID == expense.paidBy }?.displayName ?? String(localized: "Unknown member", bundle: .ui)
        let payer = GroupDetailLogic.payerLabel(expense, mainPayer: mainPayer)
        let canManage = GroupDetailLogic.canManage(expense, me: me, owner: owner)

        NavigationStack {
            ScrollViewReader { scroll in ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(category.label, systemImage: category.systemImage).foregroundStyle(category.color)
                        .font(Theme.body(Theme.FontSize.small, .medium))
                    Text(expense.description).font(Theme.display(28, .semibold)).foregroundStyle(Theme.Colors.text)
                    Text("Paid by \(payer) · \(expense.createdAt.formatted(.dateTime.day().month().year().locale(L10n.locale)))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    if let addedBy = GroupDetailLogic.addedByText(expense, members: members, me: me) {
                        Text(addedBy)
                            .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                            .accessibilityIdentifier("expense_added_by_text")
                    }
                    HStack(spacing: 8) {
                        Text(PendingLogic.amountText(expense.amount, expense.currency, pending: expense.isPending))
                            .font(Theme.body(Theme.FontSize.heading, .semibold)).foregroundStyle(Theme.Colors.text)
                        if expense.isPending { PendingChip(id: "expense_detail_pending_chip") }
                    }
                    // pending-expenses.md: what the quote was, and that it isn't counted yet.
                    if expense.isPending {
                        Text("Not in balances yet. It's added once it's finalized.")
                            .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.warning)
                    } else if let quoted = expense.quotedAmount {
                        Text("Quoted \(Money.format(quoted, expense.currency))")
                            .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                            .accessibilityIdentifier("expense_quoted_text")
                    }
                    if expense.isPending && canManage {
                        PrimaryButton(title: "Finalize", id: "finalize_button_\(expense.id)") { showFinalize = true }
                    }

                    // multiple-payers.md: who paid what, then the shares under their own title.
                    if !expense.payers.isEmpty {
                        Text("Paid by").font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                        payersList(members)
                        Text("Split").font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                    }
                    if !shares.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(shares, id: \.userID) { share in
                                HStack {
                                    Text(share.userID == me ? String(localized: "You", bundle: .ui) : members.first { $0.userID == share.userID }?.displayName ?? String(localized: "Someone", bundle: .ui))
                                        .foregroundStyle(Theme.Colors.text)
                                    Spacer()
                                    Text(PendingLogic.amountText(share.amount, expense.currency, pending: expense.isPending))
                                        .foregroundStyle(Theme.Colors.textMuted)
                                }
                                .font(Theme.body())
                            }
                        }
                        .padding(14)
                        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    }

                    // specs/expense-notes.md rule 4.
                    if let note = expense.note {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Note").font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.textMuted)
                            Text(verbatim: note).font(Theme.body()).foregroundStyle(Theme.Colors.text)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("expense_note_text")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    }

                    if let path = expense.receiptPath {
                        if let receiptURL {
                            AsyncImage(url: receiptURL) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                                .accessibilityIdentifier("receipt_image")
                        } else {
                            Button {
                                Task {
                                    do { receiptURL = try await GroupDetailAPI.receiptURL(path: path) }
                                    catch { receiptError = String(localized: "Could not load the receipt photo.", bundle: .ui) }
                                }
                            } label: { Label("View receipt", systemImage: "doc.text.image") }
                                .accessibilityIdentifier("view_receipt_button")
                        }
                        if let receiptError { MessageText(text: receiptError, kind: .error) }
                    }

                    CommentsSection(model: comments, me: me, scroll: scroll, layoutChange: layoutChange)

                    if canManage || !expense.isSettlement {
                        HStack(spacing: 20) {
                            if canManage && !expense.isSettlement {
                                Button {
                                    dismiss()
                                    onEdit()
                                } label: { Label("Edit", systemImage: "pencil") }
                                    .accessibilityIdentifier("expense_edit_button")
                            }
                            // specs/duplicate-expense.md rule 1: for every member, not only who may edit.
                            if !expense.isSettlement {
                                Button {
                                    dismiss()
                                    onAddAgain()
                                } label: { Label("Add again", systemImage: "plus.square.on.square") }
                                    .accessibilityIdentifier("expense_add_again_button")
                            }
                            Spacer()
                            if canManage {
                                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash").foregroundStyle(Theme.Colors.danger) }
                                    .accessibilityIdentifier("expense_delete_button")
                                    // On the button itself, so it opens there and not at the top of the sheet.
                                    .confirmationDialog("Delete this expense?", isPresented: $confirmDelete, titleVisibility: .visible) {
                                        Button("Delete", role: .destructive) {
                                            dismiss()
                                            model.deleteExpense(expense)
                                        }
                                    } message: { Text("You'll have a few seconds to undo.") }
                            }
                        }
                        .font(Theme.body(Theme.FontSize.body, .medium))
                        .padding(.top, 8)
                    }
                    reportButton(members)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // containerSize excludes the insets, so it shrinks when the keyboard opens.
            .onScrollGeometryChange(for: CommentsLayout.self) {
                CommentsLayout(contentHeight: $0.contentSize.height, visibleHeight: $0.containerSize.height)
            } action: { old, new in
                if new.needsReveal(after: old) { layoutChange += 1 }
            } }
            .screenBackground()
            .scrollDismissesKeyboard(.interactively)
            // Subscribe first so nothing between the load and the subscription is missed; the channel
            // goes away with the sheet.
            .task {
                await comments.startLive()
                await comments.load()
            }
            .onDisappear { Task { await comments.stopLive() } }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .safetyDialogs($safety)
            .sheet(isPresented: $showFinalize) {
                FinalizeExpenseSheet(groupID: model.groupID, expense: expense, shares: model.data?.shares ?? [], members: members, me: me,
                                     onEditSplit: {
                                         dismiss()
                                         onEdit()
                                     },
                                     onFinalized: {
                                         dismiss()
                                         Task { await model.load() }
                                     })
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct InviteFriendsSheet: View {
    let model: GroupDetailModel
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var friends: [FriendProfile]?
    @State private var invited: Set<UUID> = []

    var body: some View {
        NavigationStack {
            List {
                if friends?.isEmpty == true {
                    Text("All your friends are already in this group, or you haven't added any yet.")
                        .foregroundStyle(Theme.Colors.textMuted)
                }
                ForEach(friends ?? []) { friend in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(friend.displayName)
                            if let username = friend.username {
                                Text("@\(username)").font(.caption).foregroundStyle(Theme.Colors.textMuted)
                            }
                        }
                        Spacer()
                        if invited.contains(friend.id) {
                            Text("Invited").foregroundStyle(Theme.Colors.success)
                        } else {
                            Button("Invite") {
                                Task { if await model.invite(friend) { invited.insert(friend.id) } }
                            }
                            .accessibilityIdentifier("invite_\(friend.id.uuidString.lowercased())")
                        }
                    }
                }
            }
            .overlay { if friends == nil { ProgressView() } }
            .navigationTitle("Invite friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .task {
                guard let me = session.userID else { friends = []; return }
                friends = (try? await GroupDetailAPI.friendsToInvite(userID: me, groupID: model.groupID)) ?? []
            }
        }
    }
}

/// Sub-slice 6: link + QR, copy, share, owner reset (confirmed first).
private struct InviteLinkSheet: View {
    let model: GroupDetailModel
    let isOwner: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @State private var copied = false

    private func inviteMessage(_ url: String) -> String {
        guard let name = model.data?.info.name else { return String(localized: "Join our group on Xpenzes: \(url)", bundle: .ui) }
        return String(localized: "Join \"\(name)\" on Xpenzes: \(url)", bundle: .ui)
    }

    var body: some View {
        let code = model.data?.info.inviteCode
        let url = code.map(Invite.url(code:))
        NavigationStack {
            VStack(spacing: 20) {
                if let url {
                    if let qr = QRCode.image(for: url) {
                        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                            .frame(width: 200, height: 200)
                            .padding(12).background(.white, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                            .accessibilityLabel("Invite QR code")
                            .accessibilityIdentifier("invite_qr")
                    }
                    Text(url).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .textSelection(.enabled).multilineTextAlignment(.center)
                        .accessibilityIdentifier("invite_link_text")
                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = url
                            copied = true
                        } label: { Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                            .accessibilityIdentifier("invite_copy_button")
                        ShareLink(item: inviteMessage(url)) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    if isOwner {
                        Button(role: .destructive) { confirmReset = true } label: { Text("Reset link").foregroundStyle(Theme.Colors.danger) }
                            .accessibilityIdentifier("invite_reset_button")
                            .confirmationDialog("Reset invite link?", isPresented: $confirmReset, titleVisibility: .visible) {
                                Button("Reset", role: .destructive) { Task { await model.resetInvite(); copied = false } }
                            } message: { Text("The current link and QR code will stop working.") }
                    }
                } else {
                    Text("This group has no invite link.").foregroundStyle(Theme.Colors.textMuted)
                }
            }
            .font(Theme.body())
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackground()
            .navigationTitle("Invite link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}

/// Sub-slice 7: the owner renames / edits description / deletes the group; every member archives it
/// for themselves or leaves. Not used for direct groups.
private struct EditGroupSheet: View {
    let model: GroupDetailModel
    let isOwner: Bool
    let title: String
    /// leave-group.md rule 4 warns when leaving stops one of these.
    @Binding var recurring: [RecurringExpense]
    /// Archived, left or deleted: the group's screen closes too.
    let onGone: () -> Void
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var saving = false
    @State private var confirmDelete = false
    /// leave-group.md: the confirmation, with rule 4's owner line when I own the group.
    @State private var confirmLeave = false
    @State private var leaveNewOwnerName: String?
    /// specs/group-currency.md rule 3; nil (row hidden) until loaded, or if it can't be (rule 7).
    @State private var currency: Currency?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if isOwner {
                        XTextField(placeholder: "Group name", text: $name, id: "group_name_field").textInputAutocapitalization(.words)
                        XTextField(placeholder: "Description", text: $description, id: "group_description_field")
                            .textInputAutocapitalization(.sentences)
                        if let current = currency {
                            GroupCurrencyPicker(currency: Binding(get: { current }, set: { currency = $0 }))
                        }
                        PrimaryButton(title: "Save", id: "group_save_button", isLoading: saving) {
                            Task {
                                saving = true
                                if await model.update(name: name, description: description, defaultCurrency: currency) { dismiss() }
                                saving = false
                            }
                        }
                    }
                    VStack(spacing: 4) {
                        if let archived = model.isArchived { archiveButton(archived: archived) }
                        leaveButton
                        if isOwner { deleteButton }
                    }
                    .padding(.top, isOwner ? 24 : 0)
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle(isOwner ? "Edit group" : "Group settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() }.disabled(model.leaving) } }
            // Stay open while leaving, so a refusal has somewhere to show.
            .interactiveDismissDisabled(model.leaving)
            .onAppear {
                name = model.data?.info.name ?? ""
                description = model.data?.info.description ?? ""
            }
            // The group screen loads them only once their section scrolls into view.
            .task { if let items = try? await RecurringAPI.list(groupID: model.groupID) { recurring = items } }
            .task(id: isOwner) { if isOwner, currency == nil { currency = await GroupCurrency.load(groupID: model.groupID) } }
            .alert("You can't leave yet", isPresented: .constant(model.leaveBlocker != nil)) {
                Button("OK") { model.leaveBlocker = nil }
            } message: { Text(model.leaveBlocker?.message ?? "") }
            .alert("Something went wrong", isPresented: .constant(model.actionError != nil)) {
                Button("OK") { model.actionError = nil }
            } message: { Text(model.actionError ?? "") }
        }
    }

    private func close() {
        dismiss()
        onGone()
    }

    // MARK: Archive (specs/archive-group.md)

    private func archiveButton(archived: Bool) -> some View {
        Button {
            Task { if await model.setArchived(!archived), !archived { close() } }
        } label: {
            HStack(spacing: 8) {
                if model.savingArchived { ProgressView().tint(Theme.Colors.accent) }
                if archived { Label("Unarchive group", systemImage: "tray.and.arrow.up") }
                else { Label("Archive group", systemImage: "archivebox") }
            }
            .font(Theme.body(Theme.FontSize.body, .semibold))
            .foregroundStyle(Theme.Colors.accent)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(model.savingArchived)
        .accessibilityIdentifier(archived ? "unarchive_group_button" : "archive_group_button")
    }

    // MARK: Leave (specs/leave-group.md)

    private var leaveButton: some View {
        Button(role: .destructive) {
            switch model.leaveCheck(me: session.userID) {
            case .blocked(let blocker):
                model.leaveBlocker = blocker
            case .allowed(let newOwner):
                leaveNewOwnerName = newOwner.flatMap { id in model.data?.members.first { $0.userID == id }?.fullName }
                confirmLeave = true
            case nil:
                break
            }
        } label: {
            HStack(spacing: 8) {
                if model.leaving { ProgressView().tint(Theme.Colors.danger) }
                Label("Leave group", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .font(Theme.body(Theme.FontSize.body, .semibold))
            .foregroundStyle(Theme.Colors.danger)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(model.leaving || model.balancesUpdating)
        .accessibilityIdentifier("leave_group_button")
        // On the button itself, so it opens there and not at the top of the sheet.
        .confirmationDialog(String(localized: "Leave \(title)?", bundle: .ui), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                Task { if await model.leave(userID: session.userID) { close() } }
            }
            .accessibilityIdentifier("leave_group_confirm_button")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LeaveGroupLogic.confirmMessage(newOwnerName: leaveNewOwnerName,
                                                stopsRepeating: recurring.contains { $0.involves(session.userID) }))
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: {
            Label("Delete group", systemImage: "trash")
                .font(Theme.body(Theme.FontSize.body, .semibold))
                .foregroundStyle(Theme.Colors.danger)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityIdentifier("group_delete_button")
        .confirmationDialog("Delete this group?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) {
                Task {
                    if await model.deleteGroup() {
                        close()
                    }
                }
            }
        } message: { Text("It disappears for everyone, with its expenses, chat and photos. Any member can restore it from Recently deleted in Groups for 31 days. After that it's gone for good.") }
    }
}

enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
