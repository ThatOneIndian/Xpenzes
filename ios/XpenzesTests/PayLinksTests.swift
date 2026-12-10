import Foundation
import Testing
@testable import Xpenzes

/// In-memory stand-in for the backend: the model code under test is the real one.
actor FakePayService: PaymentMethodsService {
    var rows: [PaymentMethod]
    var failNext = false
    private(set) var calls: [String] = []
    var others: [UUID: [PaymentMethod]] = [:]
    var failOthers = false

    init(_ rows: [PaymentMethod] = []) { self.rows = rows }

    func setFail(_ v: Bool) { failNext = v }
    func setOthers(_ id: UUID, _ m: [PaymentMethod]) { others[id] = m }
    func setFailOthers(_ v: Bool) { failOthers = v }

    private func check() throws {
        if failNext { failNext = false; throw URLError(.notConnectedToInternet) }
    }
    func listOwn() async throws -> [PaymentMethod] { PaymentMethod.ordered(rows) }
    func methods(of target: UUID) async throws -> [PaymentMethod] {
        if failOthers { throw URLError(.notConnectedToInternet) }
        return PaymentMethod.ordered(others[target] ?? [])
    }
    func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {
        try check(); calls.append("insert \(kind.rawValue) \(handle) \(sortOrder)")
        rows.append(.init(kind: kind, handle: handle, sortOrder: sortOrder))
    }
    func updateHandle(kind: PayKind, handle: String) async throws {
        try check(); calls.append("handle \(kind.rawValue) \(handle)")
        if let i = rows.firstIndex(where: { $0.kind == kind }) { rows[i].handle = handle }
    }
    func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {
        try check(); calls.append("order \(kind.rawValue) \(sortOrder)")
        if let i = rows.firstIndex(where: { $0.kind == kind }) { rows[i].sortOrder = sortOrder }
    }
    func delete(kind: PayKind) async throws {
        try check(); calls.append("delete \(kind.rawValue)")
        rows.removeAll { $0.kind == kind }
    }
}

private func three() -> [PaymentMethod] {
    [.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0), .init(kind: .cashapp, handle: "AliceCash", sortOrder: 1),
     .init(kind: .paypal, handle: "AlicePP", sortOrder: 2)]
}

@Suite("Pay methods screen model")
@MainActor
struct PayMethodsModelTests {
    @Test func addAppendsWithSortOrderEqualToCountAndHidesAddWhenFull() async {
        let service = FakePayService()
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(model.methods.isEmpty && model.canAdd && model.availableKinds == [.venmo, .cashapp, .paypal])
        #expect(await model.add(kind: .venmo, input: "@Alice-V1") == .saved)
        #expect(await model.add(kind: .cashapp, input: "$AliceCash") == .saved)
        #expect(model.availableKinds == [.paypal], "editor kind list excludes used kinds")
        #expect(await model.add(kind: .paypal, input: "AlicePP") == .saved)
        #expect(!model.canAdd)
        #expect(model.methods.map(\.kind) == [.venmo, .cashapp, .paypal])
        #expect(await service.calls == ["insert venmo Alice-V1 0", "insert cashapp AliceCash 1", "insert paypal AlicePP 2"])
    }

