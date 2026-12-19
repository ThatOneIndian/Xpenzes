import Foundation

/// specs/localization.md rules 10-11: a notification stores a kind plus data; each phone renders it
/// in its own language, and shows the English `message` when it can't.
enum NotificationKind: String, CaseIterable, Sendable {
    case expenseAdded = "expense_added"
    /// specs/pending-expenses.md rule 6.
    case expensePendingAdded = "expense_pending_added"
    case expenseFinalized = "expense_finalized"
    case settlement
    case reminder
    case comment
    /// specs/reactions-mentions.md M6-M7.
    case commentMention = "comment_mention"
    case chatMention = "chat_mention"
}

/// The `params` fields notification sentences need; anything else in the JSON is ignored.
/// Decoding is lenient: a field of the wrong type never fails the row load, it just reads as unusable.
struct NotificationParams: Equatable, Sendable, Decodable {
    /// True when the JSON has a `sender` key at all (null counts); absent means a malformed row.
    var senderPresent: Bool
    var sender: String?
    var description: String?
    var preview: String?
    /// A JSON string only; a JSON number reads as nil (invalid).
    var amount: String?
    /// expense_finalized: the share of the quote (same rules as `amount`).
    var oldAmount: String?
    var currency: String?
    var groupName: String?
    /// nil = key absent (counts as false).
    var isDirect: Bool?
    /// The key is there but not a bool (including null): the row can't be rendered.
    var isDirectInvalid: Bool
    var expenseID: Int?
    /// The expense's group (comment rows; notifications.md P13).
    var groupID: String?

    enum CodingKeys: String, CodingKey {
        case sender, description, preview, amount, currency
        case oldAmount = "old_amount"
        case groupName = "group_name"
        case isDirect = "is_direct"
        case expenseID = "expense_id"
        case groupID = "group_id"
    }

    init(senderPresent: Bool = true, sender: String? = nil, description: String? = nil, preview: String? = nil,
         amount: String? = nil, currency: String? = nil, groupName: String? = nil,
         isDirect: Bool? = nil, isDirectInvalid: Bool = false, expenseID: Int? = nil, oldAmount: String? = nil,
         groupID: String? = nil) {
        self.senderPresent = senderPresent
        self.sender = sender
        self.description = description
        self.preview = preview
        self.amount = amount
        self.currency = currency
        self.groupName = groupName
        self.isDirect = isDirect
        self.isDirectInvalid = isDirectInvalid
        self.expenseID = expenseID
        self.oldAmount = oldAmount
        self.groupID = groupID
    }

    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String? { (try? c?.decodeIfPresent(String.self, forKey: key)) ?? nil }
        senderPresent = c?.contains(.sender) ?? false
        sender = string(.sender)
        description = string(.description)
        preview = string(.preview)
        amount = string(.amount)
        oldAmount = string(.oldAmount)
        currency = string(.currency)
        groupName = string(.groupName)
        expenseID = (try? c?.decodeIfPresent(Int.self, forKey: .expenseID)) ?? nil
        groupID = string(.groupID)
        if c?.contains(.isDirect) == true {
            let value = try? c?.decode(Bool.self, forKey: .isDirect)
            isDirect = value
            isDirectInvalid = value == nil
        } else {
            isDirect = nil
            isDirectInvalid = false
        }
    }
}

enum NotificationRenderer {
    struct Output: Equatable, Sendable {
        let title: String
        let text: String
        let systemImage: String
    }

    static func render(kind: String?, type: String, message: String, params: NotificationParams?,
                       bundle: Bundle = .ui) -> Output {
        let known = kind.flatMap(NotificationKind.init(rawValue:))
        return Output(
            title: title(known: known, type: type, bundle: bundle),
            text: known.flatMap { sentence($0, params: params, bundle: bundle) } ?? message,
            systemImage: systemImage(known: known, type: type))
    }

    // MARK: Title and icon (by known kind, else by type)

    static func title(known: NotificationKind?, type: String, bundle: Bundle) -> String {
        if let known {
            return switch known {
            case .expenseAdded, .expensePendingAdded: String(localized: "New Expense", bundle: bundle)
            case .expenseFinalized: String(localized: "Expense Finalized", bundle: bundle)
            case .settlement: String(localized: "Payment Received", bundle: bundle)
            case .reminder: String(localized: "Payment Reminder", bundle: bundle)
            case .comment: String(localized: "New Comment", bundle: bundle)
            case .commentMention, .chatMention: String(localized: "New Mention", bundle: bundle)
            }
        }
        return switch type {
        case "expense": String(localized: "New Expense", bundle: bundle)
        case "settlement": String(localized: "Payment Received", bundle: bundle)
        case "reminder": String(localized: "Payment Reminder", bundle: bundle)
        default: String(localized: "Update", bundle: bundle)
        }
    }

