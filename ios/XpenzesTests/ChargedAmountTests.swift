import Foundation
import Testing
@testable import Xpenzes

/// specs/add-expense.md rule 6: "Charged to card".
@MainActor
@Suite("Charged to card")
struct ChargedAmountTests {
    /// Today: 1 JPY = 0.0062 USD, 1 EUR = 1.10 USD.
    var today: RatesToUSD {
        var r = RatesToUSD.fallback
        r.set(Decimal(string: "0.0062")!, for: .jpy)
        r.set(Decimal(string: "1.1")!, for: .eur)
        return r
    }

    func model(_ amount: String, _ currency: Currency) -> AddExpenseModel {
        let m = AddExpenseModel(groupID: UUID(), expenseID: nil)
        m.currency = currency
        m.amountText = amount
        return m
    }

    @Test func hiddenForHomeCurrency() {
        #expect(!model("10", .usd).showsCharged(home: .usd))
        #expect(model("10", .jpy).showsCharged(home: .usd))
        #expect(!model("1000", .jpy).showsCharged(home: .jpy))
    }

    @Test func hiddenForUSDWhateverTheHomeCurrency() {
        // A USD expense's rate must be exactly 1, so a typed charged amount could only fail.
        for home in [Currency.eur, .gbp, .jpy] { #expect(!model("10", .usd).showsCharged(home: home)) }
        #expect(model("10", .eur).showsCharged(home: .gbp))
    }

    @Test func prefillFollowsAmountAtTodaysRate() throws {
        let m = model("10000", .jpy)
        #expect(m.chargedDisplay(home: .usd, today: today) == "62.00")
        m.amountText = "5000"
        #expect(m.chargedDisplay(home: .usd, today: today) == "31.00")
        // Untouched: the saved rate is today's rate, exactly.
        #expect(try m.rateForSave(home: .usd, today: today).get() == Decimal(string: "0.0062")!)
    }

    @Test func typedChargedAmountSetsTheRate() throws {
        let m = model("10000", .jpy)
        m.setCharged("64.10")
        #expect(m.chargedDisplay(home: .usd, today: today) == "64.10")
        m.amountText = "10000" // stays as typed when the amount is re-entered
        #expect(try m.rateForSave(home: .usd, today: today).get() == Decimal(string: "0.00641")!)
    }

    /// receipt-scan.md rule 8.
    @Test func aScanClearsTheChargedAmount() throws {
        let m = model("10000", .jpy)
        m.setCharged("64.10")
        m.apply(ReceiptScanResult(merchant: "Cafe", currency: .jpy, total: 3162, shares: [UUID().uuidString: 3162], photoJPEG: nil))
        #expect(!m.chargedEdited)
        #expect(try m.rateForSave(home: .usd, today: today).get() == Decimal(string: "0.0062")!)
    }

    /// A second tap after saving does nothing, not even validate.
    @Test func savesOnlyOnce() async {
        let m = model("", .usd)
        m.savedWithNotice = true
        await m.save(today: today, home: .usd)
        #expect(m.alert == nil)
    }

    @Test func taxIsPartOfWhatTheCardWasCharged() throws {
        let m = model("10000", .jpy)
        m.taxEnabled = true
        m.taxText = "10" // total ¥11,000
        m.setCharged("70.40")
        #expect(try m.rateForSave(home: .usd, today: today).get() == Decimal(string: "0.0064")!)
    }

    @Test func homeCurrencyOtherThanUSD() throws {
        // Home EUR, a ¥10,000 expense charged as €58: rate = 58 × 1.10 / 10000 USD per yen.
        let m = model("10000", .jpy)
        m.setCharged("58")
        #expect(try m.rateForSave(home: .eur, today: today).get() == Decimal(string: "0.00638")!)
    }

    @Test func clearingTheFieldGoesBackToTheAutomaticValue() {
        let m = model("10000", .jpy)
        m.setCharged("64.10")
        m.setCharged("")
        #expect(!m.chargedEdited)
        #expect(m.chargedDisplay(home: .usd, today: today) == "62.00")
    }

    @Test func changingCurrencyClearsATypedAmount() {
        let m = model("100", .eur)
        m.setCharged("120")
        m.currency = .gbp
        #expect(!m.chargedEdited)
    }

    @Test(arguments: ["0", "-5", "abc", "6410"]) // 6410 = typed ¥ as $ by mistake
    func implausibleChargedAmountsAreRejected(charged: String) {
        let m = model("10000", .jpy)
        m.setCharged(charged)
        guard case .failure(let alert) = m.rateForSave(home: .usd, today: today) else {
            Issue.record("expected \(charged) to be rejected")
            return
        }
        #expect(alert.message == "That conversion looks off. Check the charged amount.")
    }

    @Test func plausibilityBandsMatchTheDatabase() {
        #expect(ChargedAmount.isPlausible(rateToUSD: 1, for: .usd))
        #expect(!ChargedAmount.isPlausible(rateToUSD: Decimal(string: "1.01")!, for: .usd))
        #expect(!ChargedAmount.isPlausible(rateToUSD: 1, for: .jpy))           // the old bug
        #expect(!ChargedAmount.isPlausible(rateToUSD: 155, for: .jpy))         // inverted
        #expect(ChargedAmount.isPlausible(rateToUSD: Decimal(string: "0.0064")!, for: .jpy))
        #expect(ChargedAmount.isPlausible(rateToUSD: Decimal(string: "1.08")!, for: .eur))
        #expect(ChargedAmount.isPlausible(rateToUSD: Decimal(string: "1.27")!, for: .gbp))
    }
}