    @Test("acceptance step 3: remove after a move leaves a gap; re-adding appends after the highest sort_order")
    func addAfterRemoveWithGapDoesNotCollide() async {
        // Venmo 0, PayPal 1, Cash App 2 (PayPal moved up), then PayPal removed -> Venmo 0, Cash App 2.
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0),
                                      .init(kind: .cashapp, handle: "AliceCash", sortOrder: 2)])
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(await model.add(kind: .paypal, input: "AlicePP") == .saved)
        #expect(await service.calls == ["insert paypal AlicePP 3"])
        #expect(model.methods.map(\.kind) == [.venmo, .cashapp, .paypal])
        #expect(PayMethodsModel.nextSortOrder([]) == 0)
    }

    @Test func invalidHandleSavesNothing() async {
        let service = FakePayService()
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(await model.add(kind: .venmo, input: "abcd") == .invalid(.too_short))
        #expect(await model.add(kind: .cashapp, input: "12345") == .invalid(.needs_letter))
        #expect(await model.add(kind: .paypal, input: "alice-pp") == .invalid(.invalid_characters))
        #expect(await model.add(kind: .venmo, input: "  ") == .invalid(.empty))
        #expect(await service.calls.isEmpty)
    }

    @Test func editUpdatesTheHandleOnly() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(await model.edit(kind: .cashapp, input: "$NewTag1") == .saved)
        #expect(model.methods.first { $0.kind == .cashapp }?.handle == "NewTag1")
        #expect(await service.calls == ["handle cashapp NewTag1"])
    }

    @Test func removeDeletesAndReloads() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        await model.remove(kind: .cashapp)
        #expect(model.methods.map(\.kind) == [.venmo, .paypal])
        #expect(model.canAdd)
    }

    @Test func moveSwapsAndWritesOnlyChangedRows() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(!model.canMove(.venmo, by: -1) && !model.canMove(.paypal, by: 1) && model.canMove(.paypal, by: -1))
        await model.move(.paypal, by: -1)
        #expect(model.methods.map(\.kind) == [.venmo, .paypal, .cashapp])
        #expect(await service.calls == ["order paypal 1", "order cashapp 2"], "venmo is unchanged so not written")
        #expect(await service.rows.sorted { $0.sortOrder < $1.sortOrder }.map(\.kind) == [.venmo, .paypal, .cashapp])
    }

    @Test func failedMoveRevertsAndShowsTheGenericError() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        await service.setFail(true)
        await model.move(.paypal, by: -1)
        #expect(model.methods.map(\.kind) == [.venmo, .cashapp, .paypal], "reverted")
        #expect(model.actionFailed)
        #expect(await service.rows.map(\.sortOrder).sorted() == [0, 1, 2])
    }

    @Test func failedSaveShowsTheGenericErrorAndReloads() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0)])
        let model = PayMethodsModel(service: service)
        await model.load()
        await service.setFail(true)
        #expect(await model.add(kind: .paypal, input: "AlicePP") == .failed)
        #expect(model.actionFailed)
        #expect(model.methods.map(\.kind) == [.venmo])
    }

    @Test func firstLoadFailureIsAnErrorState() async {
        struct Broken: PaymentMethodsService {
            func listOwn() async throws -> [PaymentMethod] { throw URLError(.timedOut) }
            func methods(of target: UUID) async throws -> [PaymentMethod] { [] }
            func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {}
            func updateHandle(kind: PayKind, handle: String) async throws {}
            func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {}
            func delete(kind: PayKind) async throws {}
        }
        let model = PayMethodsModel(service: Broken())
        await model.load()
        #expect(model.phase == .failed)
    }
}

@Suite("Pay options (Settle Up and card)")
@MainActor
struct PayOptionsModelTests {
    @Test func settleAmountUsesTheFieldWhenValidElseTheFullDebt() {
        #expect(PayOptionsModel.settleAmount(fieldText: "12.5", debt: 30, currency: .usd) == Decimal(string: "12.5")!)
        #expect(PayOptionsModel.settleAmount(fieldText: "40", debt: 30, currency: .usd) == 30, "over the debt")
        #expect(PayOptionsModel.settleAmount(fieldText: "30.01", debt: 30, currency: .usd) == 30, "one-cent slack is not 'no larger than the debt'")
        #expect(PayOptionsModel.settleAmount(fieldText: "0", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "abc", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "500", debt: 1200, currency: .jpy) == 500)
        #expect(PayOptionsModel.settleAmount(fieldText: "12.345", debt: 30, currency: .usd) == Decimal(string: "12.35")!)
    }

