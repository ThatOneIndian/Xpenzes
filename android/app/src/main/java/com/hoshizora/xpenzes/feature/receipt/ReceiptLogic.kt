package com.hoshizora.xpenzes.feature.receipt

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import java.util.UUID

/** Receipt parsing and splitting (legacy utils/receiptScanner.ts, shared/fixtures/receipt.json). */
data class ReceiptItem(val id: String = UUID.randomUUID().toString(), val name: String, val price: BigDecimal, val assigned: List<String> = emptyList())

data class ScannedReceipt(val merchant: String, val items: List<ReceiptItem>, val tax: BigDecimal, val tip: BigDecimal, val total: BigDecimal, val currency: Currency)

/** Box in image pixels, top-left origin; null when unknown. Geometry, not money. */
data class OcrLine(val text: String, val left: Double?, val top: Double?, val height: Double?)

object ReceiptLogic {
    private fun re(p: String, ci: Boolean = true) = if (ci) Regex(p, RegexOption.IGNORE_CASE) else Regex(p)

    private val TOTAL = re("""\b(total|grand\s*total|amount\s*due|balance\s*due|total\s*due|amt\s*due|order\s*total)\b""")
    private val SUBTOTAL = re("""\b(sub\s*total|subtotal|sub-total|net\s*amount|food\s*total|item\s*total)\b""")
    private val TAX = re("""\b(sales\s*tax|state\s*tax|city\s*tax|local\s*tax|tax|vat|gst|hst|pst)\b""")
    private val TIP = re("""\b(tip|gratuity|service\s*charge|auto\s*grat|srv\s*chg)\b""")
    private val IGNORE = re("""\b(visa|mastercard|amex|discover|debit|credit|cash|change|tender|tendered|card\s*#|auth\s*code|approval|aid\s*:|tvr\s*:|thank\s*you|welcome|customer\s*copy|merchant\s*copy|server\s*:|table\s*:|guests?\s*:|check\s*#|order\s*#|receipt\s*#|trans\s*#|terminal|tel\s*:|phone|www\.|http|cashier|register|points|balance|savings|you\s*saved|discount\s*total)\b""")
    private val DECIMAL_PRICE_END = re("""^(.*?)\s+[$€£¥]?\s*(\d{1,5}(?:,\d{3})*\.\d{2})\s*[A-Z%]?$""")
    private val JPY_PRICE_END = re("""^(.*?)\s+[¥$]?\s*(\d{2,6}(?:,\d{3})*|\d{1,3},\d{3})\s*[A-Z*]?$""")
    private val QTY = re("""^(\d{1,2})\s*[xX@]?\s+(.+)$""")

    /** NT$/NTD/TWD/新台幣 -> TWD, ¥/JPY/円 -> JPY, € -> EUR, £ -> GBP, else USD. */
    fun detectCurrency(text: String): Currency = when {
        re("""NT\$|\bNTD\b|\bTWD\b|新[台臺]幣""", false).containsMatchIn(text) -> Currency.TWD
        re("""¥|\bJPY\b|円""", false).containsMatchIn(text) -> Currency.JPY
        re("""€|\bEUR\b""", false).containsMatchIn(text) -> Currency.EUR
        re("""£|\bGBP\b""", false).containsMatchIn(text) -> Currency.GBP
        else -> Currency.USD
    }

    /** Spec rule 2: re-run OCR in Japanese when the text has ¥, 円 or kana. */
    fun looksJapanese(text: String) = re("""[¥円぀-ヿ]""", false).containsMatchIn(text)

    private fun priceValue(raw: String, jpy: Boolean): BigDecimal {
        val v = raw.filterNot { it in "$€£¥," || it.isWhitespace() }.toBigDecimalOrNull() ?: return BigDecimal.ZERO
        if (v.signum() < 0) return BigDecimal.ZERO
        return if (jpy) v.setScale(0, RoundingMode.HALF_UP) else v
    }

