import SwiftUI

struct HomeView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(AppRouter.self) private var router
    @State private var model = HomeModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    switch model.phase {
                    case .loading:
                        ProgressView().tint(Theme.Colors.accent).padding(.top, 40)
                    case .failed(let message):
                        VStack(spacing: 12) {
                            MessageText(text: message, kind: .error)
                            PrimaryButton(title: "Try again", id: "retry_button") { Task { await reload() } }
                        }
                        .padding(.top, 40)
                    case .loaded:
                        SavedDataNotice(saved: model.saved)
                        content
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            // Its own task: SwiftUI cancels the pull's task when the screen redraws, which cancelled the requests.
            .refreshable { await Task { await reload() }.value }
            .screenBackground()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("Xpenzes")
                        .font(Theme.display(28, .semibold))
                        .foregroundStyle(Theme.Colors.text)
                        .fixedSize()
                }
                // iOS 26 wraps bar items in Liquid Glass and squeezed the title to "…".
                .withoutGlassBackground()
                SavedDataSpinner(saved: model.saved)
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        FriendsView()
                    } label: {
                        Image(systemName: "person.2")
                    }
                    .accessibilityIdentifier("home_friends_button")
                    .accessibilityLabel("Friends")
                }
            }
            .toolbarBackground(Theme.Colors.background, for: .navigationBar)
        }
        // Rule 4: refresh whenever the tab is shown again.
        .onAppear { showSaved(); Task { await reload() } }
        // specs/balance-widget.md rule 3.1.
        .onChange(of: widgetTotals, initial: true) { _, totals in
            if let totals { BalanceWidgetUpdater.shared.save(totals) }
        }
        .screenIdentifier("home_screen")
    }

    /// specs/saved-data.md rules 2 and 3: before the first frame, with the remembered currency and rates.
    private func showSaved() {
        guard let id = session.userID else { return }
        if prefs.loadedFor != id { prefs.restore(userID: id) }
        model.open(userID: id)
    }

    private func reload() async {
        guard let id = session.userID else { return }
        await ExpenseDeleteQueue.shared.flush() // undo-delete.md rule 5: balances without it
        await model.load(userID: id)
    }

    /// The totals on screen, once both the debts and the home currency belong to this account. Never from
    /// saved data: old totals would get a new "Updated" time.
    private var widgetTotals: BalanceTotals? {
        guard let id = session.userID, model.phase == .loaded, model.saved == nil, model.userID == id, prefs.loadedFor == id else { return nil }
        let summary = BalanceSummary.summarize(model.data.debts, for: id, home: prefs.homeCurrency, value: prefs.converter.value)
        return BalanceTotals(owed: summary.owed, owe: summary.owe, currency: prefs.homeCurrency)
    }

    // MARK: Loaded content

    @ViewBuilder private var content: some View {
        let summary = session.userID.map { BalanceSummary.summarize(model.data.debts, for: $0, home: prefs.homeCurrency, value: prefs.converter.value) } ?? BalanceSummary()
        let stats = HomeStats.compute(model.data.activity, monthStart: HomeStats.startOfMonth(.now), home: prefs.homeCurrency) { prefs.converter.value($0, $1, savedRateToUSD: $2) }
        let home = prefs.homeCurrency

        Card {
            Text("Welcome back, \(model.data.firstName.lowercased()).")
                .font(Theme.display(Theme.FontSize.heading, .semibold))
                .foregroundStyle(Theme.Colors.text)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !model.data.hasGroups {
                Text("Create or join a group to start splitting expenses.")
                    .font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("home_empty")
            }

            HStack(alignment: .top) {
                Metric(label: "You are owed", value: Money.format(summary.owed, home), color: Theme.Colors.success,
                       note: "Shown in \(home.code)", id: "home_owed_total")
                Rectangle().fill(Theme.Colors.border).frame(width: 1, height: 56)
                Metric(label: "You owe", value: Money.format(summary.owe, home), color: Theme.Colors.danger,
                       note: "Shown in \(home.code)", id: "home_owe_total")
            }
            RatioBar(owed: summary.owed, owe: summary.owe)
        }

        // pending-expenses.md rule 8: pending expenses I paid or added; tap opens the group.
        if !model.data.toFinalize.isEmpty {
            Card {
                HStack {
                    Image(systemName: "hourglass").foregroundStyle(Theme.Colors.warning)
                    Text("To finalize: \(model.data.toFinalize.count)")
                        .font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    Spacer()
                }
                ForEach(model.data.toFinalize) { item in
                    Button {
                        router.selectedTab = .groups
                        router.groupsPath = [.group(id: item.groupID, name: item.groupName)]
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.description).font(Theme.body(Theme.FontSize.body, .medium))
                                    .foregroundStyle(Theme.Colors.text).lineLimit(1)
                                if let group = item.groupName {
                                    Text(group).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                                }
                            }
                            Spacer()
                            Text(PendingLogic.amountText(item.amount, item.currency, pending: true))
                                .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                        }
                    }
                    .accessibilityIdentifier("home_to_finalize_item_\(item.id)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home_to_finalize_row")
        }

        Card {
            HStack {
                Image(systemName: "wallet.bifold").foregroundStyle(Theme.Colors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total you've paid").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    Text(Money.format(stats.lifetimePaid, home)).font(Theme.body(Theme.FontSize.title, .semibold))
                        .foregroundStyle(Theme.Colors.text)
                        .accessibilityIdentifier("home_lifetime_paid")
                }
                Spacer()
            }
        }

        Card {
            HStack {
                Text("This month's spending").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                Spacer()
                Text(Money.format(stats.monthTotal, home)).font(Theme.body(Theme.FontSize.body, .semibold))
                    .foregroundStyle(Theme.Colors.text)
            }
            if stats.monthByCategory.isEmpty {
                Text("Your share of this month's expenses will show up here.")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let max = stats.monthByCategory.first?.amount ?? 1
                VStack(spacing: 12) {
                    ForEach(stats.monthByCategory) { row in
                        CategorySpendRow(category: .of(row.id), amount: row.amount, max: max, currency: home)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("home_category_list")
            }
        }

        // Rule 5: net per person across all groups, above "Balance by currency".
        let people = session.userID.map { BalanceSummary.byPerson(model.data.debts, for: $0, home: home, value: prefs.converter.value) } ?? []
        if !people.isEmpty {
            Card {
                Text("By person").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 12) {
                    ForEach(people) { person in
                        PersonNetRow(name: model.data.names[person.id] ?? String(localized: "Someone", bundle: .ui), person: person, currency: home)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("home_people_list")
            }
        }

        if !stats.currencyNets.isEmpty {
            Card {
                Text("Balance by currency").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(stats.currencyNets) { item in
                    HStack {
                        Text(item.currency.code).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.textMuted)
                        Spacer()
                        Text((item.net > 0 ? "+" : "") + Money.format(item.net, item.currency))
                            .font(Theme.body(Theme.FontSize.body, .semibold))
                            .foregroundStyle(item.net > 0 ? Theme.Colors.success : Theme.Colors.danger)
                    }
                }
            }
        }
    }
}

