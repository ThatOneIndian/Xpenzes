package com.hoshizora.xpenzes.feature.paylinks

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

private class FakeApi(initial: List<PayMethod> = emptyList()) : PayMethodsApi {
    var server = initial.toMutableList()
    var others = mapOf<String, List<PayMethod>>()
    var loadError: Throwable? = null
    var writeError: Throwable? = null
    /** Fail only sort_order writes for this kind. */
    var failOrderFor: PayKind? = null
    var loads = 0
    val inserts = mutableListOf<Triple<PayKind, String, Int>>()
    val handleUpdates = mutableListOf<Pair<PayKind, String>>()
    val orderWrites = mutableListOf<Pair<PayKind, Int>>()
    val deletes = mutableListOf<PayKind>()
    val targets = mutableListOf<String>()
    var gate: CompletableDeferred<Unit>? = null

    override suspend fun loadMine(): List<PayMethod> { loads++; loadError?.let { throw it }; return PayLinksLogic.sorted(server) }
    override suspend fun insert(kind: PayKind, handle: String, sortOrder: Int) {
        gate?.await(); writeError?.let { throw it }
        if (server.any { it.kind == kind }) error("23505 duplicate key")
        inserts += Triple(kind, handle, sortOrder); server += PayMethod(kind, handle, sortOrder)
    }
    override suspend fun updateHandle(kind: PayKind, handle: String) {
        writeError?.let { throw it }
        handleUpdates += kind to handle; server = server.map { if (it.kind == kind) it.copy(handle = handle) else it }.toMutableList()
    }
    override suspend fun updateSortOrder(kind: PayKind, sortOrder: Int) {
        gate?.await()
        if (failOrderFor == kind) throw IllegalStateException("boom")
        orderWrites += kind to sortOrder; server = server.map { if (it.kind == kind) it.copy(sortOrder = sortOrder) else it }.toMutableList()
    }
    override suspend fun delete(kind: PayKind) { writeError?.let { throw it }; deletes += kind; server.removeAll { it.kind == kind } }
    override suspend fun loadFor(target: String): List<PayMethod> {
        targets += target; loadError?.let { throw it }; return others[target].orEmpty()
    }
}

private fun m(kind: PayKind, order: Int, handle: String = "h${kind.code}1") = PayMethod(kind, handle, order)

@OptIn(ExperimentalCoroutinesApi::class)
class PayMethodsViewModelTest {
    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private val three get() = listOf(m(PayKind.Venmo, 0, "Alice-V1"), m(PayKind.CashApp, 1, "AliceCash"), m(PayKind.PayPal, 2, "AlicePP"))

    @Test fun loadsEmptyAndErrorStatesAndRetry() {
        val api = FakeApi().apply { loadError = RuntimeException("offline") }
        val vm = PayMethodsViewModel(api)
        assertEquals(PayMethodsUiState.Phase.Error, vm.state.value.phase)
        api.loadError = null
        vm.load()
        assertEquals(PayMethodsUiState.Phase.Loaded, vm.state.value.phase)
        assertTrue(vm.state.value.methods.isEmpty())
        assertTrue(vm.state.value.canAdd)
    }

    @Test fun addAppendsWithSortOrderEqualToCountAndNormalizesTheHandle() {
        val api = FakeApi(listOf(m(PayKind.Venmo, 0)))
        val vm = PayMethodsViewModel(api)
        vm.openAdd()
        assertEquals("first free kind preselected", PayKind.CashApp, vm.state.value.editor?.kind)
        assertEquals(listOf(PayKind.CashApp, PayKind.PayPal), vm.state.value.editor?.availableKinds)
        vm.setHandle("  \$AliceCash ")
        vm.save()
        assertEquals(listOf(Triple(PayKind.CashApp, "AliceCash", 1)), api.inserts)
        assertNull(vm.state.value.editor)
        assertEquals(listOf(PayKind.Venmo, PayKind.CashApp), vm.state.value.methods.map { it.kind })
    }

    @Test fun addAfterRemoveWithGapAppendsAfterTheHighestSortOrder() {
        // acceptance step 3: Venmo 0, PayPal 1, Cash App 2 -> PayPal removed -> Venmo 0, Cash App 2.
        val api = FakeApi(listOf(m(PayKind.Venmo, 0), m(PayKind.CashApp, 2)))
        val vm = PayMethodsViewModel(api)
        vm.openAdd(); vm.setHandle("AlicePP"); vm.save()
        assertEquals(listOf(Triple(PayKind.PayPal, "AlicePP", 3)), api.inserts)
        assertEquals(listOf(PayKind.Venmo, PayKind.CashApp, PayKind.PayPal), vm.state.value.methods.map { it.kind })
        assertEquals(0, nextSortOrder(emptyList()))
    }

