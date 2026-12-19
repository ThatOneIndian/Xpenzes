import Foundation
import Testing
@testable import Xpenzes

/// specs/localization.md slice 2, rules 10-12 and "Client calls". Expected sentences are copied
/// from shared/i18n/strings.json.
@Suite("Notification renderer")
struct NotificationRendererTests {
    private static let languages: [AppLanguage] = [.en, .ja, .zhHans, .zhHant]

    private func bundle(_ language: AppLanguage) throws -> Bundle {
        language == .en ? Bundle.strings(for: .en) ?? .main : try #require(Bundle.strings(for: language))
    }

    private func decode(_ json: String) throws -> NotificationParams {
        try JSONDecoder().decode(NotificationParams.self, from: Data(json.utf8))
    }

    private func render(_ kind: String?, type: String = "expense", message: String = "ENGLISH MESSAGE",
                        _ json: String?, in language: AppLanguage = .en) throws -> NotificationRenderer.Output {
        let params = try json.map(decode)
        return NotificationRenderer.render(kind: kind, type: type, message: message, params: params, bundle: try bundle(language))
    }

    private func fill(_ template: String, _ args: String...) -> String {
        var out = template
        for (i, a) in args.enumerated() { out = out.replacingOccurrences(of: "{\(i + 1)}", with: a) }
        return out
    }

    // MARK: Every kind x every language

    private static let added: [AppLanguage: String] = [
        .en: "{1} added \"{2}\" — your share is {3}",
        .ja: "{1}さんが「{2}」を追加しました — あなたの負担額は{3}です",
        .zhHans: "{1} 添加了“{2}”— 你的分摊金额为 {3}",
        .zhHant: "{1} 新增了「{2}」— 你的分攤金額為 {3}"]
    private static let settleGroup: [AppLanguage: String] = [
        .en: "{1} posted a settlement payment of {2} with you in {3}.",
        .ja: "{1}さんが「{3}」であなたとの{2}の精算を記録しました。",
        .zhHans: "{1} 在“{3}”中记录了与你之间 {2} 的结算付款。",
        .zhHant: "{1} 在「{3}」中記錄了與你之間 {2} 的結清付款。"]
    private static let settleDirect: [AppLanguage: String] = [
        .en: "{1} posted a settlement payment of {2} with you.",
        .ja: "{1}さんがあなたとの{2}の精算を記録しました。",
        .zhHans: "{1} 记录了与你之间 {2} 的结算付款。",
        .zhHant: "{1} 記錄了與你之間 {2} 的結清付款。"]
    private static let remindGroup: [AppLanguage: String] = [
        .en: "{1} sent a friendly reminder: you owe {2} in {3}.",
        .ja: "{1}さんからのリマインド：「{3}」で{2}の支払いが残っています。",
        .zhHans: "{1} 提醒你：你在“{3}”中欠 {2}。",
        .zhHant: "{1} 提醒你：你在「{3}」中欠 {2}。"]
    private static let remindDirect: [AppLanguage: String] = [
        .en: "{1} sent a friendly reminder: you owe {2}.",
        .ja: "{1}さんからのリマインド：{2}の支払いが残っています。",
        .zhHans: "{1} 提醒你：你欠 {2}。",
        .zhHant: "{1} 提醒你：你欠 {2}。"]
    private static let comment: [AppLanguage: String] = [
        .en: "{1} commented on \"{2}\": {3}",
        .ja: "{1}さんが「{2}」にコメントしました: {3}",
        .zhHans: "{1} 评论了“{2}”：{3}",
        .zhHant: "{1} 在「{2}」留言：{3}"]
    private static let titles: [String: [AppLanguage: String]] = [
        "expense_added": [.en: "New Expense", .ja: "新しい支出", .zhHans: "新支出", .zhHant: "新支出"],
        "settlement": [.en: "Payment Received", .ja: "支払いを受け取りました", .zhHans: "已收到付款", .zhHant: "已收到付款"],
        "reminder": [.en: "Payment Reminder", .ja: "支払いのリマインド", .zhHans: "付款提醒", .zhHant: "付款提醒"],
        "comment": [.en: "New Comment", .ja: "新しいコメント", .zhHans: "新评论", .zhHant: "新留言"]]

