import Foundation
import Testing
@testable import Xpenzes

/// QA: hostile and odd input for the notification renderer, request payloads and locale sync.
@Suite("Notification adversarial")
struct NotificationAdversarialTests {
    private func decode(_ json: String) throws -> NotificationParams {
        try JSONDecoder().decode(NotificationParams.self, from: Data(json.utf8))
    }
    private func render(_ kind: String?, type: String = "expense", _ json: String?) throws -> NotificationRenderer.Output {
        NotificationRenderer.render(kind: kind, type: type, message: "ENGLISH MESSAGE", params: try json.map(decode),
                                    bundle: Bundle.strings(for: .en) ?? .main)
    }
    private func expense(amount: String, currency: String = "USD") -> String {
        #"{"sender": "Ana", "description": "R", "amount": "\#(amount)", "currency": "\#(currency)"}"#
    }

    // MARK: Row decode with a mix of rows (what PostgREST returns)

    private struct Row: Decodable {
        let id: Int; let kind: String?; let params: NotificationsAPI.Item.Params?
    }

    @Test func mixedPostgRESTArrayStillDecodes() throws {
        let json = """
        [{"id": 1, "kind": "expense_added", "params": {"sender": "Ana Lopez", "description": "Ramen", "amount": "12.50", "currency": "USD"}},
         {"id": 2, "kind": null, "params": null},
         {"id": 3, "kind": "settlement", "params": [1, 2, 3]},
         {"id": 4, "kind": "reminder", "params": "oops"},
         {"id": 5, "kind": "comment", "params": 42},
         {"id": 6, "kind": "comment", "params": true},
         {"id": 7, "kind": "reminder", "params": {}},
         {"id": 8, "kind": "", "params": {"sender": "A"}},
         {"id": 9, "kind": "future", "params": {"sender": {"nested": 1}, "amount": ["1"]}}]
        """
        let rows = try JSONDecoder().decode([Row].self, from: Data(json.utf8))
        #expect(rows.map(\.id) == Array(1...9))
        #expect(rows[0].params?.sender == "Ana Lopez")
        #expect(rows[1].params == nil)
        for i in [2, 3, 4, 5] {
            let p = rows[i].params
            #expect(p != nil && p?.senderPresent == false, "row \(rows[i].id)")
            let out = NotificationRenderer.render(kind: rows[i].kind, type: "settlement", message: "M", params: p, bundle: Bundle.strings(for: .en) ?? .main)
            #expect(out.text == "M")
        }
        #expect(rows[7].params?.sender == "A" && rows[7].params?.senderPresent == true)
        #expect(rows[8].params?.sender == nil && rows[8].params?.senderPresent == true)  // key present, wrong type: reads as null
    }

    // MARK: Kind strings

    @Test func kindIsExactMatchOnly() throws {
        let json = #"{"sender": "Ana", "amount": "1.00", "currency": "USD", "is_direct": true}"#
        for kind in ["", " ", "Settlement", "SETTLEMENT", "settlement ", " settlement", "settlement\n", "expense", "comment "] {
            #expect(try render(kind, type: "settlement", json).text == "ENGLISH MESSAGE", "kind '\(kind)'")
        }
        // title for unknown kind follows type, not kind
        #expect(try render("Settlement", type: "reminder", json).title == "Payment Reminder")
    }

    // MARK: Amount strings

    @Test func oddAmountsNeverCrashAndNeverRenderGarbage() throws {
        let rejected = ["1e3", "1E3", "-5", "+5", " 12.50", "12.50 ", "12,50", "", "12.", ".5", ".", "0x10", "١٢", "12.5.0", "NaN", "inf",
                        "12\n", "1_000", "１２", "12.50\u{0000}"]
        for amount in rejected {
            let escaped = amount.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\u{0000}", with: "\\u0000")
            let out = try render("expense_added", expense(amount: escaped))
            #expect(out.text == "ENGLISH MESSAGE", "amount '\(escaped)' -> \(out.text)")
        }
        let accepted: [(String, String, String)] = [
            ("0", "USD", "$0.00"), ("0.00", "JPY", "¥0"), ("007.5", "USD", "$7.50"), ("12.345", "USD", "$12.35"),
            ("12.5", "JPY", "¥13"), ("0.4", "TWD", "NT$0"), ("0.5", "TWD", "NT$1"), ("1200.49", "JPY", "¥1200"),
            ("999999999999", "USD", "$999999999999.00")]
        for (amount, currency, expected) in accepted {
            #expect(try render("expense_added", expense(amount: amount, currency: currency)).text == "Ana added \"R\" — your share is \(expected)", "\(amount) \(currency)")
        }
    }