    @Test fun editorKindsExcludeUsedOnesAndEditingFixesTheKind() {
        val vm = PayMethodsViewModel(FakeApi(listOf(m(PayKind.Venmo, 0), m(PayKind.PayPal, 1))))
        vm.openAdd()
        assertEquals(listOf(PayKind.CashApp), vm.state.value.editor?.availableKinds)
        vm.selectKind(PayKind.Venmo) // not available: ignored
        assertEquals(PayKind.CashApp, vm.state.value.editor?.kind)
        vm.cancelEditor()
        vm.openEdit(PayKind.PayPal)
        val e = vm.state.value.editor!!
        assertEquals(PayKind.PayPal, e.editing)
        assertEquals("h" + "paypal1", e.handle)
        vm.selectKind(PayKind.Venmo)
        assertEquals("kind is fixed when editing", PayKind.PayPal, vm.state.value.editor?.kind)
    }

    @Test fun addIsHiddenOnceAllThreeKindsExistAndOpenAddDoesNothing() {
        val vm = PayMethodsViewModel(FakeApi(three))
        assertFalse(vm.state.value.canAdd)
        vm.openAdd()
        assertNull(vm.state.value.editor)
    }

    @Test fun invalidHandleShowsTheErrorSavesNothingAndClearsOnTyping() {
        val api = FakeApi()
        val vm = PayMethodsViewModel(api)
        vm.openAdd(); vm.setHandle("abcd"); vm.save()
        assertEquals(HandleError.TooShort, vm.state.value.editor?.error)
        vm.setHandle("abcde")
        assertNull("error clears when the text changes", vm.state.value.editor?.error)
        vm.selectKind(PayKind.CashApp); vm.setHandle("12345"); vm.save()
        assertEquals(HandleError.NeedsLetter, vm.state.value.editor?.error)
        vm.selectKind(PayKind.PayPal); vm.setHandle("alice-pp"); vm.save()
        assertEquals(HandleError.InvalidCharacters, vm.state.value.editor?.error)
        vm.setHandle(""); vm.save()
        assertEquals(HandleError.Empty, vm.state.value.editor?.error)
        assertTrue("nothing saved", api.inserts.isEmpty())
    }

    @Test fun editUpdatesOnlyTheHandle() {
        val api = FakeApi(three)
        val vm = PayMethodsViewModel(api)
        vm.openEdit(PayKind.Venmo); vm.setHandle("@NewName9"); vm.save()
        assertEquals(listOf(PayKind.Venmo to "NewName9"), api.handleUpdates)
        assertTrue(api.inserts.isEmpty())
        assertEquals("NewName9", vm.state.value.methods.first { it.kind == PayKind.Venmo }.handle)
    }

    @Test fun duplicateKindOnAnotherDeviceShowsTheGenericAlertAndReloads() {
        val api = FakeApi()
        val vm = PayMethodsViewModel(api)
        vm.openAdd(); vm.setHandle("alice1")
        api.server += m(PayKind.Venmo, 0, "other") // added on another device meanwhile
        vm.save()
        assertEquals("Something went wrong. Please try again.", vm.state.value.failure)
        assertNull(vm.state.value.editor)
        assertEquals("reloaded", "other", vm.state.value.methods.single().handle)
        vm.dismissFailure()
        assertNull(vm.state.value.failure)
    }

    @Test fun removeNeedsConfirmAndReloads() {
        val api = FakeApi(three)
        val vm = PayMethodsViewModel(api)
        vm.askDelete(PayKind.CashApp)
        assertEquals(PayKind.CashApp, vm.state.value.confirmDelete)
        vm.cancelDelete()
        assertTrue(api.deletes.isEmpty())
        vm.askDelete(PayKind.CashApp); vm.confirmDelete()
        assertEquals(listOf(PayKind.CashApp), api.deletes)
        assertEquals(listOf(PayKind.Venmo, PayKind.PayPal), vm.state.value.methods.map { it.kind })
        assertNull(vm.state.value.confirmDelete)
    }

    @Test fun removeFailureShowsTheGenericAlert() {
        val api = FakeApi(three)
        val vm = PayMethodsViewModel(api)
        api.writeError = RuntimeException("x")
        vm.askDelete(PayKind.Venmo); vm.confirmDelete()
        assertNotNull(vm.state.value.failure)
        assertEquals(3, vm.state.value.methods.size)
    }

    @Test fun moveSwapsWithTheNeighbourAndWritesOnlyChangedRows() {
        val api = FakeApi(three)
        val vm = PayMethodsViewModel(api)
        vm.move(PayKind.PayPal, up = true) // Venmo, PayPal, CashApp
        assertEquals(listOf(PayKind.Venmo, PayKind.PayPal, PayKind.CashApp), vm.state.value.methods.map { it.kind })
        assertEquals("Venmo (0) is untouched", listOf(PayKind.PayPal to 1, PayKind.CashApp to 2), api.orderWrites)
        assertEquals(listOf(0, 1, 2), vm.state.value.methods.map { it.sortOrder })
    }