    static func systemImage(known: NotificationKind?, type: String) -> String {
        switch known?.rawValue ?? type {
        case "expense", "expense_added", "expense_pending_added": "receipt"
        case "expense_finalized": "checkmark.seal"
        case "settlement": "banknote"
        case "reminder": "bell"
        case "comment": "bubble.left"
        case "comment_mention", "chat_mention": "at"
        default: "info.circle"
        }
    }

    // MARK: Sentences

    /// The localized sentence, or nil when a needed param is missing or invalid (show `message`).
    static func sentence(_ kind: NotificationKind, params: NotificationParams?, bundle: Bundle) -> String? {
        guard let params, params.senderPresent, !params.isDirectInvalid else { return nil }
        let name = firstName(params.sender, bundle: bundle)
        switch kind {
        case .comment:
            guard let description = params.description, let preview = params.preview else { return nil }
            return String(localized: "\(name) commented on \"\(description)\": \(preview)", bundle: bundle)
        case .commentMention:
            guard let description = params.description, let preview = params.preview else { return nil }
            return String(localized: "\(name) mentioned you on \"\(description)\": \(preview)", bundle: bundle)
        case .chatMention:
            guard let group = params.groupName, let preview = params.preview else { return nil }
            return String(localized: "\(name) mentioned you in \(group): \(preview)", bundle: bundle)
        case .expenseAdded:
            guard let description = params.description, let money = money(params) else { return nil }
            return String(localized: "\(name) added \"\(description)\" — your share is \(money)", bundle: bundle)
        case .expensePendingAdded:
            guard let description = params.description, let money = money(params) else { return nil }
            return String(localized: "\(name) added \"\(description)\" (pending) — your share will be about \(money)", bundle: bundle)
        case .expenseFinalized:
            guard let description = params.description, let money = money(params) else { return nil }
            // "(quoted …)" only when the share changed; an unusable old amount just leaves it out.
            var old = params
            old.amount = params.oldAmount
            if let quoted = Self.money(old), quoted != money {
                return String(localized: "\(name) finalized \"\(description)\" — your share is \(money) (quoted \(quoted))", bundle: bundle)
            }
            return String(localized: "\(name) finalized \"\(description)\" — your share is \(money)", bundle: bundle)
        case .settlement:
            guard let money = money(params) else { return nil }
            if params.isDirect == true {
                return String(localized: "\(name) posted a settlement payment of \(money) with you.", bundle: bundle)
            }
            guard let group = params.groupName else { return nil }
            return String(localized: "\(name) posted a settlement payment of \(money) with you in \(group).", bundle: bundle)
        case .reminder:
            guard let money = money(params) else { return nil }
            if params.isDirect == true {
                return String(localized: "\(name) sent a friendly reminder: you owe \(money).", bundle: bundle)
            }
            guard let group = params.groupName else { return nil }
            return String(localized: "\(name) sent a friendly reminder: you owe \(money) in \(group).", bundle: bundle)
        }
    }

    /// {1}: first word of the sender; "Someone" when null or blank; the localized "Deleted user"
    /// when it is exactly that.
    static func firstName(_ sender: String?, bundle: Bundle) -> String {
        if sender == "Deleted user" { return String(localized: "Deleted user", bundle: bundle) }
        if let first = sender?.split(whereSeparator: \.isWhitespace).first { return String(first) }
        return String(localized: "Someone", bundle: bundle)
    }

    /// `Money.format(amount, currency)` when `amount` is a plain decimal string and `currency` a
    /// supported upper-case code, else nil. More whole digits than `Money.maxIntegerDigits` is not an
    /// amount: `Decimal` would silently drop the extra digits and show a wrong number.
    static func money(_ params: NotificationParams) -> String? {
        guard let text = params.amount, text.wholeMatch(of: /[0-9]{1,12}(\.[0-9]+)?/) != nil,
              let amount = Money.parse(text),
              let code = params.currency, let currency = Currency(rawValue: code) else { return nil }
        return Money.format(amount, currency)
    }
}
