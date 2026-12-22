import Foundation

/// One `group_activity` row with its embedded names (specs/activity-log.md, Client call).
/// Money arrives as text (`amount::text`) and is parsed to `Decimal`, never a floating type.
struct ActivityEntry: Identifiable, Equatable, Sendable, Decodable {
    struct Person: Equatable, Sendable, Decodable {
        let fullName: String?
        enum CodingKeys: String, CodingKey { case fullName = "full_name" }
    }

    enum Action: String, Sendable { case added, edited, deleted, finalized }

    let id: Int
    let action: String
    let expenseID: Int?
    let isSettlement: Bool
    let isPending: Bool
    let isRecurring: Bool
    let description: String?
    let amount: String
    let currency: String
    let oldAmount: String?
    let oldCurrency: String?
    let oldDescription: String?
    let changes: [String]
    let createdAt: Date
    let actorID: UUID?
    let payerID: UUID?
    let recipientID: UUID?
    let actor: Person?
    let payer: Person?
    let recipient: Person?

    enum CodingKeys: String, CodingKey {
        case id, action, description, amount, currency, changes, actor, payer, recipient
        case expenseID = "expense_id", isSettlement = "is_settlement", isPending = "is_pending"
        case isRecurring = "is_recurring", oldAmount = "old_amount", oldCurrency = "old_currency"
        case oldDescription = "old_description", createdAt = "created_at"
        case actorID = "actor_id", payerID = "payer_id", recipientID = "recipient_id"
    }

    init(id: Int, action: String, expenseID: Int? = nil, isSettlement: Bool = false, isPending: Bool = false,
         isRecurring: Bool = false, description: String?, amount: String, currency: String,
         oldAmount: String? = nil, oldCurrency: String? = nil, oldDescription: String? = nil,
         changes: [String] = [], createdAt: Date = .now,
         actorID: UUID? = nil, payerID: UUID? = nil, recipientID: UUID? = nil,
         actor: Person? = nil, payer: Person? = nil, recipient: Person? = nil) {
        self.id = id; self.action = action; self.expenseID = expenseID; self.isSettlement = isSettlement
        self.isPending = isPending; self.isRecurring = isRecurring; self.description = description
        self.amount = amount; self.currency = currency; self.oldAmount = oldAmount; self.oldCurrency = oldCurrency
        self.oldDescription = oldDescription; self.changes = changes; self.createdAt = createdAt
        self.actorID = actorID; self.payerID = payerID; self.recipientID = recipientID
        self.actor = actor; self.payer = payer; self.recipient = recipient
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        action = try c.decode(String.self, forKey: .action)
        expenseID = try c.decodeIfPresent(Int.self, forKey: .expenseID)
        isSettlement = try c.decodeIfPresent(Bool.self, forKey: .isSettlement) ?? false
        isPending = try c.decodeIfPresent(Bool.self, forKey: .isPending) ?? false
        isRecurring = try c.decodeIfPresent(Bool.self, forKey: .isRecurring) ?? false
        description = try c.decodeIfPresent(String.self, forKey: .description)
        amount = try c.decode(String.self, forKey: .amount)
        currency = try c.decode(String.self, forKey: .currency)
        oldAmount = try c.decodeIfPresent(String.self, forKey: .oldAmount)
        oldCurrency = try c.decodeIfPresent(String.self, forKey: .oldCurrency)
        oldDescription = try c.decodeIfPresent(String.self, forKey: .oldDescription)
        changes = try c.decodeIfPresent([String].self, forKey: .changes) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        actorID = try c.decodeIfPresent(UUID.self, forKey: .actorID)
        payerID = try c.decodeIfPresent(UUID.self, forKey: .payerID)
        recipientID = try c.decodeIfPresent(UUID.self, forKey: .recipientID)
        actor = try c.decodeIfPresent(Person.self, forKey: .actor)
        payer = try c.decodeIfPresent(Person.self, forKey: .payer)
        recipient = try c.decodeIfPresent(Person.self, forKey: .recipient)
    }
}

/// Pure rules for the activity sheet: sentences (rule 4), edit details (rule 5), icons (rule 6).
enum ActivityLogic {
    static let pageSize = 50

    /// First word of the name. A missing profile or exactly "Deleted user" reads "Deleted user";
    /// a blank name "Unknown member"; no id at all "Someone".
    static func name(_ person: ActivityEntry.Person?, id: UUID?, bundle: Bundle = .ui) -> String {
        guard let person else {
            return id == nil ? String(localized: "Someone", bundle: bundle) : String(localized: "Deleted user", bundle: bundle)
        }
        let full = person.fullName ?? ""
        if full == "Deleted user" { return String(localized: "Deleted user", bundle: bundle) }
        guard let first = full.split(whereSeparator: \.isWhitespace).first else {
            return String(localized: "Unknown member", bundle: bundle)
        }
        return String(first)
    }

