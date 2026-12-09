package com.hoshizora.xpenzes.feature.paylinks

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import java.math.BigDecimal
import java.math.RoundingMode

/** specs/pay-links.md rule 1. Fixed list; the order here is only the order a new user is offered the kinds in. */
enum class PayKind(val code: String, val brand: String) {
    Venmo("venmo", "Venmo"),
    CashApp("cashapp", "Cash App"),
    PayPal("paypal", "PayPal");

    /** Rule 3: the editor's field label / placeholder. Built when shown (localization). */
    val fieldHint: String get() = when (this) {
        Venmo -> str(R.string.venmo_username)
        CashApp -> str(R.string.cash_app_cashtag)
        PayPal -> str(R.string.paypal_me_link_name)
    }

    companion object {
        fun of(code: String?): PayKind? = entries.firstOrNull { it.code == code }
    }
}

/** One stored method (a row of `payment_methods`, or of `get_payment_methods`). */
data class PayMethod(val kind: PayKind, val handle: String, val sortOrder: Int)

/** Rule 3: the first failing check, in this order. [key] is the fixture's error key. */
enum class HandleError(val key: String) {
    Empty("empty"), InvalidCharacters("invalid_characters"), TooLong("too_long"), TooShort("too_short"), NeedsLetter("needs_letter");

    fun message(kind: PayKind): String = when (this) {
        Empty -> str(R.string.enter_a_username)
        InvalidCharacters -> if (kind == PayKind.Venmo) str(R.string.use_only_letters_numbers_and) else str(R.string.use_only_letters_and_numbers)
        TooShort -> str(R.string.must_be_at_least_n_characters, PayLinksLogic.minLength(kind))
        TooLong -> str(R.string.can_be_at_most_n_characters, PayLinksLogic.maxLength(kind))
        NeedsLetter -> str(R.string.must_include_at_least_one_letter)
    }
}

sealed interface HandleCheck {
    /** [normalized] is what gets stored: no sigil, typed case kept. */
    data class Valid(val normalized: String) : HandleCheck
    data class Invalid(val error: HandleError) : HandleCheck
}

/** Rule 12 / 13: why a settle link cannot carry the amount. */
enum class AmountNote(val key: String) { UsdOnly("usd_only"), NotSupported("not_supported") }

enum class LinkContext(val key: String) { Settle("settle"), Card("card") }

data class PayLink(val url: String, val amountPrefilled: Boolean, val amountNote: AmountNote?)

object PayLinksLogic {
    const val NOTE_MAX_CODE_POINTS = 100

    fun minLength(kind: PayKind) = if (kind == PayKind.Venmo) 5 else 1
    fun maxLength(kind: PayKind) = if (kind == PayKind.Venmo) 30 else 20

    private fun isAsciiSpace(c: Char) = c.code in 0x09..0x0D || c == ' '
    private fun isAsciiAlnum(c: Char) = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9'
    private fun isAsciiLetter(c: Char) = c in 'A'..'Z' || c in 'a'..'z'

    /** Rule 3, steps 1-2: trim ASCII whitespace, then strip ONE leading `@` (Venmo) or `$` (Cash App). */
    fun normalizeHandle(kind: PayKind, input: String): String {
        val trimmed = input.trim(::isAsciiSpace)
        val sigil = when (kind) { PayKind.Venmo -> '@'; PayKind.CashApp -> '$'; PayKind.PayPal -> null }
        return if (sigil != null && trimmed.startsWith(sigil)) trimmed.substring(1) else trimmed
    }

    /** Rule 3: normalize, then check in the specified order. */
    fun check(kind: PayKind, input: String): HandleCheck {
        val h = normalizeHandle(kind, input)
        val allowed: (Char) -> Boolean = if (kind == PayKind.Venmo) { c -> isAsciiAlnum(c) || c == '_' || c == '-' } else ::isAsciiAlnum
        return when {
            h.isEmpty() -> HandleCheck.Invalid(HandleError.Empty)
            !h.all(allowed) -> HandleCheck.Invalid(HandleError.InvalidCharacters)
            h.length > maxLength(kind) -> HandleCheck.Invalid(HandleError.TooLong)
            h.length < minLength(kind) -> HandleCheck.Invalid(HandleError.TooShort)
            kind == PayKind.CashApp && !h.any(::isAsciiLetter) -> HandleCheck.Invalid(HandleError.NeedsLetter)
            else -> HandleCheck.Valid(h)
        }
    }

    /** Rule 4: also what the copy buttons copy. */
    fun displayHandle(kind: PayKind, handle: String): String = when (kind) {
        PayKind.Venmo -> "@$handle"
        PayKind.CashApp -> "\$" + handle
        PayKind.PayPal -> "paypal.me/$handle"
    }

