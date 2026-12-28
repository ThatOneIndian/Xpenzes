package com.hoshizora.xpenzes.feature.receipt

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/receipt.json */
class ReceiptFixtureTest {
    private val file = Fixtures.load("receipt.json")
    private fun cases(k: String) = file.getValue(k).jsonArray.map { it.jsonObject }
    private fun eq(msg: String, expected: String, actual: BigDecimal) = assertEquals(msg, 0, BigDecimal(expected).compareTo(actual))

    @Test fun parseReceiptText() = (cases("parseReceiptText") + cases("parseJapaneseReceiptText")).forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val e = c.getValue("expected").jsonObject
        val r = ReceiptLogic.parse(c.getValue("text").jsonPrimitive.content)
        assertEquals("$name merchant", e.getValue("merchant").jsonPrimitive.content, r.merchant)
        val items = e.getValue("items").jsonArray.map { it.jsonArray }
        assertEquals("$name names", items.map { it[0].jsonPrimitive.content }, r.items.map { it.name })
        items.zip(r.items).forEach { (x, i) -> eq("$name price", x[1].jsonPrimitive.content, i.price) }
        eq("$name tax", e.getValue("tax").jsonPrimitive.content, r.tax)
        eq("$name tip", e.getValue("tip").jsonPrimitive.content, r.tip)
        eq("$name total", e.getValue("total").jsonPrimitive.content, r.total)
        assertEquals("$name currency", e.getValue("currency").jsonPrimitive.content, r.currency.code)
    }

    @Test fun calculateMemberSplits() = cases("calculateMemberSplits").forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val items = c.getValue("items").jsonArray.map { it.jsonArray }.map { x ->
            ReceiptItem(name = x[0].jsonPrimitive.content, price = BigDecimal(x[1].jsonPrimitive.content), assigned = x[2].jsonArray.map { it.jsonPrimitive.content })
        }
        val split = ReceiptLogic.split(items, BigDecimal(c.getValue("tax").jsonPrimitive.content), BigDecimal(c.getValue("tip").jsonPrimitive.content),
            ReceiptLogic.ExtraDistribution.valueOf(c.getValue("taxDistribution").jsonPrimitive.content.uppercase()),
            if (c.getValue("decimalPlaces").jsonPrimitive.content == "0") Currency.JPY else Currency.USD)
        val e = c.getValue("expected").jsonObject
        val expected = e.getValue("memberShares").jsonObject.mapValues { BigDecimal(it.value.jsonPrimitive.content) }
        assertEquals("$name ids", expected.keys, split.byId.keys)
        expected.forEach { (id, v) -> eq("$name $id", v.toPlainString(), split.byId.getValue(id)) }
        e["subtotal"]?.let { eq("$name subtotal", it.jsonPrimitive.content, split.subtotal) }
        e["totalCalculated"]?.let { eq("$name total", it.jsonPrimitive.content, split.totalCalculated) }
    }

    @Test fun rowsFromOcrLines() = cases("rowsFromOcrLines").forEach { c ->
        val lines = c.getValue("lines").jsonArray.map { it.jsonArray }.map { l ->
            fun n(i: Int) = l[i].takeIf { it != JsonNull }?.jsonPrimitive?.doubleOrNull
            OcrLine(l[0].jsonPrimitive.content, n(1), n(2), n(3))
        }
        assertEquals(c.getValue("name").jsonPrimitive.content, c.getValue("expected").jsonPrimitive.content, ReceiptLogic.rows(lines))
    }

    @Test fun japaneseDetection() {
        assertTrue(ReceiptLogic.looksJapanese("ラーメン 1200"))
        assertTrue(ReceiptLogic.looksJapanese("Total ¥1,200"))
        assertFalse(ReceiptLogic.looksJapanese("Burger 10.00"))
    }
}