    /// `Money.format`, or "<amount> <CODE>" for an unsupported currency. Nil text reads as nil.
    static func money(_ text: String?, _ code: String?) -> String? {
        guard let text, let amount = Money.parse(text) else { return nil }
        let upper = (code ?? "USD").uppercased()
        guard let currency = Currency(rawValue: upper) else { return "\(text) \(upper)" }
        return Money.format(amount, currency)
    }

    static func sentence(_ e: ActivityEntry, bundle: Bundle = .ui) -> String {
        let actor = name(e.actor, id: e.actorID, bundle: bundle)
        let desc = e.description ?? ""
        let total = money(e.amount, e.currency) ?? e.amount
        if e.isSettlement {
            let payer = name(e.payer, id: e.payerID, bundle: bundle)
            let recipient = name(e.recipient, id: e.recipientID, bundle: bundle)
            switch ActivityEntry.Action(rawValue: e.action) {
            case .edited:
                return String(localized: "\(actor) edited a payment: \(payer) paid \(recipient) \(total)", bundle: bundle)
            case .deleted:
                return String(localized: "\(actor) deleted a payment: \(payer) paid \(recipient) \(total)", bundle: bundle)
            default:
                if e.actorID != nil, e.actorID == e.payerID {
                    return String(localized: "\(payer) paid \(recipient) \(total)", bundle: bundle)
                }
                return String(localized: "\(actor) recorded that \(payer) paid \(recipient) \(total)", bundle: bundle)
            }
        }
        switch ActivityEntry.Action(rawValue: e.action) {
        case .edited:
            return String(localized: "\(actor) edited \"\(desc)\"", bundle: bundle)
        case .deleted:
            return String(localized: "\(actor) deleted \"\(desc)\" (\(total))", bundle: bundle)
        case .finalized:
            if let quoted = Self.money(e.oldAmount, e.oldCurrency ?? e.currency), quoted != total {
                return String(localized: "\(actor) finalized \"\(desc)\" at \(total) (quoted \(quoted))", bundle: bundle)
            }
            return String(localized: "\(actor) finalized \"\(desc)\" at \(total)", bundle: bundle)
        case .added, nil:
            if e.isRecurring {
                return String(localized: "Repeating expense \"\(desc)\" was added (\(total))", bundle: bundle)
            }
            if e.isPending {
                return String(localized: "\(actor) added \"\(desc)\" (pending, about \(total))", bundle: bundle)
            }
            return String(localized: "\(actor) added \"\(desc)\" (\(total))", bundle: bundle)
        }
    }

    /// Rule 5: one line per change, in a fixed order; only for edits.
    static func details(_ e: ActivityEntry, bundle: Bundle = .ui) -> [String] {
        guard e.action == ActivityEntry.Action.edited.rawValue else { return [] }
        var lines: [String] = []
        let changes = Set(e.changes)
        if changes.contains("amount") || changes.contains("currency"),
           let old = money(e.oldAmount, e.oldCurrency ?? e.currency), let new = money(e.amount, e.currency) {
            lines.append(String(localized: "Amount: \(old) → \(new)", bundle: bundle))
        }
        if changes.contains("description"), let old = e.oldDescription {
            lines.append(String(localized: "Renamed from \"\(old)\"", bundle: bundle))
        }
        if changes.contains("payer") { lines.append(String(localized: "Payer changed", bundle: bundle)) }
        if changes.contains("split") { lines.append(String(localized: "Split changed", bundle: bundle)) }
        if changes.contains("category") { lines.append(String(localized: "Category changed", bundle: bundle)) }
        if changes.contains("receipt") { lines.append(String(localized: "Receipt changed", bundle: bundle)) }
        if changes.contains("note") { lines.append(String(localized: "Note changed", bundle: bundle)) }
        return lines
    }

    static func systemImage(_ e: ActivityEntry) -> String {
        if e.isSettlement { return "banknote" }
        return switch ActivityEntry.Action(rawValue: e.action) {
        case .edited: "pencil"
        case .deleted: "trash"
        case .finalized: "checkmark.seal"
        case .added, nil: "plus.circle"
        }
    }

    /// Appends a page, skipping ids already shown (a refresh can overlap a page).
    static func merge(_ current: [ActivityEntry], _ page: [ActivityEntry]) -> [ActivityEntry] {
        let seen = Set(current.map(\.id))
        return current + page.filter { !seen.contains($0.id) }
    }
}