    @Test func hugeAmountsFallBackOrFormatSanely() throws {
        // Beyond Decimal's range the text must be the English message, never "NaN" or a wrong number.
        for digits in [12, 13, 38, 39, 40, 60, 400] {
            let amount = String(repeating: "9", count: digits)
            let text = try render("expense_added", expense(amount: amount)).text
            #expect(!text.contains("NaN") && !text.localizedCaseInsensitiveContains("nan"), "digits \(digits): \(text)")
            if text != "ENGLISH MESSAGE" {
                // If it renders, every digit must be there and nothing else: no silent truncation.
                #expect(text == "Ana added \"R\" — your share is $\(amount).00", "digits \(digits): \(text)")
            }
        }
        let longFraction = "1." + String(repeating: "3", count: 200)
        let text = try render("expense_added", expense(amount: longFraction)).text
        #expect(text == "Ana added \"R\" — your share is $1.33" || text == "ENGLISH MESSAGE", Comment(rawValue: text))
    }

    @Test func lowercaseOrPaddedCurrencyFallsBack() throws {
        for currency in ["usd", "Usd", " USD", "USD ", "US", "", "USDX"] {
            #expect(try render("expense_added", expense(amount: "1.00", currency: currency)).text == "ENGLISH MESSAGE", "'\(currency)'")
        }
    }

    // MARK: User text is data

    /// Foundation wraps format arguments in bidi isolates (U+2068/U+2069) when an argument has RTL controls;
    /// that is Apple's intended behaviour, not a change of the text.
    private func plain(_ s: String) -> String { s.filter { $0 != "\u{2068}" && $0 != "\u{2069}" } }

    @Test func descriptionAndGroupAppearVerbatim() throws {
        let nasty = ["%@", "%d %s %n", "{1}", "{2} {3}", "\\(name)", "\u{202E}rtl", "emoji 👨‍👩‍👧‍👦 e\u{0301}", "line1\nline2", String(repeating: "x", count: 20_000)]
        for text in nasty {
            let json = try String(data: JSONSerialization.data(withJSONObject: [
                "sender": "Ana Lee", "description": text, "preview": text, "group_name": text, "amount": "1.00", "currency": "USD", "is_direct": false] as [String: Any]), encoding: .utf8)!
            #expect(try plain(render("expense_added", json).text) == "Ana added \"\(text)\" — your share is $1.00")
            #expect(try plain(render("comment", type: "comment", json).text) == "Ana commented on \"\(text)\": \(text)")
            let sj = json
            #expect(try plain(render("settlement", type: "settlement", sj).text) == "Ana posted a settlement payment of $1.00 with you in \(text).")
            #expect(try plain(render("reminder", type: "reminder", sj).text) == "Ana sent a friendly reminder: you owe $1.00 in \(text).")
        }
    }

    @Test func senderVariants() throws {
        func text(_ sender: String) throws -> String {
            let json = try String(data: JSONSerialization.data(withJSONObject: ["sender": sender, "amount": "1.00", "currency": "USD", "is_direct": true]), encoding: .utf8)!
            return try render("settlement", type: "settlement", json).text
        }
        let prefix = " posted a settlement payment of $1.00 with you."
        #expect(try text(" ") == "Someone" + prefix)
        #expect(try text("\t") == "Someone" + prefix)
        #expect(try text("\u{00A0}") == "Someone" + prefix)
        #expect(try text("\n\n") == "Someone" + prefix)
        #expect(try text("  Ann Lee") == "Ann" + prefix)
        #expect(try text("Ann\u{00A0}Lee") == "Ann" + prefix)
        #expect(try text("%@") == "%@" + prefix)
        #expect(try text("{1} {2}") == "{1}" + prefix)
        #expect(try text(" Deleted user") == "Deleted" + prefix)
        #expect(try text("Deleted user ") == "Deleted" + prefix)
    }

    @Test func senderKeyAbsentOnEveryKind() throws {
        let missing = #"{"description": "d", "preview": "p", "amount": "1.00", "currency": "USD", "group_name": "G", "is_direct": true}"#
        for kind in ["expense_added", "settlement", "reminder", "comment"] {
            #expect(try render(kind, missing).text == "ENGLISH MESSAGE", Comment(rawValue: kind))
        }
    }