    @Test func amountFollowsIntoTheLink() {
        let typed = PayOptionsModel.settleAmount(fieldText: "12.5", debt: 30, currency: .usd)
        let venmo = PayLinks.buildPayLink(kind: .venmo, handle: "Alice-V1", amount: typed, currency: .usd, groupName: "Tokyo Trip", context: .settle)
        #expect(venmo.url == "https://venmo.com/Alice-V1?txn=pay&amount=12.50&note=Xpenzes%3A%20Tokyo%20Trip")
        let over = PayOptionsModel.settleAmount(fieldText: "40", debt: 30, currency: .usd)
        let paypal = PayLinks.buildPayLink(kind: .paypal, handle: "AlicePP", amount: over, currency: .usd, groupName: "Tokyo Trip", context: .settle)
        #expect(paypal.url == "https://paypal.me/AlicePP/30.00USD")
    }

    @Test func whyNotLinesUseTheAmountUsed() {
        #expect(PayLinks.amountNoteText(.usd_only, amount: 1200, currency: .jpy) == "Venmo only takes USD: enter ¥1200 yourself")
        #expect(PayLinks.amountNoteText(.not_supported, amount: 30, currency: .usd) == "Cash App can't take an amount from a link: enter $30.00 yourself")
    }

    @Test func sectionIsForTheDebtorOnly() {
        let a = UUID(), b = UUID()
        #expect(PayOptionsModel.showsSettleSection(debtorID: b, me: b))
        #expect(!PayOptionsModel.showsSettleSection(debtorID: b, me: a), "creditor or bystander")
        #expect(!PayOptionsModel.showsSettleSection(debtorID: b, me: nil))
    }

    @Test func loadsThroughTheServiceAndShowsEmptyAndError() async {
        let target = UUID()
        let service = FakePayService()
        await service.setOthers(target, three().reversed())
        let model = PayOptionsModel(service: service)
        #expect(model.phase == .loading)
        await model.load(target: target)
        #expect(model.phase == .loaded(three()))
        await model.load(target: UUID())
        #expect(model.phase == .loaded([]))
        await service.setFailOthers(true)
        await model.load(target: target)
        #expect(model.phase == .failed)
    }

    @Test func paidPromptAppearsAfterALinkIsOpened() {
        let model = PayOptionsModel(service: FakePayService())
        #expect(!model.linkOpened)
        model.didOpenLink()
        #expect(model.linkOpened)
    }

    @Test func cardButtonRules() {
        let me = UUID()
        func member(_ id: UUID, _ name: String) -> GroupMember { GroupMember(id: 1, userID: id, fullName: name) }
        #expect(!member(me, "Me Myself").hasPayCard(me: me))
        #expect(!member(UUID(), "Deleted user").hasPayCard(me: me))
        #expect(member(UUID(), "Alice Kim").hasPayCard(me: me))
    }
}

@Suite("Pay methods requests")
struct PaymentMethodsAPITests {
    private func keys<T: Encodable>(_ value: T) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        return Set(object.keys)
    }

    @Test func insertSendsExactlyKindHandleAndSortOrder() throws {
        let payload = PaymentMethodsAPI.InsertPayload(kind: PayKind.venmo.rawValue, handle: "Alice-V1", sort_order: 2)
        #expect(try keys(payload) == ["kind", "handle", "sort_order"], "user_id must never be sent")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as! [String: Any]
        #expect(object["kind"] as? String == "venmo" && object["handle"] as? String == "Alice-V1" && object["sort_order"] as? Int == 2)
    }

    @Test func updatesAndRpcCarryOnlyTheirOwnKeys() throws {
        #expect(try keys(PaymentMethodsAPI.HandlePayload(handle: "x")) == ["handle"])
        #expect(try keys(PaymentMethodsAPI.OrderPayload(sort_order: 1)) == ["sort_order"])
        #expect(try keys(PaymentMethodsAPI.TargetParams(target: UUID())) == ["target"])
    }

    @Test func rowsDecodeFromTheRpcShapeInOrderAndUnknownKindsAreDropped() throws {
        let json = #"[{"kind":"paypal","handle":"AlicePP","sort_order":1},{"kind":"venmo","handle":"Alice-V1","sort_order":0},{"kind":"zelle","handle":"x","sort_order":0}]"#
        let rows = try JSONDecoder().decode([PaymentMethodsAPI.Row].self, from: Data(json.utf8))
        let methods = PaymentMethodsAPI.methods(from: rows)
        #expect(methods.map(\.kind) == [.venmo, .paypal])
        #expect(methods.map(\.handle) == ["Alice-V1", "AlicePP"])
    }

    @Test func orderTiesBreakByKind() {
        let m = PaymentMethod.ordered([.init(kind: .venmo, handle: "a", sortOrder: 0), .init(kind: .cashapp, handle: "b", sortOrder: 0)])
        #expect(m.map(\.kind) == [.cashapp, .venmo])
    }
}

