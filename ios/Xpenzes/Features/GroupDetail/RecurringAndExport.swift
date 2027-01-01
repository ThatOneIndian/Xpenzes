import SwiftUI
import Supabase

/// CSV rules (legacy utils/csv.ts, shared/fixtures/csv.json).
enum CSV {
    /// Quotes cells with comma, quote, CR or LF (doubling quotes). Cells starting with = + - @ tab
    /// or CR that aren't numbers get a leading apostrophe (formula-injection guard). nil -> "".
    static func cell(_ value: String?) -> String {
        var text = value ?? ""
        if let first = text.first, "=+-@\t\r".contains(first), !isPlainNumber(text) {
            text = "'" + text
        }
        if text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" }) {
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return text
    }

    /// JS `isNaN(Number(text))` is false for plain numbers like "-12.50".
    private static func isPlainNumber(_ text: String) -> Bool {
        text.wholeMatch(of: /\s*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\s*/) != nil
    }

    /// Rows joined with CRLF.
    static func make(_ rows: [[String?]]) -> String {
        rows.map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n")
    }
}

/// specs/recurring-and-export.md rule 5: columns and order from the legacy export.
enum GroupCSV {
    static func build(expenses: [GroupExpense], members: [GroupMember], shares: [ExpenseShare]) -> String {
        let header: [String?] = ["Date", "Description", "Category", "Paid by", "Amount", "Currency", "Rate to USD", "Amount (USD)", "Status"]
            + members.map { "\($0.fullName) owes" }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let rows: [[String?]] = expenses.map { e in
            let rate = Money.expenseRate(saved: e.rateToUSD, currency: e.currency.code)
            let date = utc.dateComponents([.year, .month, .day], from: e.createdAt)
            let memberShares: [String?] = members.map { m in
                shares.first { $0.expenseID == e.id && $0.userID == m.userID }.map { ExpenseMath.text($0.amount, e.currency) } ?? ""
            }
            return [
                String(format: "%04d-%02d-%02d", date.year ?? 0, date.month ?? 0, date.day ?? 0),
                e.description,
                ExpenseCategory.of(e.category).label,
                payers(e, members),
                ExpenseMath.text(e.amount, e.currency),
                e.currency.code,
                "\(rate)",
                ExpenseMath.text(Money.round(e.amount * rate, scale: 2), .usd),
                e.isPending ? "Pending" : "", // pending-expenses.md rule 9
            ] + memberShares
        }
        return CSV.make([header] + rows)
    }

    /// "Alex Kim", or "Alex Kim 8000 + Ken Ito 4000" (multiple-payers.md rule 8).
    private static func payers(_ e: GroupExpense, _ members: [GroupMember]) -> String {
        func name(_ id: UUID?) -> String { members.first { $0.userID == id }?.fullName ?? "Former member" }
        if e.payers.isEmpty { return name(e.paidBy) }
        return e.payers.map { "\(name($0.userID)) \(ExpenseMath.text($0.amount, e.currency))" }.joined(separator: " + ")
    }

    static func fileName(group: String, date: Date = .now, timeZone: TimeZone = .current) -> String {
        let safe = group.lowercased().replacing(/[^\p{L}\p{N}]+/, with: "-")
        return "xpenzes-\(safe.isEmpty ? "group" : safe)-\(date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())).csv"
    }

    /// Writes the CSV to the caches folder and returns its URL for the share sheet.
    static func write(_ csv: String, name: String) throws -> URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: name)
        try? FileManager.default.removeItem(at: url)
        try Data(("\u{FEFF}" + csv).utf8).write(to: url) // the mark lets Excel read Japanese and Chinese
        return url
    }
}

struct RecurringExpense: Identifiable, Equatable, Sendable {
    let id: Int
    let description: String
    let amount: Decimal
    let currency: Currency
    let frequency: String
    let nextRun: Date
    var paidBy: UUID? = nil
    /// People with a share above 0.
    var sharers: Set<UUID> = []

    var isWeekly: Bool { frequency == "weekly" }

    /// leave-group.md rule 3.3: leaving stops it.
    func involves(_ user: UUID?) -> Bool {
        guard let user else { return false }
        return paidBy == user || sharers.contains(user)
    }
}