    // MARK: Payload encoding

    private func obj(_ row: SettleAPI.NotificationRow) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
    }
    private let me = UUID(), other = UUID(), group = UUID()

    @Test func expenseIDIsAJSONNumberEvenWhenHuge() throws {
        for id in [0, 1, Int.max] {
            let raw = String(data: try JSONEncoder().encode(SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: "G", amount: 1, currency: .usd, expenseID: id)), encoding: .utf8)!
            #expect(raw.contains("\"expense_id\":\(id)"), Comment(rawValue: raw))
            #expect(!raw.contains("\"expense_id\":\""))
        }
    }

    @Test func reminderAmountRoundingPerCurrency() throws {
        func amount(_ value: String, _ currency: Currency) throws -> String? {
            let params = try #require(try obj(SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: "G", senderName: "C", amount: Decimal(string: value)!, currency: currency))["params"] as? [String: Any])
            #expect(params["currency"] as? String == currency.code)
            return params["amount"] as? String
        }
        #expect(try amount("1200.5", .jpy) == "1201")
        #expect(try amount("1200.49", .jpy) == "1200")
        #expect(try amount("0.4", .twd) == "0")
        #expect(try amount("349.5", .twd) == "350")
        #expect(try amount("0.005", .usd) == "0.01")
        #expect(try amount("0.004", .usd) == "0.00")
        #expect(try amount("10", .gbp) == "10.00")
        #expect(try amount("1234567.891", .eur) == "1234567.89")
        #expect(try amount("999999999999.999", .usd) == "1000000000000.00")
        // The sent amount must itself pass the renderer's decimal check (no exponent, no grouping, no symbol).
        for c in Currency.allCases {
            let a = try #require(try amount("1234.5678", c))
            #expect(a.wholeMatch(of: /[0-9]+(\.[0-9]+)?/) != nil, "\(c): \(a)")
        }
    }

    @Test func messageCapCountsCodePointsNotGraphemes() throws {
        // Postgres char_length counts code points; a family emoji is 1 Character but 7 code points.
        let family = "👨‍👩‍👧‍👦"
        let long = String(repeating: family, count: 300)
        for row in [SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: long, amount: 5, currency: .usd, expenseID: 1),
                    SettleAPI.reminderRow(to: other, from: me, groupID: group, groupName: long, senderName: "Cy", amount: 5, currency: .usd)] {
            let message = try #require(try obj(row)["message"] as? String)
            #expect(message.unicodeScalars.count <= 500, "\(message.unicodeScalars.count) code points")
        }
        #expect(SettleAPI.cappedMessage(String(repeating: "a", count: 500)).count == 500)
        #expect(SettleAPI.cappedMessage("short") == "short")
        #expect(SettleAPI.cappedMessage("") == "")
    }

    // MARK: createdID

    @Test func createdIDOnOddResponses() {
        func id(_ s: String) -> Int? { AddExpenseAPI.createdID(from: Data(s.utf8)) }
        #expect(id(#"{"id": 1}"#) == 1)
        #expect(id(#"{"id": "12"}"#) == nil)
        #expect(id(#"{"id": null}"#) == nil)
        #expect(id(#"{"id": 1.5}"#) == nil)
        #expect(id(#"{"id": 99999999999999999999}"#) == nil)
        #expect(id(#"[{"id": 1}]"#) == nil)
        #expect(id("12") == nil)
        #expect(id("null") == nil)
        #expect(id("\"x\"") == nil)
        #expect(id("{") == nil)
        #expect(id(#"{"expense": {"id": 1}}"#) == nil)
        #expect(id(#"{"id": 9007199254740993}"#) == 9007199254740993)
    }

    // MARK: Locale

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var _saved: [AppLanguage] = []
        func add(_ l: AppLanguage) { lock.lock(); _saved.append(l); lock.unlock() }
        var saved: [AppLanguage] { lock.lock(); defer { lock.unlock() }; return _saved }
    }

    @MainActor @Test func lastLanguageWinsEvenWhenAnEarlierSaveIsSlow() async {
        // Real async path: the first save suspends longer than the second. The server must end on the last choice.
        final class Server: @unchecked Sendable { let lock = NSLock(); var value: AppLanguage?; func set(_ l: AppLanguage) { lock.lock(); value = l; lock.unlock() } }
        let server = Server()
        let sync = LocaleSync { language in
            try? await Task.sleep(for: .milliseconds(language == .ja ? 200 : 10))
            server.set(language)
        }
        let user = UUID()
        async let first = sync.sync(user: user, language: .ja)
        try? await Task.sleep(for: .milliseconds(20))
        async let second = sync.sync(user: user, language: .zhHant)
        _ = await first
        _ = await second
        #expect(server.value == .zhHant, "server ended on \(String(describing: server.value))")
    }

    @MainActor @Test func rapidRepeatsSaveOncePerChange() async {
        let log = Log()
        let sync = LocaleSync { language in try? await Task.sleep(for: .milliseconds(20)); log.add(language) }
        let user = UUID()
        let tasks = (0..<20).map { _ in Task { @MainActor in await sync.sync(user: user, language: .ja) } }
        for t in tasks { _ = await t.value }
        #expect(log.saved == [.ja])
        // Flip-flopping: every real change saves, in order.
        for l in [AppLanguage.en, .ja, .en, .zhHans] { await sync.sync(user: user, language: l) }
        #expect(log.saved == [.ja, .en, .ja, .en, .zhHans])
    }

    @MainActor @Test func userSwitchWithoutResetSavesForNewUser() async {
        let log = Log()
        let sync = LocaleSync { log.add($0) }
        let a = UUID(), b = UUID()
        #expect(await sync.sync(user: a, language: .ja))
        #expect(await sync.sync(user: b, language: .ja))
        #expect(await sync.sync(user: a, language: .ja))
        #expect(log.saved == [.ja, .ja, .ja])
    }

    @MainActor @Test func resetDuringInFlightSaveDoesNotLoseTheNextSave() async {
        let log = Log()
        let sync = LocaleSync { language in try? await Task.sleep(for: .milliseconds(50)); log.add(language) }
        let user = UUID()
        async let first = sync.sync(user: user, language: .ja)
        try? await Task.sleep(for: .milliseconds(10))
        sync.reset()
        let second = await sync.sync(user: user, language: .ja)
        _ = await first
        #expect(second)
        #expect(log.saved == [.ja, .ja])
    }

    @Test func wireValueIsStableForEveryCase() {
        for l in AppLanguage.allCases { #expect(!ProfileLocaleAPI.wireValue(for: l).isEmpty) }
        #expect(ProfileLocaleAPI.wireValue(for: .system) == "en")
    }
}