    fun parse(rawText: String): ScannedReceipt {
        val currency = detectCurrency(rawText)
        // Whole-unit currencies (JPY, TWD) also accept prices without decimals.
        val jpy = currency.decimals == 0
        // "NT$250" -> "$250", so the price patterns read Taiwan prices.
        val lines = rawText.split(Regex("\r?\n")).map { it.replace(Regex("\t+"), "   ").replace("NT$", "$").trim() }.filter { it.isNotEmpty() }

        var merchant = ""
        for (line in lines.take(6)) {
            val c = line.replace(Regex("[*#=_~-]+"), "").trim()
            if (c.length in 3..40 && !re("""^\d+$""").containsMatchIn(c) &&
                !re("""\d{1,2}[/\-]\d{1,2}[/\-]\d{2,4}""").containsMatchIn(c) &&
                !re("""\d{3}[\-.\s]\d{3}[\-.\s]\d{4}""").containsMatchIn(c) &&
                !re("""\b(st|ave|rd|blvd|dr|ln|way|suite|ste|fl|floor|tel|phone|receipt|welcome)\b""").containsMatchIn(c) &&
                !DECIMAL_PRICE_END.containsMatchIn(c)) { merchant = c; break }
        }

        val items = mutableListOf<ReceiptItem>()
        var tax = BigDecimal.ZERO; var tip = BigDecimal.ZERO; var total = BigDecimal.ZERO; var subtotal = BigDecimal.ZERO
        val limit = BigDecimal(if (jpy) 500_000 else 10_000)
        for (line in lines) {
            val m = DECIMAL_PRICE_END.find(line) ?: (if (jpy) JPY_PRICE_END.find(line) else null) ?: continue
            var label = m.groupValues[1].trim()
            val price = priceValue(m.groupValues[2], jpy)
            if (price.signum() <= 0 || price > limit) continue
            var quantity = 1
            QTY.find(label)?.let { q ->
                if (!re("""^\d{3,}$""").containsMatchIn(q.groupValues[2])) { quantity = q.groupValues[1].toIntOrNull() ?: 1; label = q.groupValues[2].trim() }
            }
            label = label.replace(Regex("""[.\-_]{2,}\s*$"""), "").trim()
            label = label.replace(Regex("""\s*@\s*[$€£¥]?\d+(\.\d{2})?$"""), "").trim()
            if (label.length < 2) continue
            when {
                SUBTOTAL.containsMatchIn(label) -> { subtotal = price; continue }
                TAX.containsMatchIn(label) -> { tax = Money.round(tax + price, currency); continue }
                TIP.containsMatchIn(label) -> {
                    if (re("""\b(15|18|20|22|25)\s*%|\bsuggested\b""").containsMatchIn(line)) continue
                    tip = Money.round(tip + price, currency); continue
                }
                TOTAL.containsMatchIn(label) -> { if (price >= total) total = price; continue }
                IGNORE.containsMatchIn(label) -> continue
                re("""^\d+[\-/\s:]\d+""").containsMatchIn(label) || re("""^[\d\s#*\-]+$""").containsMatchIn(label) -> continue
            }
            items += ReceiptItem(name = if (quantity > 1) "${quantity}x $label" else label, price = price)
        }
        val itemsSum = items.fold(BigDecimal.ZERO) { a, i -> a + i.price }
        if (tax.signum() == 0 && total > itemsSum + tip && subtotal.signum() > 0 && (subtotal - itemsSum).abs() < BigDecimal("0.05")) {
            val inferred = total - subtotal - tip
            if (inferred.signum() > 0 && inferred < subtotal * BigDecimal("0.25")) tax = Money.round(inferred, currency)
        }
        if (total.signum() <= 0) total = Money.round(itemsSum + tax + tip, currency)
        return ScannedReceipt(merchant, items, tax, tip, total, currency)
    }