enum RecurringAPI {
    static func list(groupID: UUID) async throws -> [RecurringExpense] {
        struct Split: Decodable {
            let user_id: UUID?
            let amount_owed: Decimal?
            enum CodingKeys: String, CodingKey { case user_id, amount_owed }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                user_id = try? c.decodeIfPresent(UUID.self, forKey: .user_id)
                // Saved as text ("12.50") by create_expense_with_splits; tolerate a JSON number.
                if let text = try? c.decodeIfPresent(String.self, forKey: .amount_owed) {
                    amount_owed = Money.parse(text)
                } else {
                    amount_owed = try? c.decodeIfPresent(Decimal.self, forKey: .amount_owed)
                }
            }
        }
        struct Row: Decodable {
            let id: Int; let description: String; let amount: String; let currency: String; let frequency: String; let next_run: String
            let paid_by: UUID?; let splits: [Split]?
        }
        let rows: [Row] = try await Backend.client.from("recurring_expenses")
            .select("id, description, amount::text, currency, frequency, next_run, paid_by, splits")
            .eq("group_id", value: groupID).order("next_run", ascending: true)
            .execute().value
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return rows.compactMap { r in
            guard let amount = Money.parse(r.amount), let next = day.date(from: r.next_run) else { return nil }
            return RecurringExpense(id: r.id, description: r.description, amount: amount, currency: Currency(code: r.currency),
                                    frequency: r.frequency, nextRun: next, paidBy: r.paid_by,
                                    sharers: Set((r.splits ?? []).compactMap { ($0.amount_owed ?? 0) > 0 ? $0.user_id : nil }))
        }
    }

    /// Rule 3: past expenses stay; only the schedule goes.
    static func stop(id: Int) async throws {
        try await Backend.client.from("recurring_expenses").delete().eq("id", value: id).execute()
    }
}

/// The "Repeating" section on the group screen.
struct RecurringSection: View {
    let groupID: UUID
    /// The list loads again when this changes: removing a member stops their repeats (rule 2a).
    let refreshKey: [String]
    @Binding var items: [RecurringExpense]
    @State private var toStop: RecurringExpense?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !items.isEmpty {
                Text("Repeating").font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
            }
            ForEach(items) { item in
                HStack {
                    Image(systemName: "repeat").foregroundStyle(Theme.Colors.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.description).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text).lineLimit(1)
                        Text(item.isWeekly
                             ? "\(Money.format(item.amount, item.currency)) weekly • next \(item.nextRun.formatted(.dateTime.day().month().year().locale(L10n.locale)))"
                             : "\(Money.format(item.amount, item.currency)) monthly • next \(item.nextRun.formatted(.dateTime.day().month().year().locale(L10n.locale)))")
                            .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                    }
                    Spacer()
                    Button("Stop") { toStop = item }
                        .font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.danger)
                        .accessibilityIdentifier("recurring_stop_button_\(item.id)")
                }
                .padding(12)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                // A container, so the Stop button keeps recurring_stop_button_<id>.
                .screenIdentifier("recurring_row_\(item.id)")
            }
            if let error { MessageText(text: error, kind: .error) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recurring_list")
        .task(id: refreshKey) { await load() }
        .confirmationDialog("Stop Repeating", isPresented: .constant(toStop != nil), titleVisibility: .visible, presenting: toStop) { item in
            Button("Stop", role: .destructive) { Task { await stop(item) } }
            Button("Cancel", role: .cancel) { toStop = nil }
        } message: { item in
            Text(item.isWeekly ? "Stop adding \"\(item.description)\" every week? Past expenses stay."
                               : "Stop adding \"\(item.description)\" every month? Past expenses stay.")
        }
    }

    private func load() async {
        if let list = try? await RecurringAPI.list(groupID: groupID) { items = list }
    }

    private func stop(_ item: RecurringExpense) async {
        toStop = nil
        do { try await RecurringAPI.stop(id: item.id); items.removeAll { $0.id == item.id } }
        catch { self.error = String(localized: "Could not stop this recurring expense.", bundle: .ui) }
    }
}

/// UIKit share sheet for a file.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ShareFile: Identifiable { let url: URL; var id: URL { url } }
