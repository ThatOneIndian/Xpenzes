import SwiftUI

struct HomeView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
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
                        content
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .refreshable { await reload() }
            .screenBackground()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("Xpenzes")
                        .font(Theme.display(28, .semibold))
                        .foregroundStyle(Theme.Colors.text)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        FriendsPlaceholderView()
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
        .onAppear { Task { await reload() } }
        .screenIdentifier("home_screen")
    }

    private func reload() async {
        guard let id = session.userID else { return }
        await model.load(userID: id)
    }

    // MARK: Loaded content

    @ViewBuilder private var content: some View {
        let summary = session.userID.map { BalanceSummary.summarize(model.debts, for: $0, toHome: prefs.toHome) } ?? BalanceSummary()
        let stats = HomeStats.compute(model.activity, monthStart: HomeStats.startOfMonth(.now)) { prefs.toHome($0, $1) }
        let home = prefs.homeCurrency

        Card {
            Text("Welcome back, \(model.firstName.lowercased()).")
                .font(Theme.display(Theme.FontSize.heading, .semibold))
                .foregroundStyle(Theme.Colors.text)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !model.hasGroups {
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
    let label: String
    let value: String
    let color: Color
    let note: String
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

/// Temporary destination until the friends slice.
struct FriendsPlaceholderView: View {
    var body: some View {
        Text("Friends are coming next.")
            .font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
            .screenBackground()
            .navigationTitle("Friends")
    }
}