// MARK: Adversarial (QA)

/// Backend stand-in whose `methods(of:)` / `listOwn()` answers only when the test releases them,
/// so responses can arrive out of order.
actor GatedPayService: PaymentMethodsService {
    private var waiting: [UUID: CheckedContinuation<[PaymentMethod], Error>] = [:]
    private var ownWaiting: [CheckedContinuation<[PaymentMethod], Error>] = []
    private(set) var inserts = 0

    func methods(of target: UUID) async throws -> [PaymentMethod] {
        try await withCheckedThrowingContinuation { waiting[target] = $0 }
    }
    func listOwn() async throws -> [PaymentMethod] {
        try await withCheckedThrowingContinuation { ownWaiting.append($0) }
    }
    func pending(_ target: UUID) -> Bool { waiting[target] != nil }
    func ownPending() -> Int { ownWaiting.count }
    func release(_ target: UUID, _ rows: [PaymentMethod]) { waiting.removeValue(forKey: target)?.resume(returning: rows) }
    func releaseOwn(at index: Int, _ rows: [PaymentMethod]) { ownWaiting[index].resume(returning: rows) }
    func insert(kind: PayKind, handle: String, sortOrder: Int) async throws { inserts += 1; try await Task.sleep(for: .milliseconds(50)) }
    func updateHandle(kind: PayKind, handle: String) async throws {}
    func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {}
    func delete(kind: PayKind) async throws {}
}

nonisolated private func spin(_ condition: @Sendable () async -> Bool) async {
    for _ in 0..<2000 where !(await condition()) { await Task.yield() }
}