    @Test(arguments: languages) func expenseAdded(_ lang: AppLanguage) throws {
        let out = try render("expense_added", #"{"sender": "Ana Lopez", "description": "Ramen", "amount": "12.50", "currency": "USD", "group_name": "Trip", "is_direct": false, "expense_id": 7}"#, in: lang)
        #expect(out.text == fill(Self.added[lang]!, "Ana", "Ramen", "$12.50"))
        #expect(out.systemImage == "receipt")
    }

    @Test(arguments: languages) func settlement(_ lang: AppLanguage) throws {
        let group = try render("settlement", type: "settlement", #"{"sender": "Ben Ito", "amount": "1200", "currency": "JPY", "group_name": "Tokyo", "is_direct": false, "expense_id": 9}"#, in: lang)
        #expect(group.text == fill(Self.settleGroup[lang]!, "Ben", "¥1200", "Tokyo"))
        let direct = try render("settlement", type: "settlement", #"{"sender": "Ben Ito", "amount": "350", "currency": "TWD", "group_name": "Direct", "is_direct": true}"#, in: lang)
        #expect(direct.text == fill(Self.settleDirect[lang]!, "Ben", "NT$350"))
        #expect(group.systemImage == "banknote")
    }

    @Test(arguments: languages) func reminder(_ lang: AppLanguage) throws {
        let group = try render("reminder", type: "reminder", #"{"sender": "Cy", "amount": "3.00", "currency": "EUR", "group_name": "Flat", "is_direct": false}"#, in: lang)
        #expect(group.text == fill(Self.remindGroup[lang]!, "Cy", "€3.00", "Flat"))
        // is_direct absent means false.
        let absent = try render("reminder", type: "reminder", #"{"sender": "Cy", "amount": "3", "currency": "GBP", "group_name": "Flat"}"#, in: lang)
        #expect(absent.text == fill(Self.remindGroup[lang]!, "Cy", "£3.00", "Flat"))
        let direct = try render("reminder", type: "reminder", #"{"sender": "Cy", "amount": "30.00", "currency": "USD", "is_direct": true}"#, in: lang)
        #expect(direct.text == fill(Self.remindDirect[lang]!, "Cy", "$30.00"))
        #expect(group.systemImage == "bell")
    }

    @Test(arguments: languages) func comment(_ lang: AppLanguage) throws {
        let out = try render("comment", type: "comment", #"{"sender": "Dee Wu", "description": "Ramen", "preview": "hi"}"#, in: lang)
        #expect(out.text == fill(Self.comment[lang]!, "Dee", "Ramen", "hi"))
        #expect(out.systemImage == "bubble.left")
    }

    @Test(arguments: languages) func titlesByKind(_ lang: AppLanguage) throws {
        for (kind, names) in Self.titles {
            // Title follows the known kind even when the params are missing or the type is odd.
            let out = try render(kind, type: "whatever", nil, in: lang)
            #expect(out.title == names[lang]!, "\(kind) in \(lang)")
            #expect(out.text == "ENGLISH MESSAGE")
        }
    }

    @Test(arguments: languages) func titlesByTypeWhenKindUnknown(_ lang: AppLanguage) throws {
        let expected: [(String, String)] = [("expense", "expense_added"), ("settlement", "settlement"), ("reminder", "reminder")]
        for (type, key) in expected {
            #expect(try render(nil, type: type, nil, in: lang).title == Self.titles[key]![lang]!)
            #expect(try render("future_kind", type: type, #"{"sender": "A"}"#, in: lang).title == Self.titles[key]![lang]!)
        }
        let update: [AppLanguage: String] = [.en: "Update", .ja: "お知らせ", .zhHans: "动态", .zhHant: "動態"]
        #expect(try render(nil, type: "other", nil, in: lang).title == update[lang])
        // A type "comment" with no kind is an old/unknown row: "Update".
        #expect(try render(nil, type: "comment", nil, in: lang).title == update[lang])
        #expect(try render(nil, type: "other", nil, in: lang).systemImage == "info.circle")
    }

    @Test func rerendersWhenLanguageChanges() throws {
        let json = #"{"sender": "Ana", "description": "Ramen", "amount": "12.50", "currency": "USD"}"#
        let ja = try render("expense_added", json, in: .ja).text
        let hans = try render("expense_added", json, in: .zhHans).text
        #expect(ja != hans)
        #expect(ja == "Anaさんが「Ramen」を追加しました — あなたの負担額は$12.50です")
    }

    // MARK: Money formats

    @Test func moneyFormats() throws {
        func text(_ amount: String, _ currency: String) throws -> String? {
            NotificationRenderer.money(try decode(#"{"amount": "\#(amount)", "currency": "\#(currency)"}"#))
        }
        #expect(try text("12.50", "USD") == "$12.50")
        #expect(try text("1200", "JPY") == "¥1200")
        #expect(try text("350", "TWD") == "NT$350")
        #expect(try text("3.00", "EUR") == "€3.00")
        #expect(try text("3", "GBP") == "£3.00")
        #expect(try text("12.5", "USD") == "$12.50")
    }

    // MARK: Fallbacks to message

    private let fullExpense = #"{"sender": "Ana", "description": "Ramen", "amount": "12.50", "currency": "USD"}"#

    @Test func unknownOrMissingKind() throws {
        #expect(try render(nil, fullExpense).text == "ENGLISH MESSAGE")
        #expect(try render("future_kind", fullExpense).text == "ENGLISH MESSAGE")
        #expect(try render("EXPENSE_ADDED", fullExpense).text == "ENGLISH MESSAGE")
        #expect(try render("expense_added", nil).text == "ENGLISH MESSAGE")
        #expect(try render("expense_added", "{}").text == "ENGLISH MESSAGE")
    }

    @Test func missingOrInvalidParamsFallBack() throws {
        let bad: [String] = [
            // sender KEY absent
            #"{"description": "Ramen", "amount": "12.50", "currency": "USD"}"#,
            // description missing / wrong type
            #"{"sender": "Ana", "amount": "12.50", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": 5, "amount": "12.50", "currency": "USD"}"#,
            // amount missing, JSON number, not a decimal, signed, grouped, comma, empty
            #"{"sender": "Ana", "description": "R", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": 12.5, "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": 12, "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "abc", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "-3.00", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1,200", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "", "currency": "USD"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "12.", "currency": "USD"}"#,
            // currency missing, unsupported, lower-case, wrong type
            #"{"sender": "Ana", "description": "R", "amount": "1.00"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": "XYZ"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": "usd"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": 1}"#,
            // is_direct present but not a bool
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": "USD", "is_direct": "true"}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": "USD", "is_direct": 1}"#,
            #"{"sender": "Ana", "description": "R", "amount": "1.00", "currency": "USD", "is_direct": null}"#,
        ]
        for json in bad {
            #expect(try render("expense_added", json).text == "ENGLISH MESSAGE", "\(json)")
        }
    }

    @Test func settlementAndReminderRequirements() throws {
        for kind in ["settlement", "reminder"] {
            let type = kind
            // group_name missing with is_direct absent / false -> message
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": "1.00", "currency": "USD"}"#).text == "ENGLISH MESSAGE")
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": "1.00", "currency": "USD", "is_direct": false}"#).text == "ENGLISH MESSAGE")
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": "1.00", "currency": "USD", "group_name": 5}"#).text == "ENGLISH MESSAGE")
            // is_direct true needs no group
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": "1.00", "currency": "USD", "is_direct": true}"#).text != "ENGLISH MESSAGE")
            // sender KEY applies to every kind
            #expect(try render(kind, type: type, #"{"amount": "1.00", "currency": "USD", "is_direct": true}"#).text == "ENGLISH MESSAGE")
            // amount / currency
            #expect(try render(kind, type: type, #"{"sender": "A", "currency": "USD", "is_direct": true}"#).text == "ENGLISH MESSAGE")
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": 3, "currency": "USD", "is_direct": true}"#).text == "ENGLISH MESSAGE")
            #expect(try render(kind, type: type, #"{"sender": "A", "amount": "1.00", "currency": "XYZ", "is_direct": true}"#).text == "ENGLISH MESSAGE")
            // the title stays by kind
            #expect(try render(kind, type: type, nil).title == (kind == "settlement" ? "Payment Received" : "Payment Reminder"))
        }
    }

    @Test func commentFallbacks() throws {
        #expect(try render("comment", type: "comment", #"{"sender": "A", "preview": "p"}"#).text == "ENGLISH MESSAGE")
        #expect(try render("comment", type: "comment", #"{"sender": "A", "description": "d"}"#).text == "ENGLISH MESSAGE")
        #expect(try render("comment", type: "comment", #"{"description": "d", "preview": "p"}"#).text == "ENGLISH MESSAGE")
        #expect(try render("comment", type: "comment", #"{"sender": "A", "description": 1, "preview": ["x"]}"#).text == "ENGLISH MESSAGE")
    }

    @Test func notAnObjectParams() throws {
        #expect(try render("expense_added", "[1, 2]").text == "ENGLISH MESSAGE")
        #expect(try render("expense_added", "\"str\"").text == "ENGLISH MESSAGE")
    }

    // MARK: Sender argument

    @Test func senderRules() throws {
        func text(_ sender: String, in lang: AppLanguage = .en) throws -> String {
            try render("settlement", type: "settlement", #"{"sender": \#(sender), "amount": "1.00", "currency": "USD", "is_direct": true}"#, in: lang).text
        }
        #expect(try text("null") == "Someone posted a settlement payment of $1.00 with you.")
        #expect(try text("\"\"") == "Someone posted a settlement payment of $1.00 with you.")
        #expect(try text("\"   \"") == "Someone posted a settlement payment of $1.00 with you.")
        #expect(try text("\"Ana Lopez\"") == "Ana posted a settlement payment of $1.00 with you.")
        #expect(try text("\"  Ana\\tLopez\"") == "Ana posted a settlement payment of $1.00 with you.")
        #expect(try text("\"Deleted user\"") == "Deleted user posted a settlement payment of $1.00 with you.")
        #expect(try text("\"Deleted User\"") == "Deleted posted a settlement payment of $1.00 with you.")
        #expect(try text("null", in: .ja) == "誰かさんがあなたとの$1.00の精算を記録しました。")
        #expect(try text("\"Deleted user\"", in: .zhHant) == "已刪除的使用者 記錄了與你之間 $1.00 的結清付款。")
        #expect(try text("7") == "Someone posted a settlement payment of $1.00 with you.")  // wrong-typed sender reads as null (key is present)
    }

    @Test func userTextIsNeverAFormat() throws {
        let out = try render("expense_added", #"{"sender": "%@ %lld", "description": "100% \\(x) %@ {1}", "amount": "1.00", "currency": "USD"}"#)
        #expect(out.text == "%@ added \"100% \\(x) %@ {1}\" — your share is $1.00")
    }

    // MARK: Decoding the real JSON the server writes

    @Test func decodesServerParams() throws {
        let p = try decode("""
            {"sender": "Ana Lopez", "sender_id": "5f3b7a8e-0000-4000-8000-000000000001", "expense_id": 345,
             "group_id": "g", "group_name": "Trip", "is_direct": true, "description": "Ramen",
             "amount": "12.50", "currency": "USD", "extra": {"a": 1}}
            """)
        #expect(p == .init(senderPresent: true, sender: "Ana Lopez", description: "Ramen", amount: "12.50", currency: "USD",
                           groupName: "Trip", isDirect: true, isDirectInvalid: false, expenseID: 345, groupID: "g"))
        let weird = try decode(#"{"sender": 1, "amount": 12.5, "is_direct": "yes", "expense_id": "x", "group_name": false}"#)
        #expect(weird.senderPresent && weird.sender == nil && weird.amount == nil)
        #expect(weird.isDirect == nil && weird.isDirectInvalid && weird.expenseID == nil && weird.groupName == nil)
        #expect(try decode("{}").isDirectInvalid == false)
    }

    @Test func itemDelegatesToRenderer() throws {
        let item = NotificationsAPI.Item(id: 1, type: "reminder", message: "m", createdAt: .now, isRead: false, kind: "reminder",
                                         params: try decode(#"{"sender": "Cy", "amount": "30.00", "currency": "USD", "group_name": "Flat", "is_direct": false}"#))
        #expect(item.title == "Payment Reminder")
        #expect(item.text == "Cy sent a friendly reminder: you owe $30.00 in Flat.")
        #expect(item.systemImage == "bell")
    }

    // MARK: Request payloads (Client calls)

    private func json(_ row: SettleAPI.NotificationRow) throws -> [String: Any] {
        let data = try JSONEncoder().encode(row)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private let me = UUID(), other = UUID(), group = UUID()

    @Test func settlementPayload() throws {
        let row = SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: "Trip", amount: 30, currency: .usd, expenseID: 123)
        let obj = try json(row)
        #expect(Set(obj.keys) == ["user_id", "sender_id", "type", "kind", "params", "message", "group_id"])
        #expect(obj["type"] as? String == "settlement" && obj["kind"] as? String == "settlement")
        #expect(obj["user_id"] as? String == other.uuidString && obj["sender_id"] as? String == me.uuidString)
        #expect(obj["group_id"] as? String == group.uuidString)
        let params = try #require(obj["params"] as? [String: Any])
        #expect(Set(params.keys) == ["expense_id"])
        #expect(params["expense_id"] as? Int == 123)
        #expect(obj["message"] as? String == "Just posted a settlement payment of $30.00 with you in Trip.")
    }

    @Test func reminderPayload() throws {
        let usd = try json(SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: "Flat", senderName: "Cy", amount: 30, currency: .usd))
        #expect(Set(usd.keys) == ["user_id", "sender_id", "type", "kind", "params", "message", "group_id"])
        #expect(usd["type"] as? String == "reminder" && usd["kind"] as? String == "reminder")
        let params = try #require(usd["params"] as? [String: Any])
        #expect(Set(params.keys) == ["amount", "currency"])
        #expect(params["amount"] as? String == "30.00" && params["currency"] as? String == "USD")
        #expect(usd["message"] as? String == "Cy sent a friendly reminder: you owe $30.00 in Flat.")

        let jpy = try #require(try json(SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: "G", senderName: "Cy", amount: 1200, currency: .jpy))["params"] as? [String: Any])
        #expect(jpy["amount"] as? String == "1200" && jpy["currency"] as? String == "JPY")
        let rounded = try #require(try json(SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: "G", senderName: "Cy", amount: Decimal(string: "12.345")!, currency: .eur))["params"] as? [String: Any])
        #expect(rounded["amount"] as? String == "12.35" && rounded["currency"] as? String == "EUR")
    }

    @Test func messageIsCappedAt500() throws {
        let long = String(repeating: "é", count: 800)
        let reminder = try json(SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: long, senderName: "Cy", amount: 5, currency: .usd))
        #expect((reminder["message"] as? String)?.count == 500)
        let settle = try json(SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: long, amount: 5, currency: .usd, expenseID: 1))
        #expect((settle["message"] as? String)?.count == 500)
    }

    @Test func createdExpenseIDIsReadFromTheRPCRow() {
        #expect(AddExpenseAPI.createdID(from: Data(#"{"id": 4242, "description": "x", "amount": "1.00"}"#.utf8)) == 4242)
        #expect(AddExpenseAPI.createdID(from: Data(#"{"description": "x"}"#.utf8)) == nil)
        #expect(AddExpenseAPI.createdID(from: Data("[]".utf8)) == nil)
        #expect(AddExpenseAPI.createdID(from: Data()) == nil)
    }

    // MARK: Locale save

    @Test func localeWireValues() {
        #expect(ProfileLocaleAPI.wireValue(for: .en) == "en")
        #expect(ProfileLocaleAPI.wireValue(for: .ja) == "ja")
        #expect(ProfileLocaleAPI.wireValue(for: .zhHans) == "zh-Hans")
        #expect(ProfileLocaleAPI.wireValue(for: .zhHant) == "zh-Hant")
        #expect(ProfileLocaleAPI.wireValue(for: .system) == "en")
        for language in AppLanguage.allCases {
            #expect(["en", "ja", "zh-Hans", "zh-Hant"].contains(ProfileLocaleAPI.wireValue(for: language)))
        }
    }

    @MainActor @Test func localeSyncSkipsDuplicates() async {
        final class Calls: @unchecked Sendable { var saved: [AppLanguage] = [] }
        let calls = Calls()
        let sync = LocaleSync { language in calls.saved.append(language) }
        let a = UUID(), b = UUID()
        #expect(await sync.sync(user: a, language: .ja))
        #expect(await sync.sync(user: a, language: .ja) == false)
        #expect(await sync.sync(user: a, language: .zhHant))
        #expect(await sync.sync(user: a, language: .zhHant) == false)
        #expect(await sync.sync(user: b, language: .zhHant))
        sync.reset()
        #expect(await sync.sync(user: b, language: .zhHant))
        #expect(calls.saved == [.ja, .zhHant, .zhHant, .zhHant])
    }
}

/// specs/localization.md rule 14: when the app root saves the language (LocaleSync.key / apply).
@MainActor
struct LocaleSyncDecisionTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AppLanguage] = []
        func add(_ l: AppLanguage) { lock.lock(); items.append(l); lock.unlock() }
        var saved: [AppLanguage] { lock.lock(); defer { lock.unlock() }; return items }
    }

    @Test func keyIsNilUnlessSignedInOnMain() {
        let u = UUID()
        #expect(LocaleSync.key(isMain: false, user: u, language: .ja) == nil)
        #expect(LocaleSync.key(isMain: true, user: nil, language: .ja) == nil)
        #expect(LocaleSync.key(isMain: true, user: u, language: .ja) == .init(user: u, language: .ja))
    }

    @Test func systemIsNeverAKeyValue() {
        let u = UUID()
        #expect(LocaleSync.key(isMain: true, user: u, language: .system)?.language == .en)
        #expect(LocaleSync.Key(user: u, language: .system).language == .en)
    }

    @Test func signedOutResetsAndDoesNotSave() async {
        let calls = Calls()
        let sync = LocaleSync { calls.add($0) }
        #expect(await sync.apply(nil) == false)
        #expect(calls.saved.isEmpty)
    }

    @Test func signInChangeDuplicateAndResignIn() async {
        let calls = Calls()
        let sync = LocaleSync { calls.add($0) }
        let u = UUID()
        func key(_ l: AppLanguage) -> LocaleSync.Key? { LocaleSync.key(isMain: true, user: u, language: l) }
        #expect(await sync.apply(key(.ja)))                  // sign-in / restored session
        #expect(await sync.apply(key(.ja)) == false)         // same key: no duplicate
        #expect(await sync.apply(key(.zhHant)))              // language change
        #expect(await sync.apply(key(.system)))              // .system resolves to en, saved as en
        #expect(await sync.apply(nil) == false)              // sign-out
        #expect(await sync.apply(key(.en)) )                 // same user signs in again: saves again
        #expect(calls.saved == [.ja, .zhHant, .en, .en])
        #expect(!calls.saved.contains(.system))
    }

    @Test func rapidChangesKeepNewestLast() async {
        let calls = Calls()
        let sync = LocaleSync { l in try? await Task.sleep(for: .milliseconds(l == .ja ? 40 : 1)); calls.add(l) }
        let u = UUID()
        async let a = sync.apply(.init(user: u, language: .ja))
        try? await Task.sleep(for: .milliseconds(5))
        async let b = sync.apply(.init(user: u, language: .zhHans))
        _ = await (a, b)
        #expect(calls.saved == [.ja, .zhHans])
    }
}