// MARK: - Pieces

/// "Sam owes you $15.00 · across 2 groups" / "You owe Kim $30.00".
private struct PersonNetRow: View {
    let name: String
    let person: PersonNet
    let currency: Currency

    var body: some View {
        let owesYou = person.net > 0
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                if person.groupCount > 1 {
                    Text(L10n.acrossGroups(person.groupCount))
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
            }
            Spacer()
            Text(owesYou ? "owes you \(Money.format(abs(person.net), currency))"
                         : "you owe \(Money.format(abs(person.net), currency))")
                .font(Theme.body(Theme.FontSize.body, .semibold))
                .foregroundStyle(owesYou ? Theme.Colors.success : Theme.Colors.danger)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home_person_row_\(person.id.uuidString.lowercased())")
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 14) { content }
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).stroke(Theme.Colors.border, lineWidth: 1))
    }
}

private struct Metric: View {
    let label: LocalizedStringKey
    let value: String
    let color: Color
    let note: LocalizedStringKey
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            Text(value).font(Theme.body(Theme.FontSize.heading, .semibold)).foregroundStyle(color)
                .minimumScaleFactor(0.6).lineLimit(1)
                .accessibilityIdentifier(id)
            Text(note).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RatioBar: View {
    let owed: Decimal
    let owe: Decimal

    var body: some View {
        let total = owed + owe
        let fraction = total > 0 ? NSDecimalNumber(decimal: owed / total).doubleValue : 0.5 // layout only
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Colors.danger.opacity(0.35))
                Capsule().fill(Theme.Colors.success).frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

private struct CategorySpendRow: View {
    let category: ExpenseCategory
    let amount: Decimal
    let max: Decimal
    let currency: Currency

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: category.systemImage).foregroundStyle(category.color).frame(width: 18)
                Text(category.label).font(Theme.body(Theme.FontSize.body)).foregroundStyle(Theme.Colors.text)
                Spacer()
                Text(Money.format(amount, currency)).font(Theme.body(Theme.FontSize.body, .medium))
                    .foregroundStyle(Theme.Colors.text)
            }
            GeometryReader { geo in
                let fraction = max > 0 ? NSDecimalNumber(decimal: amount / max).doubleValue : 0 // layout only
                Capsule().fill(category.color).frame(width: Swift.max(geo.size.width * 0.04, geo.size.width * fraction))
            }
            .frame(height: 6)
        }
    }
}
