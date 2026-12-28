package com.hoshizora.xpenzes.core

import android.app.Application
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.balances.PairDebt
import com.hoshizora.xpenzes.feature.groups.GroupSummary
import com.hoshizora.xpenzes.feature.groups.DeletedGroup
import com.hoshizora.xpenzes.feature.groups.GroupsData
import com.hoshizora.xpenzes.feature.groups.GroupsUiState
import com.hoshizora.xpenzes.feature.groups.GroupsViewModel
import com.hoshizora.xpenzes.feature.home.HomeData
import com.hoshizora.xpenzes.feature.home.HomeUiState
import com.hoshizora.xpenzes.feature.home.HomeViewModel
import com.hoshizora.xpenzes.feature.home.MyExpenseActivity
import com.hoshizora.xpenzes.feature.home.PendingItem
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.math.BigDecimal
import java.time.Instant

/** specs/saved-data.md */
@OptIn(ExperimentalCoroutinesApi::class)
class SavedScreensTest {
    @get:Rule val folder = TemporaryFolder()
    private val dir get() = File(folder.root, "saved")
    private lateinit var screens: SavedScreens

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        screens = SavedScreens(dir, Dispatchers.Unconfined)
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private val debt = PairDebt("g", "alex", "blair", null, BigDecimal("0.10"), BigDecimal("0.1000000000000000000001"),
        mapOf(Currency.JPY to BigDecimal("1200"), Currency.EUR to BigDecimal("-3.20")))
    private val home = HomeData(
        firstName = "Alex", hasGroups = true, debts = listOf(debt),
        activity = MyExpenseActivity(
            paid = listOf(MyExpenseActivity.Paid(BigDecimal("12.30"), Currency.USD)),
            shares = listOf(MyExpenseActivity.Share(BigDecimal("999999999.99"), Currency.TWD, null, "💸 x",
                Instant.parse("2026-12-26T01:02:03.456789Z"), BigDecimal("0.00641234567890123456789"))),
        ),
        names = mapOf("blair" to "Blair"),
        toFinalize = listOf(PendingItem(7, "g", null, "Hotel", BigDecimal("80"), Currency.GBP)),
    )

    private fun save(user: String, data: HomeData = home, ticket: Int = screens.ticket) =
        runBlocking { screens.save("home", user, HomeData.serializer(), data, ticket) }
    private fun read(user: String) = screens.read("home", user, HomeData.serializer())?.data

    @Test fun comesBackExactlyWithMoneyAsText() {
        save("alex")
        assertEquals(home, read("alex"))
        val text = File(dir, "home.json").readText()
        assertTrue(text, text.contains(""""amount":"0.10""""))
        assertTrue(text, text.contains(""""amountUsd":"0.1000000000000000000001""""))
    }

    @Test fun anotherAccountNeverGetsIt() {
        save("alex")
        assertNull(read("blair"))
    }

    @Test fun signOutDeletesItAndStopsALoadThatWasStillRunning() {
        save("alex")
        val before = screens.ticket
        screens.clear()
        assertFalse(dir.exists())
        save("alex", ticket = before)
        assertNull(read("alex"))
        save("blair")
        assertNotNull(read("blair"))
    }

    @Test fun unreadableDataCountsAsNothingSaved() {
        assertNull(read("alex"))
        dir.mkdirs()
        File(dir, "home.json").writeText("""{"user":"alex","savedAt":1,"data":{"debts":[{}]}}""")
        assertNull(read("alex"))
    }

    @Test fun homeOpensWithSavedDataThenShowsTheFresh() {
        save("alex")
        val answer = CompletableDeferred<HomeData>()
        val vm = HomeViewModel("alex", { answer.await() }, screens)
        assertEquals(HomeUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(home, vm.state.value.data)
        assertFalse(vm.state.value.saved!!.failed)
        vm.load("alex")
        assertEquals(home, vm.state.value.data)

        val fresh = home.copy(debts = emptyList())
        answer.complete(fresh)
        assertEquals(fresh, vm.state.value.data)
        assertNull(vm.state.value.saved)
        assertEquals(fresh, read("alex"))
    }

    @Test fun aFailedLoadKeepsTheSavedDataAndSaysSo() {
        save("alex")
        var offline = true
        val vm = HomeViewModel("alex", { if (offline) throw IOException("offline") else home }, screens)
        vm.load("alex")
        assertEquals(HomeUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(home, vm.state.value.data)
        assertTrue(vm.state.value.saved!!.failed)
        assertEquals(home, read("alex"))
        offline = false
        vm.load("alex")
        assertNull(vm.state.value.saved)
    }

    @Test fun nothingSavedLoadsAsBefore() {
        val vm = HomeViewModel("alex", { throw IOException("offline") }, screens)
        assertEquals(HomeUiState.Phase.Loading, vm.state.value.phase)
        vm.load("alex")
        assertTrue(vm.state.value.phase is HomeUiState.Phase.Failed)
    }

    @Test fun switchingAccountsDropsTheData() {
        save("alex")
        val vm = HomeViewModel("alex", { CompletableDeferred<HomeData>().await() }, screens)
        vm.load("blair")
        assertEquals(HomeUiState(), vm.state.value)
    }

    @Test fun groupsOpenWithSavedDataAndKeepKnownArchives() {
        val app = mockk<Application>(relaxed = true)
        val groups = listOf(GroupSummary("g", "Trip", false), GroupSummary("h", "You & Blair", true))
        var data = GroupsData(groups, listOf(debt), setOf("h"))
        GroupsViewModel(app, "alex", { data }, screens).load("alex")

        data = data.copy(debts = emptyList(), archivedIds = null) // the archive list couldn't be read
        val vm = GroupsViewModel(app, "alex", { data }, screens)
        assertEquals(GroupsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(listOf(debt), vm.state.value.debts)
        assertEquals(setOf("h"), vm.state.value.archivedIds)
        assertNotNull(vm.state.value.saved)
        vm.load("alex")
        assertNull(vm.state.value.saved)
        assertEquals(setOf("h"), screens.read("groups", "alex", GroupsData.serializer())!!.data.archivedIds)
    }

    /** deleted-groups.md rule 8 */
    @Test fun deletedGroupsAreKeptWhenUnreadableButNotSaved() {
        val app = mockk<Application>(relaxed = true)
        val gone = listOf(DeletedGroup("g", "Trip", null, 31))
        var data = GroupsData(deleted = gone)
        val vm = GroupsViewModel(app, "alex", { data }, screens)
        vm.load("alex")
        assertEquals(gone, vm.state.value.deleted)
        data = GroupsData(deleted = null) // couldn't be read
        vm.load("alex")
        assertEquals(gone, vm.state.value.deleted)

        val reopened = GroupsViewModel(app, "alex", { data }, screens)
        assertEquals(GroupsUiState.Phase.Loaded, reopened.state.value.phase)
        assertEquals(emptyList<DeletedGroup>(), reopened.state.value.deleted)

        data = GroupsData(deleted = emptyList())
        vm.load("alex")
        assertEquals(emptyList<DeletedGroup>(), vm.state.value.deleted)
    }
}
