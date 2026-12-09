package com.hoshizora.xpenzes.feature.paylinks

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/** A scriptable backend: every loadMine / loadFor call is answered by the test, in any order. */
private class ScriptedApi : PayMethodsApi {
    val mineCalls = mutableListOf<CompletableDeferred<List<PayMethod>>>()
    val forCalls = mutableListOf<CompletableDeferred<List<PayMethod>>>()
    var server = mutableListOf<PayMethod>()
    val inserts = AtomicInteger()
    val orderWrites = mutableListOf<Pair<PayKind, Int>>()
    var insertGate: CompletableDeferred<Unit>? = null
    var orderGate: CompletableDeferred<Unit>? = null
    var autoLoad = false

    override suspend fun loadMine(): List<PayMethod> {
        if (autoLoad) return PayLinksLogic.sorted(server.toList())
        val d = CompletableDeferred<List<PayMethod>>(); synchronized(mineCalls) { mineCalls += d }; return d.await()
    }
    override suspend fun insert(kind: PayKind, handle: String, sortOrder: Int) {
        inserts.incrementAndGet(); insertGate?.await()
        synchronized(server) { if (server.any { it.kind == kind }) error("23505"); server += PayMethod(kind, handle, sortOrder) }
    }
    override suspend fun updateHandle(kind: PayKind, handle: String) {}
    override suspend fun updateSortOrder(kind: PayKind, sortOrder: Int) {
        orderGate?.await()
        synchronized(server) { orderWrites += kind to sortOrder; server = server.map { if (it.kind == kind) it.copy(sortOrder = sortOrder) else it }.toMutableList() }
    }
    override suspend fun delete(kind: PayKind) { server.removeAll { it.kind == kind } }
    override suspend fun loadFor(target: String): List<PayMethod> {
        val d = CompletableDeferred<List<PayMethod>>(); synchronized(forCalls) { forCalls += d }; return d.await()
    }
}

private fun pm(kind: PayKind, order: Int) = PayMethod(kind, "h${kind.code}1", order)

@OptIn(ExperimentalCoroutinesApi::class)
class PayViewModelRaceTest {
    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private val a = pm(PayKind.Venmo, 0)
    private val b = pm(PayKind.CashApp, 1)
    private val c = pm(PayKind.PayPal, 2)

    // ---- own list: stale loads