    @Test fun moveAtTheEndsDoesNothing() {
        val api = FakeApi(three)
        val vm = PayMethodsViewModel(api)
        vm.move(PayKind.Venmo, up = true); vm.move(PayKind.PayPal, up = false)
        assertTrue(api.orderWrites.isEmpty())
        assertEquals(three.map { it.kind }, vm.state.value.methods.map { it.kind })
    }

    @Test fun moveRepairsGapsByWritingEveryRowWhoseValueDiffers() {
        val api = FakeApi(listOf(m(PayKind.Venmo, 0), m(PayKind.CashApp, 0), m(PayKind.PayPal, 5))) // sorted: CashApp, Venmo, PayPal
        val vm = PayMethodsViewModel(api)
        vm.move(PayKind.Venmo, up = true) // Venmo, CashApp, PayPal -> 0,1,2
        assertEquals(setOf(PayKind.CashApp to 1, PayKind.PayPal to 2), api.orderWrites.toSet())
    }

    @Test fun optimisticMoveIsVisibleBeforeTheWriteFinishesAndRevertedOnFailure() {
        val api = FakeApi(three).apply { gate = CompletableDeferred() }
        val vm = PayMethodsViewModel(api)
        vm.move(PayKind.CashApp, up = true) // optimistic: CashApp, Venmo, PayPal
        assertEquals("shown before any write completed", listOf(PayKind.CashApp, PayKind.Venmo, PayKind.PayPal), vm.state.value.methods.map { it.kind })
        assertTrue(api.orderWrites.isEmpty())
        api.failOrderFor = PayKind.Venmo // the second write fails
        api.gate!!.complete(Unit)
        // CashApp (1->0) was written, then Venmo failed: reverted to the old list, then reloaded from the server.
        assertEquals(listOf(PayKind.Venmo, PayKind.CashApp, PayKind.PayPal).toSet(), vm.state.value.methods.map { it.kind }.toSet())
        assertEquals("Something went wrong. Please try again.", vm.state.value.failure)
    }

    @Test fun failedMoveRestoresTheOldListExactly() {
        val api = FakeApi(three).apply { failOrderFor = PayKind.CashApp }
        val vm = PayMethodsViewModel(api)
        api.loadError = RuntimeException("reload fails too") // keep what the revert restored
        vm.move(PayKind.CashApp, up = true)
        assertEquals(three, vm.state.value.methods)
        assertEquals("Something went wrong. Please try again.", vm.state.value.failure)
        assertEquals(PayMethodsUiState.Phase.Loaded, vm.state.value.phase)
    }

    @Test fun anInFlightMoveBlocksTheNextOne() {
        val api = FakeApi(three).apply { gate = CompletableDeferred() }
        val vm = PayMethodsViewModel(api)
        vm.move(PayKind.CashApp, up = true)
        vm.move(PayKind.PayPal, up = true) // ignored while the first is in flight
        api.gate!!.complete(Unit)
        assertEquals(listOf(PayKind.CashApp, PayKind.Venmo, PayKind.PayPal), vm.state.value.methods.map { it.kind })
    }

    @Test fun insertPayloadHasExactlyKindHandleSortOrderAndNeverUserId() {
        val json = Json.encodeToJsonElement(NewPayMethod("venmo", "Alice-V1", 2)).jsonObject
        assertEquals(setOf("kind", "handle", "sort_order"), json.keys)
        assertEquals("venmo", json.getValue("kind").toString().trim('"'))
        assertEquals("2", json.getValue("sort_order").toString())
        assertFalse("user_id" in json.keys)
    }

    @Test fun rowsOfUnknownKindsAreSkipped() {
        assertNull(PayMethodRow("zelle", "x", 0).toMethod())
        assertEquals(PayMethod(PayKind.PayPal, "AlicePP", 3), PayMethodRow("paypal", "AlicePP", 3).toMethod())
    }

    @Test fun payOptionsLoadsTheTargetEachVisitAndShowsThePaidPromptAfterOpening() {
        val api = FakeApi().apply { others = mapOf("alice" to three) }
        val vm = PayOptionsViewModel("alice", api)
        assertEquals(listOf("alice"), api.targets)
        assertEquals(three, vm.state.value.methods)
        assertFalse(vm.state.value.opened)
        vm.markOpened()
        assertTrue(vm.state.value.opened)
        PayOptionsViewModel("alice", api) // a new visit loads again: no caching
        assertEquals(listOf("alice", "alice"), api.targets)
    }

    @Test fun payOptionsEmptyAndErrorStates() {
        val api = FakeApi().apply { others = mapOf("alice" to emptyList()) }
        val vm = PayOptionsViewModel("alice", api)
        assertEquals(PayOptionsUiState.Phase.Loaded, vm.state.value.phase)
        assertTrue(vm.state.value.methods.isEmpty())
        api.loadError = RuntimeException("offline")
        vm.load()
        assertEquals(PayOptionsUiState.Phase.Error, vm.state.value.phase)
    }
}