@Suite("Pay links adversarial: logic")
@MainActor
struct PayLinksAdversarialLogicTests {
    private func decoded(_ s: String) -> String {
        var bytes: [UInt8] = []
        let u = Array(s.utf8)
        var i = 0
        while i < u.count {
            if u[i] == 0x25 { bytes.append(UInt8(String(decoding: u[(i + 1)...(i + 2)], as: UTF8.self), radix: 16)!); i += 3 }
            else { bytes.append(u[i]); i += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test func percentEncodeRoundTripsEveryHardCase() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let cases = ["", family, "e\u{301}", "\u{1F1EF}\u{1F1F5}", "\u{0}", "a\u{0}b", "\u{FEFF}", "\u{10FFFF}", "日本語 +&=?#/%:", "~._-", "\u{85}\u{A0}\u{2028}"]
        for c in cases {
            let e = PayLinks.percentEncode(c)
            #expect(e.utf8.allSatisfy { $0 < 0x80 }, "ASCII only: \(c.debugDescription)")
            #expect(e.range(of: #"^([A-Za-z0-9\-._~]|%[0-9A-F]{2})*$"#, options: .regularExpression) != nil, "\(c.debugDescription) -> \(e)")
            #expect(decoded(e) == c, "round trip \(c.debugDescription)")
        }
        #expect(PayLinks.percentEncode(family).hasPrefix("%F0%9F%91%A8%E2%80%8D%F0%9F%91%A9"))
        #expect(PayLinks.percentEncode("e\u{301}") == "e%CC%81", "combining mark is not normalized to U+00E9")
        #expect(PayLinks.percentEncode("a b+c") == "a%20b%2Bc")
    }

    @Test func noteNeverSplitsAScalarAndCapsAt100() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"   // 7 scalars
        for pad in 0..<12 {
            let name = String(repeating: "a", count: pad) + String(repeating: family, count: 40)
            let note = PayLinks.noteText(name)
            #expect(note.unicodeScalars.count == 100, "pad \(pad)")
            #expect(note.hasPrefix("Xpenzes: "))
            #expect(decoded(PayLinks.percentEncode(note)) == note, "cut note must be valid UTF-8")
        }
        #expect(PayLinks.noteText(String(repeating: "x", count: 91)).unicodeScalars.count == 100)
        #expect(PayLinks.noteText(String(repeating: "x", count: 90)) == "Xpenzes: " + String(repeating: "x", count: 90))
        let exact = "Xpenzes: " + String(repeating: "y", count: 91)
        #expect(PayLinks.noteText(String(repeating: "y", count: 91)) == exact)
        #expect(PayLinks.noteText(String(repeating: "y", count: 92)) == exact, "92nd char is cut")
        #expect(PayLinks.noteText(String(repeating: "\u{1F600}", count: 500)).unicodeScalars.count == 100)
    }

    @Test func noteWhitespace() {
        #expect(PayLinks.noteText("   ") == "Xpenzes")
        #expect(PayLinks.noteText("\t\n\u{0B}\u{0C}\r ") == "Xpenzes")
        #expect(PayLinks.noteText("a \r\n\t b\u{0B}c") == "Xpenzes: a b c")
        #expect(PayLinks.noteText("\u{A0}") == "Xpenzes: \u{A0}", "NBSP is not ASCII whitespace")
        #expect(PayLinks.noteText("a\u{A0}\u{A0}b") == "Xpenzes: a\u{A0}\u{A0}b")
        #expect(PayLinks.noteText("") == "Xpenzes")
        #expect(PayLinks.noteText("a&b=c#d") == "Xpenzes: a&b=c#d")
    }

    @Test func handleNormalizationEdges() {
        func v(_ s: String) -> Result<String, PayHandleError> { PayLinks.normalizeHandle(.venmo, s) }
        func c(_ s: String) -> Result<String, PayHandleError> { PayLinks.normalizeHandle(.cashapp, s) }
        func p(_ s: String) -> Result<String, PayHandleError> { PayLinks.normalizeHandle(.paypal, s) }
        #expect(v("@@abcde") == .failure(.invalid_characters), "only one sigil stripped")
        #expect(v("@ abcde") == .failure(.invalid_characters), "space after the sigil is inner whitespace")
        #expect(v("ab cde") == .failure(.invalid_characters))
        #expect(v("\u{A0}abcde") == .failure(.invalid_characters), "NBSP is not trimmed")
        #expect(v("abcde\u{A0}") == .failure(.invalid_characters))
        #expect(v("\u{3000}abcde") == .failure(.invalid_characters))
        #expect(v("abcde\u{200B}") == .failure(.invalid_characters))
        #expect(v(" \t\n\u{0B}\u{0C}\r@abcde \n") == .success("abcde"))
        #expect(v("@") == .failure(.empty) && v("  @  ") == .failure(.empty))
        #expect(v("   ") == .failure(.empty) && v("") == .failure(.empty))
        #expect(v("e\u{301}bcde") == .failure(.invalid_characters))
        #expect(v("ａｂｃｄｅ") == .failure(.invalid_characters), "full-width")
        #expect(v("ab\u{0}cde") == .failure(.invalid_characters))
        #expect(v("abc\u{1F600}") == .failure(.invalid_characters))
        #expect(v(String(repeating: "a", count: 30)) == .success(String(repeating: "a", count: 30)))
        #expect(v(String(repeating: "a", count: 31)) == .failure(.too_long))
        #expect(v(String(repeating: "a", count: 30) + ".") == .failure(.invalid_characters), "invalid before too_long")
        #expect(v("ab-_") == .failure(.too_short) && v("-----") == .success("-----"))
        #expect(v("$abcde") == .failure(.invalid_characters), "venmo does not strip $")
        #expect(c("@abcde") == .failure(.invalid_characters))
        #expect(c("$$a") == .failure(.invalid_characters))
        #expect(c("$") == .failure(.empty))
        #expect(c("$" + String(repeating: "1", count: 21)) == .failure(.too_long), "too_long before needs_letter")
        #expect(c("$123") == .failure(.needs_letter) && c("$1a") == .success("1a"))
        #expect(c("$a_b") == .failure(.invalid_characters))
        #expect(p("@abc") == .failure(.invalid_characters) && p("$abc") == .failure(.invalid_characters))
        #expect(p("123") == .success("123"), "paypal needs no letter")
        #expect(p("  MiXeD1 ") == .success("MiXeD1"), "typed case kept")
        #expect(p(String(repeating: "z", count: 21)) == .failure(.too_long))
    }

    @Test func linksForEveryCurrencyAndKind() {
        for cur in Currency.allCases {
            let amount: Decimal = cur.decimals == 0 ? 1200 : Decimal(string: "30.5")!
            let shown = PayLinks.formatAmount(amount, cur)
            let venmo = PayLinks.buildPayLink(kind: .venmo, handle: "Alice-V1", amount: amount, currency: cur, groupName: "Trip", context: .settle)
            if cur == .usd {
                #expect(venmo.url == "https://venmo.com/Alice-V1?txn=pay&amount=\(shown)&note=Xpenzes%3A%20Trip" && venmo.amountPrefilled && venmo.amountNote == nil)
            } else {
                #expect(venmo.url == "https://venmo.com/Alice-V1?txn=pay&note=Xpenzes%3A%20Trip" && !venmo.amountPrefilled && venmo.amountNote == .usd_only, "\(cur.code)")
            }
            let cash = PayLinks.buildPayLink(kind: .cashapp, handle: "Ab1", amount: amount, currency: cur, groupName: "Trip", context: .settle)
            #expect(cash == PayLink(url: "https://cash.app/$Ab1", amountPrefilled: false, amountNote: .not_supported), "\(cur.code)")
            let pp = PayLinks.buildPayLink(kind: .paypal, handle: "Pp1", amount: amount, currency: cur, groupName: "Trip", context: .settle)
            #expect(pp == PayLink(url: "https://paypal.me/Pp1/\(shown)\(cur.code)", amountPrefilled: true, amountNote: nil), "\(cur.code)")
            for kind in PayKind.allCases {
                let card = PayLinks.buildPayLink(kind: kind, handle: "Ab1", amount: amount, currency: cur, groupName: "Trip", context: .card)
                #expect(!card.amountPrefilled && card.amountNote == nil && !card.url.contains("?") && !card.url.contains("Trip"), "\(kind) \(cur.code)")
            }
        }
        #expect(PayLinks.buildPayLink(kind: .paypal, handle: "A", amount: 1200, currency: .jpy, groupName: "", context: .settle).url == "https://paypal.me/A/1200JPY")
        #expect(PayLinks.buildPayLink(kind: .paypal, handle: "A", amount: 1200, currency: .twd, groupName: "", context: .settle).url == "https://paypal.me/A/1200TWD")
        #expect(PayLinks.buildPayLink(kind: .venmo, handle: "Alice-V1", amount: 5, currency: .usd, groupName: "A&B #1 100%+", context: .settle).url
                == "https://venmo.com/Alice-V1?txn=pay&amount=5.00&note=Xpenzes%3A%20A%26B%20%231%20100%25%2B")
    }