/// QA: the payload shapes the live server writes (specs/localization.md "Notification kinds"),
/// decoded the way `NotificationsAPI.load` does and rendered through `NotificationsAPI.Item`.
/// No network. Expected English sentences are the spec's.
@Suite("Notification live payload shapes")
struct NotificationLivePayloadTests {
    private struct Row: Decodable {
        let kind: String?; let type: String; let params: NotificationParams?
    }

    /// One `notifications` row as PostgREST returns it, turned into the Item the inbox shows.
    private func item(kind: String?, type: String, params: String, message: String = "ENGLISH MESSAGE") throws -> NotificationsAPI.Item {
        let kindJSON = kind.map { "\"\($0)\"" } ?? "null"
        let json = #"{"kind": \#(kindJSON), "type": "\#(type)", "params": \#(params)}"#
        let row = try JSONDecoder().decode(Row.self, from: Data(json.utf8))
        return NotificationsAPI.Item(id: 1, type: row.type, message: message, createdAt: .now, isRead: false, kind: row.kind, params: row.params)
    }

    private func text(_ kind: String, _ params: String) throws -> String {
        try item(kind: kind, type: kind == "expense_added" ? "expense" : kind, params: params).text
    }

    private func live(_ fields: String, direct: Bool? = nil, group: String = "Tokyo Trip", amount: String = "20.00", currency: String = "USD",
                      sender: String = "\"Jane Doe\"") -> String {
        let isDirect = direct.map { ", \"is_direct\": \($0)" } ?? ""
        return #"{"sender": \#(sender), "sender_id": "5f3b7a8e-0000-4000-8000-000000000001", "expense_id": 345, "group_id": "g1", "group_name": "\#(group)", "amount": "\#(amount)", "currency": "\#(currency)"\#(isDirect)\#(fields)}"#
    }

    // MARK: Direct groups