    /** Rule 11: the currency's decimals, `.`, no grouping, no symbol, HALF_UP. */
    fun formatAmount(amount: BigDecimal, currency: Currency): String = amount.setScale(currency.decimals, RoundingMode.HALF_UP).toPlainString()

    /** Rule 14. Not localized. */
    fun noteText(groupName: String): String {
        val collapsed = StringBuilder()
        var inSpace = false
        for (c in groupName.trim(::isAsciiSpace)) {
            if (isAsciiSpace(c)) { if (!inSpace) collapsed.append(' '); inSpace = true } else { collapsed.append(c); inSpace = false }
        }
        val text = if (collapsed.isEmpty()) "Xpenzes" else "Xpenzes: $collapsed"
        if (text.codePointCount(0, text.length) <= NOTE_MAX_CODE_POINTS) return text
        return text.substring(0, text.offsetByCodePoints(0, NOTE_MAX_CODE_POINTS)) // whole code points: never half a surrogate pair
    }

    private const val UNRESERVED_EXTRA = "-._~"
    private const val HEX = "0123456789ABCDEF"

    /** Rule 15: UTF-8 bytes, RFC 3986 unreserved kept, everything else `%XX` (uppercase). Not URLEncoder, which writes '+'. */
    fun percentEncode(text: String): String {
        val out = StringBuilder()
        for (b in text.toByteArray(Charsets.UTF_8)) {
            val v = b.toInt() and 0xFF
            val c = v.toChar()
            if (v < 0x80 && (isAsciiAlnum(c) || c in UNRESERVED_EXTRA)) out.append(c)
            else out.append('%').append(HEX[v shr 4]).append(HEX[v and 0x0F])
        }
        return out.toString()
    }

    private val PAYPAL_CURRENCIES = setOf(Currency.USD, Currency.EUR, Currency.GBP, Currency.JPY, Currency.TWD)

    /** Rule 12. URLs are built from parts; [handle] is the validated ASCII handle, the note goes through [percentEncode]. */
    fun buildPayLink(kind: PayKind, handle: String, amount: BigDecimal, currency: Currency, groupName: String, context: LinkContext): PayLink {
        val card = context == LinkContext.Card
        return when (kind) {
            PayKind.Venmo -> when {
                card -> PayLink("https://venmo.com/" + handle, false, null)
                currency == Currency.USD -> PayLink(
                    "https://venmo.com/" + handle + "?txn=pay&amount=" + formatAmount(amount, currency) + "&note=" + percentEncode(noteText(groupName)), true, null)
                else -> PayLink("https://venmo.com/" + handle + "?txn=pay&note=" + percentEncode(noteText(groupName)), false, AmountNote.UsdOnly)
            }
            PayKind.CashApp -> PayLink("https://cash.app/\$" + handle, false, if (card) null else AmountNote.NotSupported)
            PayKind.PayPal -> if (!card && currency in PAYPAL_CURRENCIES)
                PayLink("https://paypal.me/" + handle + "/" + formatAmount(amount, currency) + currency.code, true, null)
            else PayLink("https://paypal.me/" + handle, false, null)
        }
    }

    /**
     * Rule 10: the amount in the settle field when it is a valid positive amount no larger than [debt]
     * (strictly `<=`, no one-minor-unit slack), else the full debt.
     */
    fun settleAmount(typed: String, debt: BigDecimal, currency: Currency): BigDecimal {
        val parsed = Money.parseInput(typed) ?: return debt
        val amount = Money.round(parsed, currency)
        return if (amount.signum() > 0 && amount <= debt) amount else debt
    }

    /** Rule 10: only the debtor sees the section. */
    fun showsPaySection(debtorId: String, me: String?): Boolean = me != null && debtorId == me

    /** Rule 7 / card: not for yourself, not for the "Deleted user" member. */
    fun showsCardButton(memberId: String, memberName: String, me: String?): Boolean = memberId != me && memberName != "Deleted user"

    /** Rule 13: the line under a button that cannot carry the amount. [amountText] is `Money.format`. */
    fun amountNoteText(note: AmountNote, amountText: String): String = when (note) {
        AmountNote.UsdOnly -> str(R.string.venmo_only_takes_usd_enter_n_yourself, amountText)
        AmountNote.NotSupported -> str(R.string.cash_app_cant_take_an_amount_from_a_link_enter_n_yourself, amountText)
    }

    /** Rule 5: the order others see. */
    fun sorted(methods: List<PayMethod>): List<PayMethod> = methods.sortedWith(compareBy({ it.sortOrder }, { it.kind.code }))

    /** Rule 5: after a swap the rows get 0..n-1; only rows whose value changed are written. */
    fun reorderWrites(before: List<PayMethod>, after: List<PayMethod>): List<PayMethod> =
        after.mapIndexedNotNull { i, m -> if (before.firstOrNull { it.kind == m.kind }?.sortOrder != i) m.copy(sortOrder = i) else null }
}
