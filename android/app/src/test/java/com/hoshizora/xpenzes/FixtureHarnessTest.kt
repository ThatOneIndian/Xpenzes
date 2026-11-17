package com.hoshizora.xpenzes

import com.hoshizora.xpenzes.core.URL_SCHEME
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FixtureHarnessTest {
    private val expectedFiles = listOf(
        "balances.json", "categories.json", "csv.json", "currency.json",
        "invite.json", "receipt.json", "splitMath.json",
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
        assertEquals("com.hoshizora.xpenzes", BuildConfig.APPLICATION_ID)
        assertTrue(BuildConfig.VERSION_CODE > 3)
    }
}