    @Test fun aSlowEarlierLoadMustNotOverwriteANewerOne() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)      // load #1 (slow)
        vm.load()                              // "Try again": load #2
        api.mineCalls[1].complete(listOf(a, b))  // newer answers first
        assertEquals(listOf(a, b), vm.state.value.methods)
        api.mineCalls[0].complete(listOf(a))     // stale answer arrives late
        assertEquals("newer data stays", listOf(a, b), vm.state.value.methods)
        assertEquals(PayMethodsUiState.Phase.Loaded, vm.state.value.phase)
    }

    @Test fun aLateFailureOfAnOlderLoadMustNotClobberASuccess() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)
        vm.load()
        api.mineCalls[1].complete(listOf(a))
        api.mineCalls[0].completeExceptionally(RuntimeException("timeout"))
        assertEquals(PayMethodsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(listOf(a), vm.state.value.methods)
    }

    @Test fun aLateSuccessOfAnOlderLoadMustNotHideTheNewerFailure() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)
        vm.load()
        api.mineCalls[1].completeExceptionally(RuntimeException("offline"))
        assertEquals(PayMethodsUiState.Phase.Error, vm.state.value.phase)
        api.mineCalls[0].complete(listOf(a))
        assertEquals("the newer (failed) attempt decides", PayMethodsUiState.Phase.Error, vm.state.value.phase)
    }

    @Test fun anInitialLoadRacingASaveReloadKeepsTheNewestList() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)                 // load #1 pending (nothing shown yet)
        api.mineCalls[0].complete(listOf(a)); // loaded
        vm.openAdd(); vm.setHandle("abcde"); vm.save()    // reload #2 after insert
        vm.load()                                         // an impatient retry: #3
        api.mineCalls[2].complete(listOf(a, b))
        api.mineCalls[1].complete(listOf(a))              // stale
        assertEquals(listOf(a, b), vm.state.value.methods)
    }

    @Test fun aQuietReloadFailureDoesNotTurnALoadedScreenIntoAnError() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)
        api.mineCalls[0].complete(listOf(a, b))
        vm.askDelete(PayKind.CashApp); vm.confirmDelete()
        api.mineCalls[1].completeExceptionally(RuntimeException("offline"))
        assertEquals(PayMethodsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(listOf(a, b), vm.state.value.methods)
    }

    @Test fun aFailedQuietReloadThatCancelledTheInitialLoadStillLeavesAWayOut() {
        val api = ScriptedApi()
        val vm = PayMethodsViewModel(api)      // initial load never answered
        vm.load()                              // then a second load; its failure must show the retry state, not a forever spinner
        api.mineCalls[1].completeExceptionally(RuntimeException("offline"))
        assertEquals(PayMethodsUiState.Phase.Error, vm.state.value.phase)
    }

    // ---- save: double tap, interruption

    @Test fun doubleTapSaveInsertsOnce() {
        val api = ScriptedApi().apply { autoLoad = true; insertGate = CompletableDeferred() }
        val vm = PayMethodsViewModel(api)
        vm.openAdd(); vm.setHandle("abcde")
        vm.save(); vm.save(); vm.save()
        assertEquals(1, api.inserts.get())
        api.insertGate!!.complete(Unit)
        assertEquals(1, api.inserts.get())
        assertEquals(listOf(PayKind.Venmo), vm.state.value.methods.map { it.kind })
        assertNull(vm.state.value.failure)
    }

    @Test fun simultaneousSavesFromManyThreadsInsertOnce() {
        repeat(20) {
            val api = ScriptedApi().apply { autoLoad = true; insertGate = CompletableDeferred() }
            val vm = PayMethodsViewModel(api)
            vm.openAdd(); vm.setHandle("abcde")
            val start = CountDownLatch(1)
            val threads = (1..8).map { thread { start.await(); vm.save() } }
            start.countDown(); threads.forEach { it.join() }
            assertEquals("run $it", 1, api.inserts.get())
            api.insertGate!!.complete(Unit)
        }
    }

    @Test fun cancelThenReopenWhileASaveIsInFlightDoesNotCloseTheNewEditor() {
        val api = ScriptedApi().apply { autoLoad = true; insertGate = CompletableDeferred() }
        val vm = PayMethodsViewModel(api)
        vm.openAdd(); vm.setHandle("abcde"); vm.save()
        vm.cancelEditor()                       // sheet swiped away mid-save
        vm.openAdd()                            // and a new editor opened
        vm.setHandle("typing")
        api.insertGate!!.complete(Unit)
        assertEquals("the new editor survives the old save finishing", "typing", vm.state.value.editor?.handle)
    }

    // ---- moves

    @Test fun aFetchStartedBeforeAMoveMustNotRevertTheOptimisticOrder() {
        val api = ScriptedApi().apply { server = mutableListOf(a, b, c) }
        val vm = PayMethodsViewModel(api)
        api.mineCalls[0].complete(listOf(a, b, c))
        vm.load()                                               // reload in flight, will answer with the OLD order
        api.orderGate = CompletableDeferred()
        vm.move(PayKind.CashApp, up = true)                     // optimistic: CashApp, Venmo, PayPal
        api.mineCalls[1].complete(listOf(a, b, c))              // stale reload lands during the move
        api.orderGate!!.complete(Unit)
        api.autoLoad = true
        val shown = vm.state.value.methods.map { it.kind }
        assertEquals(listOf(PayKind.CashApp, PayKind.Venmo, PayKind.PayPal), shown)
    }

    @Test fun manyMovesAlwaysLeaveUniqueSortOrdersOnTheServer() {
        val api = ScriptedApi().apply { server = mutableListOf(a, b, c); autoLoad = true }
        val vm = PayMethodsViewModel(api)
        val rnd = java.util.Random(42)
        repeat(300) {
            val kind = PayKind.entries[rnd.nextInt(3)]
            vm.move(kind, rnd.nextBoolean())
            val orders = api.server.map { it.sortOrder }.sorted()
            assertEquals("after move $it", listOf(0, 1, 2), orders)
            assertEquals(vm.state.value.methods.map { it.kind }, PayLinksLogic.sorted(api.server).map { it.kind })
        }
    }

    @Test fun concurrentMovesFromManyThreadsKeepSortOrdersUnique() {
        repeat(20) {
            val api = ScriptedApi().apply { server = mutableListOf(a, b, c); autoLoad = true; orderGate = CompletableDeferred() }
            val vm = PayMethodsViewModel(api)
            val start = CountDownLatch(1)
            val threads = (0 until 6).map { i -> thread { start.await(); vm.move(PayKind.entries[i % 3], i % 2 == 0) } }
            start.countDown(); threads.forEach { it.join() }
            api.orderGate!!.complete(Unit)
            assertEquals("run $it", listOf(0, 1, 2), api.server.map { s -> s.sortOrder }.sorted())
        }
    }

    // ---- others' list (settle sheet / member card)

    @Test fun payOptionsStaleLoadAndLateFailure() {
        val api = ScriptedApi()
        val vm = PayOptionsViewModel("alice", api)
        vm.load()
        api.forCalls[1].complete(listOf(a))
        api.forCalls[0].completeExceptionally(RuntimeException("slow failure"))
        assertEquals(PayOptionsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(listOf(a), vm.state.value.methods)
        val vm2 = PayOptionsViewModel("bob", api)
        vm2.load()
        val n = api.forCalls.size
        api.forCalls[n - 1].complete(listOf(a, b))
        api.forCalls[n - 2].complete(listOf(c))
        assertEquals(listOf(a, b), vm2.state.value.methods)
    }

    @Test fun payOptionsOpenedFlagSurvivesAReload() {
        val api = ScriptedApi()
        val vm = PayOptionsViewModel("alice", api)
        api.forCalls[0].complete(listOf(a))
        vm.markOpened(); vm.markOpened()
        vm.load(); api.forCalls[1].complete(listOf(a))
        assertTrue(vm.state.value.opened)
    }

    // ---- lifecycle: the screen is closed mid-load

    private fun <T : ViewModel> hosted(store: ViewModelStore, make: () -> T, cls: Class<T>): T =
        ViewModelProvider(store, object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST") override fun <V : ViewModel> create(modelClass: Class<V>): V = make() as V
        })[cls]

    @Test fun closingTheSettingsScreenMidLoadCancelsEverythingAndNeverUpdatesState() {
        val api = ScriptedApi()
        val store = ViewModelStore()
        val vm = hosted(store, { PayMethodsViewModel(api) }, PayMethodsViewModel::class.java)
        store.clear()                                  // ScreenViewModelScope disposed
        assertTrue(api.mineCalls[0].isCancelled || !api.mineCalls[0].isCompleted)
        api.mineCalls[0].complete(listOf(a))
        assertEquals("late answer after close is dropped", PayMethodsUiState.Phase.Loading, vm.state.value.phase)
        assertTrue(vm.state.value.methods.isEmpty())
    }

    @Test fun closingTheSheetMidSaveStillCancelsTheCoroutineQuietly() {
        val api = ScriptedApi().apply { autoLoad = true; insertGate = CompletableDeferred() }
        val store = ViewModelStore()
        val vm = hosted(store, { PayMethodsViewModel(api) }, PayMethodsViewModel::class.java)
        vm.openAdd(); vm.setHandle("abcde"); vm.save()
        store.clear()
        api.insertGate!!.complete(Unit)
        assertNull("a cancelled save is not reported as a failure", vm.state.value.failure)
        assertFalse(api.server.any())  // the insert was cancelled at its suspension point
    }

    @Test fun closingTheSheetMidPayOptionsLoadDropsTheAnswer() {
        val api = ScriptedApi()
        val store = ViewModelStore()
        val vm = hosted(store, { PayOptionsViewModel("alice", api) }, PayOptionsViewModel::class.java)
        store.clear()
        api.forCalls[0].complete(listOf(a))
        assertEquals(PayOptionsUiState.Phase.Loading, vm.state.value.phase)
    }
}