    @Test func directSettlementWithGroupNameDirectUsesTheNoGroupSentence() throws {
        let params = live("", direct: true, group: "Direct")
        let out = try item(kind: "settlement", type: "settlement", params: params)
        #expect(out.text == "Jane posted a settlement payment of $20.00 with you.")
        #expect(!out.text.contains("Direct"))
        #expect(out.title == "Payment Received")
    }

    @Test func directReminderWithGroupNameDirectUsesTheNoGroupSentence() throws {
        let params = live("", direct: true, group: "Direct")
        #expect(try text("reminder", params) == "Jane sent a friendly reminder: you owe $20.00.")
    }

    @Test func groupNameDirectInARealGroupStillShowsTheGroup() throws {
        // is_direct false: "Direct" is just a group someone named that.
        #expect(try text("settlement", live("", direct: false, group: "Direct")) == "Jane posted a settlement payment of $20.00 with you in Direct.")
    }

    // MARK: is_direct shapes

    @Test func isDirectShapes() throws {
        // string "true": the row is invalid, never treated as direct, never "in Direct".
        #expect(try text("settlement", live(#", "is_direct": "true""#, group: "Direct")) == "ENGLISH MESSAGE")
        #expect(try text("reminder", live(#", "is_direct": "false""#)) == "ENGLISH MESSAGE")
        #expect(try text("settlement", live(#", "is_direct": 1"#)) == "ENGLISH MESSAGE")
        // absent = false: needs the group name.
        #expect(try text("reminder", live("")) == "Jane sent a friendly reminder: you owe $20.00 in Tokyo Trip.")
        #expect(try text("reminder", #"{"sender": "A", "amount": "1.00", "currency": "USD"}"#) == "ENGLISH MESSAGE")
    }

    // MARK: expense_id

