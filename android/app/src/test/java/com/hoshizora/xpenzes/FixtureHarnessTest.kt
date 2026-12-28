package com.hoshizora.xpenzes

import com.hoshizora.xpenzes.core.URL_SCHEME
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FixtureHarnessTest {
    private val expectedFiles = listOf(
        "amountMath.json", "balances.json", "categories.json", "chatPhoto.json", "csv.json", "currency.json", "customSplit.json", "duplicateExpense.json", "extraUnits.json", "groupStats.json", "groupSummary.json",
        "invite.json", "leaveGroup.json", "mentions.json", "payLinks.json", "payers.json", "pendingExpense.json", "receipt.json", "splitMath.json",
    )

    @Test
    fun everyFixtureFileIsFound() {
        assertEquals(expectedFiles, Fixtures.fileNames)
    }

    @Test
    fun everyFixtureParsesAndHasCases() {
        for (fileName in expectedFiles) {
            val caseLists = Fixtures.load(fileName).values.filterIsInstance<JsonArray>()
            assertTrue("$fileName has no case lists", caseLists.isNotEmpty())
            assertTrue("$fileName has an empty case list", caseLists.all { it.isNotEmpty() })
        }
    }

    @Test
    fun inviteFixtureUsesTheAppUrlScheme() {
        val scheme = Fixtures.load("invite.json").getValue("scheme").jsonPrimitive.content
        assertEquals(URL_SCHEME, scheme)
    }

    @Test
    fun identityMatchesTheShippedApp() {
        // Debug builds add ".dev" so they install beside the store app; release must be exact.
        val expected = if (BuildConfig.BUILD_TYPE == "release") "com.hoshizora.xpenzes" else "com.hoshizora.xpenzes.dev"
        assertEquals(expected, BuildConfig.APPLICATION_ID)
        assertTrue(BuildConfig.VERSION_CODE > 3)
    }
}
