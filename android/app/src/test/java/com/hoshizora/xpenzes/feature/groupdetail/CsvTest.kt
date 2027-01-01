package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpensePayer
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate

/** shared/fixtures/csv.json */
class CsvTest {
    @Test fun cells() = Fixtures.load("csv.json").getValue("csvCell").jsonArray.map { it.jsonObject }.forEach { c ->
        val input = c["input"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        assertEquals("$input", c.getValue("expected").jsonPrimitive.content, Csv.cell(input))
    }

    @Test fun rows() {
        assertEquals("a,1\r\nb,", Csv.make(listOf(listOf("a", "1"), listOf("b", null))))
        assertEquals("+5", Csv.cell("+5"))
        assertEquals("'+cmd", Csv.cell("+cmd"))
    }

    @Test fun groupExport() {
        val alex = GroupMember(1, "alex", "Alex Kim")
        val sam = GroupMember(2, "sam", "Sam, Lee")
        val e = GroupExpense(7, "alex", "=SUM(A1)", BigDecimal(1000), Currency.JPY, "food", null,
            Instant.parse("2026-11-17T23:30:00Z"), BigDecimal("0.0066"))
        val lines = GroupCsv.build(listOf(e), listOf(alex, sam), listOf(ExpenseShare(7, "sam", BigDecimal(500)))).split("\r\n")
        assertEquals("Date,Description,Category,Paid by,Amount,Currency,Rate to USD,Amount (USD),Status,Alex Kim owes,\"Sam, Lee owes\"", lines[0])
        assertEquals("2026-11-17,'=SUM(A1),Food & Drink,Alex Kim,1000,JPY,0.0066,6.60,,,500", lines[1])
        // specs/multiple-payers.md rule 8; someone who left keeps their amount.
        val shared = e.copy(payers = listOf(ExpensePayer("alex", BigDecimal("600")), ExpensePayer("gone", BigDecimal(400))))
        assertTrue(GroupCsv.build(listOf(shared), listOf(alex, sam), emptyList()).contains(",Alex Kim 600 + Former member 400,1000,JPY,"))
        assertTrue(GroupCsv.fileName("Tokyo Trip!", LocalDate.of(2026, 11, 17)) == "xpenzes-tokyo-trip--2026-11-17.csv")
        assertEquals("xpenzes-京都旅行-2026-2026-11-17.csv", GroupCsv.fileName("京都旅行 2026", LocalDate.of(2026, 11, 17)))
    }
}