    @Test func expenseIDAsNumberStringOrOddIsIgnoredByRendering() throws {
        for id in ["345", "\"345\"", "null", "1.5", "[1]", "99999999999999999999"] {
            let params = live("").replacingOccurrences(of: #""expense_id": 345"#, with: #""expense_id": \#(id)"#)
            #expect(try text("settlement", params + "") == "Jane posted a settlement payment of $20.00 with you in Tokyo Trip.", "expense_id \(id)")
        }
        let p = try JSONDecoder().decode(NotificationParams.self, from: Data(live("").utf8))
        #expect(p.expenseID == 345)
        let s = try JSONDecoder().decode(NotificationParams.self, from: Data(live("").replacingOccurrences(of: "345", with: "\"345\"").utf8))
        #expect(s.expenseID == nil)
    }

    // MARK: Amounts

    @Test func tooManyDecimalsForZeroDecimalCurrenciesRoundInsteadOfBreaking() throws {
        #expect(try text("settlement", live("", direct: true, amount: "1500.5", currency: "JPY")) == "Jane posted a settlement payment of ¥1501 with you.")
        #expect(try text("settlement", live("", direct: true, amount: "1500.49", currency: "JPY")) == "Jane posted a settlement payment of ¥1500 with you.")
        #expect(try text("reminder", live("", direct: true, amount: "350.5", currency: "TWD")) == "Jane sent a friendly reminder: you owe NT$351.")
        #expect(try text("expense_added", live(#", "description": "Ramen""#, amount: "1500.5", currency: "JPY")) == "Jane added \"Ramen\" — your share is ¥1501")
    }

    @Test func badAmountsFallBackToTheMessageOnEveryKind() throws {
        let bad = ["-12.50", "-0", "abc", "1,500", "", "12.50 USD", "$12.50", "NaN", "Infinity", "0x1F", "1e2", "{1}", "{3}", "%@"]
        for amount in bad {
            for (kind, extra) in [("expense_added", #", "description": "R""#), ("settlement", ""), ("reminder", "")] {
                let out = try item(kind: kind, type: kind == "expense_added" ? "expense" : kind, params: live(extra, direct: true, amount: amount))
                #expect(out.text == "ENGLISH MESSAGE", "\(kind) amount '\(amount)' -> \(out.text)")
                #expect(!out.text.contains("{1}") && !out.text.contains("{2}") && !out.text.contains("{3}"))
            }
        }
    }

    @Test func unknownCurrencyCodesFallBack() throws {
        for code in ["CHF", "XXX", "BTC", "usd", "US", "", "null"] {
            let params = code == "null"
                ? #"{"sender": "A", "amount": "1.00", "currency": null, "is_direct": true}"#
                : live("", direct: true, currency: code)
            #expect(try text("reminder", params) == "ENGLISH MESSAGE", "currency '\(code)'")
        }
        for code in ["USD", "JPY", "EUR", "GBP", "TWD"] {
            #expect(try text("reminder", live("", direct: true, amount: "5", currency: code)) != "ENGLISH MESSAGE", "\(code)")
        }
    }

    // MARK: Sender, extras, long text

    @Test func nullSenderReadsAsSomeoneOnEveryKind() throws {
        #expect(try text("expense_added", live(#", "description": "R""#, sender: "null")) == "Someone added \"R\" — your share is $20.00")
        #expect(try text("settlement", live("", direct: true, sender: "null")) == "Someone posted a settlement payment of $20.00 with you.")
        #expect(try text("reminder", live("", sender: "null")) == "Someone sent a friendly reminder: you owe $20.00 in Tokyo Trip.")
        #expect(try text("comment", #"{"sender": null, "description": "d", "preview": "p"}"#) == "Someone commented on \"d\": p")
    }

    @Test func unexpectedExtraKeysAreIgnored() throws {
        let extras = #", "future": {"a": [1, 2, {"b": null}]}, "tags": ["x"], "is_group": 3, "version": 2"#
        #expect(try text("settlement", live(extras)) == "Jane posted a settlement payment of $20.00 with you in Tokyo Trip.")
        #expect(try text("expense_added", live(extras + #", "description": "Ramen""#)) == "Jane added \"Ramen\" — your share is $20.00")
    }

    @Test func veryLongDescriptionAndPreviewRenderVerbatim() throws {
        let long = String(repeating: "寿司 ", count: 20_000)
        #expect(try text("expense_added", live(#", "description": "\#(long)""#)) == "Jane added \"\(long)\" — your share is $20.00")
        let out = try text("comment", #"{"sender": "Jane Doe", "description": "d", "preview": "\#(long)"}"#)
        #expect(out == "Jane commented on \"d\": \(long)")
    }

    // MARK: kind / params / type combinations

    @Test func kindWithNullOrNonObjectParamsShowsTheMessageWithTheKindTitle() throws {
        for params in ["null", "[]", "\"x\"", "5", "true"] {
            let out = try item(kind: "settlement", type: "settlement", params: params)
            #expect(out.text == "ENGLISH MESSAGE", "params \(params)")
            #expect(out.title == "Payment Received")
            #expect(out.systemImage == "banknote")
        }
    }

    @Test func kindAndTypeMismatchFollowTheKind() throws {
        let out = try item(kind: "reminder", type: "expense", params: live("", direct: true))
        #expect(out.title == "Payment Reminder")
        #expect(out.systemImage == "bell")
        #expect(out.text == "Jane sent a friendly reminder: you owe $20.00.")
        // Unknown kind: the type decides, the message is shown, params are not used.
        let unknown = try item(kind: "future_kind", type: "reminder", params: live("", direct: true))
        #expect(unknown.title == "Payment Reminder")
        #expect(unknown.systemImage == "bell")
        #expect(unknown.text == "ENGLISH MESSAGE")
    }

    @Test func oldRowWithNullKindIgnoresParams() throws {
        let out = try item(kind: nil, type: "settlement", params: live("", direct: true), message: "Jane Doe posted a settlement payment of 20.00 USD with you.")
        #expect(out.text == "Jane Doe posted a settlement payment of 20.00 USD with you.")
        #expect(out.title == "Payment Received")
        #expect(out.systemImage == "banknote")
        let none = try item(kind: nil, type: "expense", params: "null", message: "old text")
        #expect(none.text == "old text" && none.title == "New Expense")
    }

    // MARK: No crash on hostile shapes

    @Test func everyKindSurvivesEveryParamShape() throws {
        let shapes = ["null", "{}", "[]", "\"s\"", "0", "false", #"{"sender": {"a": 1}}"#, #"{"sender": [], "amount": {}, "currency": [], "description": {}, "preview": 0, "group_name": [], "is_direct": {}}"#]
        for kind in ["expense_added", "settlement", "reminder", "comment", "bogus"] {
            for params in shapes {
                let out = try item(kind: kind, type: kind, params: params)
                #expect(out.text == "ENGLISH MESSAGE", "\(kind) \(params)")
            }
        }
    }
}