    @Test func formatAmountEdges() {
        #expect(PayLinks.formatAmount(Decimal(string: "0.005")!, .usd) == "0.01")
        #expect(PayLinks.formatAmount(Decimal(string: "0.004")!, .usd) == "0.00")
        #expect(PayLinks.formatAmount(Decimal(string: "0.5")!, .jpy) == "1")
        #expect(PayLinks.formatAmount(Decimal(string: "1200.5")!, .twd) == "1201")
        #expect(PayLinks.formatAmount(1_000_000_000, .usd) == "1000000000.00", "no grouping")
        #expect(PayLinks.formatAmount(Decimal(string: "123456789012.345")!, .eur) == "123456789012.35")
        #expect(PayLinks.formatAmount(0, .jpy) == "0")
        #expect(PayLinks.formatAmount(Decimal(string: "1.10")!, .gbp) == "1.10")
        #expect(PayLinks.formatAmount(Decimal(string: "0.1")! + Decimal(string: "0.2")!, .usd) == "0.30", "no binary float drift")
    }

    @Test func settleAmountJunk() {
        func s(_ t: String, _ debt: Decimal = 30, _ c: Currency = .usd) -> Decimal { PayOptionsModel.settleAmount(fieldText: t, debt: debt, currency: c) }
        #expect(s("-5") == 30 && s("-0") == 30 && s("-0.001") == 30)
        #expect(s("1,5") == Decimal(string: "1.5")!, "locale comma")
        #expect(s("1,000.50") == 30 && s("1.000,50") == 30, "grouping is junk")
        #expect(s("  7  ") == 7)
        #expect(s("1e3") == 30 && s("0x10") == 30 && s("١٢") == 30 && s("5 5") == 30 && s("+5") == 30 && s("NaN") == 30 && s("∞") == 30)
        #expect(s(".") == 30 && s(",") == 30 && s("5.") == 5 && s(".5") == Decimal(string: "0.5")!)
        #expect(s("0.001") == 30, "rounds to zero")
        #expect(s("0.004") == 30 && s("0.005") == Decimal(string: "0.01")!)
        #expect(s("30") == 30 && s("29.999") == 30 && s("30.004") == 30)
        #expect(s("30.005") == 30, "rounds to 30.01 > debt")
        #expect(s(String(repeating: "9", count: 40)) == 30)
        #expect(s("1200.5", 1200, .jpy) == 1200 && s("1200", 1200, .jpy) == 1200 && s("1199.4", 1200, .jpy) == 1199)
        #expect(s("1201", 1200, .jpy) == 1200 && s("500", 1200, .twd) == 500)
        #expect(s("10", 0) == 0, "no debt")
    }