    /** Rows by vertical center within 0.6 x median height, left to right, three-space joins; boxless lines last. */
    fun rows(lines: List<OcrLine>): String {
        data class Placed(val text: String, val left: Double, val centerY: Double, val height: Double)
        val placed = lines.mapNotNull { l ->
            val t = l.text.trim()
            if (t.isEmpty() || l.left == null || l.top == null || l.height == null || l.height <= 0) null
            else Placed(t, l.left, l.top + l.height / 2, l.height)
        }
        val unplaced = lines.filter { it.text.isNotBlank() && (it.height == null || it.height <= 0 || it.left == null || it.top == null) }.map { it.text.trim() }
        if (placed.isEmpty()) return unplaced.joinToString("\n")
        val heights = placed.map { it.height }.sorted()
        val tolerance = heights[heights.size / 2] * 0.6
        data class Row(var centerY: Double, val parts: MutableList<Pair<String, Double>>)
        val rows = mutableListOf<Row>()
        placed.sortedBy { it.centerY }.forEach { line ->
            val row = rows.firstOrNull { kotlin.math.abs(it.centerY - line.centerY) <= tolerance }
            if (row != null) {
                row.centerY = (row.centerY * row.parts.size + line.centerY) / (row.parts.size + 1)
                row.parts += line.text to line.left
            } else rows += Row(line.centerY, mutableListOf(line.text to line.left))
        }
        return (rows.sortedBy { it.centerY }.map { r -> r.parts.sortedBy { it.second }.joinToString("   ") { it.first } } + unplaced).joinToString("\n")
    }

    enum class ExtraDistribution { PROPORTIONAL, EQUAL }
    data class Split(val shares: List<Pair<String, BigDecimal>>, val subtotal: BigDecimal, val totalCalculated: BigDecimal) {
        val byId: Map<String, BigDecimal> get() = shares.toMap()
    }

    /**
     * Shared items equal among assignees; tax + tip proportional to item spend (or equal); leftover
     * units to the largest remainders (ties: [turnOrder], else first assigned) so shares sum to the rounded total.
     */
    fun split(items: List<ReceiptItem>, tax: BigDecimal, tip: BigDecimal, distribution: ExtraDistribution, currency: Currency,
              turnOrder: List<String> = emptyList()): Split {
        val mc = MathContext.DECIMAL128
        val order = mutableListOf<String>()
        val itemTotals = mutableMapOf<String, BigDecimal>()
        items.filter { it.assigned.isNotEmpty() }.forEach { item ->
            val share = item.price.divide(BigDecimal(item.assigned.size), mc)
            item.assigned.forEach { id ->
                if (id !in itemTotals) order += id
                itemTotals[id] = (itemTotals[id] ?: BigDecimal.ZERO) + share
            }
        }
        if (order.isEmpty()) return Split(emptyList(), BigDecimal.ZERO, BigDecimal.ZERO)
        val factor = ExpenseMath.factor(currency)
        val itemsSubtotal = order.fold(BigDecimal.ZERO) { a, id -> a + itemTotals.getValue(id) }
        val extra = tax + tip
        val target = ((itemsSubtotal + extra) * factor).setScale(0, RoundingMode.HALF_UP)
        val units = mutableListOf<BigDecimal>()
        val fractions = mutableListOf<BigDecimal>()
        order.forEach { id ->
            val mine = itemTotals.getValue(id)
            val extraShare = when {
                extra.signum() <= 0 -> BigDecimal.ZERO
                distribution == ExtraDistribution.PROPORTIONAL && itemsSubtotal.signum() > 0 -> mine.divide(itemsSubtotal, mc) * extra
                else -> extra.divide(BigDecimal(order.size), mc)
            }
            val raw = (mine + extraShare) * factor
            val floored = raw.setScale(0, RoundingMode.FLOOR)
            units += floored; fractions += raw - floored
        }
        var remainder = target - units.fold(BigDecimal.ZERO) { a, u -> a + u }
        order.indices.sortedWith(compareByDescending<Int> { fractions[it] }.thenBy { turnOrder.indexOf(order[it]) }).forEach { i ->
            if (remainder.signum() > 0) { units[i] = units[i] + BigDecimal.ONE; remainder -= BigDecimal.ONE }
        }
        val shares = order.mapIndexed { i, id -> id to units[i].divide(factor) }
        return Split(shares, Money.round(itemsSubtotal, currency), shares.fold(BigDecimal.ZERO) { a, s -> a + s.second })
    }
}