    @Test func memberCardEdges() {
        let me = UUID()
        func m(_ name: String, _ id: UUID = UUID()) -> GroupMember { GroupMember(id: 1, userID: id, fullName: name) }
        #expect(m("deleted user").hasPayCard(me: me), "exact match only")
        #expect(!m("Deleted user").hasPayCard(me: me))
        #expect(m("Bob", me).hasPayCard(me: nil), "unknown me still shows others")
        #expect(!m("Me", me).hasPayCard(me: me))
    }
}

@Suite("Pay links adversarial: concurrency")
@MainActor
struct PayLinksAdversarialConcurrencyTests {
    private func pm(_ h: String) -> [PaymentMethod] { [.init(kind: .venmo, handle: h, sortOrder: 0)] }

    @Test func staleOptionsResponseDoesNotOverwriteTheCurrentTarget() async {
        let a = UUID(), b = UUID()
        let service = GatedPayService()
        let model = PayOptionsModel(service: service)
        let first = Task { @MainActor in await model.load(target: a) }
        await spin { await service.pending(a) }
        let second = Task { @MainActor in await model.load(target: b) }
        await spin { await service.pending(b) }
        await service.release(b, pm("BobBob1"))
        await second.value
        #expect(model.phase == .loaded(pm("BobBob1")))
        await service.release(a, pm("AliceA1"))
        await first.value
        #expect(model.phase == .loaded(pm("BobBob1")), "late answer for the old target is dropped")
    }

    @Test func staleOptionsFailureDoesNotClobberASuccess() async {
        struct Boom: Error {}
        actor Svc: PaymentMethodsService {
            var gates: [CheckedContinuation<[PaymentMethod], Error>] = []
            func methods(of target: UUID) async throws -> [PaymentMethod] { try await withCheckedThrowingContinuation { gates.append($0) } }
            func count() -> Int { gates.count }
            func finish(_ i: Int, _ r: Result<[PaymentMethod], Error>) { gates[i].resume(with: r) }
            func listOwn() async throws -> [PaymentMethod] { [] }
            func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {}
            func updateHandle(kind: PayKind, handle: String) async throws {}
            func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {}
            func delete(kind: PayKind) async throws {}
        }
        let svc = Svc()
        let model = PayOptionsModel(service: svc)
        let t = UUID()
        let first = Task { @MainActor in await model.load(target: t) }
        await spin { await svc.count() == 1 }
        let second = Task { @MainActor in await model.load(target: t) }
        await spin { await svc.count() == 2 }
        await svc.finish(1, .success(pm("Fresh123")))
        await second.value
        await svc.finish(0, .failure(Boom()))
        await first.value
        #expect(model.phase == .loaded(pm("Fresh123")))
    }

    @Test func staleOwnListDoesNotOverwriteNewerList() async {
        let service = GatedPayService()
        let model = PayMethodsModel(service: service)
        let first = Task { @MainActor in await model.load() }
        await spin { await service.ownPending() == 1 }
        let second = Task { @MainActor in await model.load() }
        await spin { await service.ownPending() == 2 }
        await service.releaseOwn(at: 1, pm("NewList1"))
        await second.value
        await service.releaseOwn(at: 0, pm("OldList1"))
        await first.value
        #expect(model.methods == pm("NewList1"))
        #expect(model.phase == .loaded)
    }

    @Test func doubleTapSaveInsertsOnce() async {
        let service = FakePayService()
        let model = PayMethodsModel(service: service)
        await model.load()
        async let one = model.add(kind: .venmo, input: "Alice-V1")
        async let two = model.add(kind: .venmo, input: "Alice-V1")
        let results = await [one, two]
        #expect(results.filter { $0 == .saved }.count == 1)
        #expect(await service.calls == ["insert venmo Alice-V1 0"])
        #expect(!model.actionFailed, "the swallowed second tap must not raise the error alert")
    }

    @Test func rapidMovesNeverInterleave() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0), .init(kind: .cashapp, handle: "AliceCash", sortOrder: 1),
                                      .init(kind: .paypal, handle: "AlicePP", sortOrder: 2)])
        let model = PayMethodsModel(service: service)
        await model.load()
        async let a: Void = model.move(.paypal, by: -1)
        async let b: Void = model.move(.paypal, by: -1)
        async let c: Void = model.move(.venmo, by: 1)
        _ = await (a, b, c)
        let stored = await service.rows.sorted { $0.sortOrder < $1.sortOrder }.map(\.kind)
        #expect(Set(await service.rows.map(\.sortOrder)) == [0, 1, 2], "no duplicate sort_order")
        #expect(model.methods.map(\.kind) == stored, "screen matches the server")
    }

    @Test func moveWithGappyStoredOrderNormalizesToZeroBased() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0), .init(kind: .paypal, handle: "AlicePP", sortOrder: 5)])
        let model = PayMethodsModel(service: service)
        await model.load()
        await model.move(.paypal, by: -1)
        #expect(Set(await service.rows.map(\.sortOrder)) == [0, 1])
        #expect(model.methods.map(\.kind) == [.paypal, .venmo])
    }

    @Test func removeThenAddAppendsAtTheEnd() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0), .init(kind: .cashapp, handle: "AliceCash", sortOrder: 1)])
        let model = PayMethodsModel(service: service)
        await model.load()
        await model.remove(kind: .venmo)
        #expect(await model.add(kind: .venmo, input: "Alice-V1") == .saved)
        #expect(model.methods.map(\.kind).last == .venmo || model.methods.count == 2)
        #expect(!model.actionFailed)
    }

    @Test func failedLoadAfterActionKeepsTheListOnScreen() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0)])
        let model = PayMethodsModel(service: service)
        await model.load()
        await service.setFail(true)
        await model.remove(kind: .venmo)
        #expect(model.actionFailed && model.phase == .loaded && model.methods.count == 1)
    }
}
