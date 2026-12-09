import Foundation
import Observation

/// "How to pay me" screen (specs/pay-links.md rules 5, 6, 20).
@Observable @MainActor
final class PayMethodsModel {
    enum Phase: Equatable { case loading, loaded, failed }
    enum SaveOutcome: Equatable { case saved, invalid(PayHandleError), failed }

    private let service: any PaymentMethodsService
    private(set) var phase: Phase = .loading
    private(set) var methods: [PaymentMethod] = []
    /// Shown as the generic "Something went wrong. Please try again." alert.
    var actionFailed = false
    private var busy = false
    /// Bumped by every load; only the newest load may write (an older, slower response is dropped).
    private var loadToken = 0

    init(service: any PaymentMethodsService = PaymentMethodsAPI()) { self.service = service }

    /// Rule 1/5: add is hidden once all three kinds exist.
    var canAdd: Bool { !availableKinds.isEmpty }

    /// Kinds not used yet, in the fixed order venmo, cashapp, paypal.
    var availableKinds: [PayKind] { PayKind.allCases.filter { kind in !methods.contains { $0.kind == kind } } }

    func load() async {
        // A reload after a failed action keeps the list on screen; only the first load shows the spinner.
        if phase != .loaded { phase = .loading }
        loadToken += 1
        let token = loadToken
        do {
            let fresh = try await service.listOwn()
            guard token == loadToken else { return }
            methods = fresh
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard token == loadToken else { return }
            if phase != .loaded { phase = .failed }
        }
    }

    /// Rule 5: appended after the highest `sort_order` (a removal leaves a gap, so `count` could collide).
    static func nextSortOrder(_ methods: [PaymentMethod]) -> Int { (methods.map(\.sortOrder).max() ?? -1) + 1 }

    /// Rules 5-6: insert `(kind, handle, sort_order = highest + 1, or 0)`.
    func add(kind: PayKind, input: String) async -> SaveOutcome {
        switch PayLinks.normalizeHandle(kind, input) {
        case .failure(let e): return .invalid(e)
        case .success(let handle):
            guard !busy else { return .failed }
            busy = true; defer { busy = false }
            do {
                try await service.insert(kind: kind, handle: handle, sortOrder: PayMethodsModel.nextSortOrder(methods))
                await load()
                return .saved
            } catch {
                await failAndReload()
                return .failed
            }
        }
    }

    /// Rule 6: update `handle` only.
    func edit(kind: PayKind, input: String) async -> SaveOutcome {
        switch PayLinks.normalizeHandle(kind, input) {
        case .failure(let e): return .invalid(e)
        case .success(let handle):
            guard !busy else { return .failed }
            busy = true; defer { busy = false }
            do {
                try await service.updateHandle(kind: kind, handle: handle)
                await load()
                return .saved
            } catch {
                await failAndReload()
                return .failed
            }
        }
    }

    func remove(kind: PayKind) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            try await service.delete(kind: kind)
            await load()
        } catch {
            await failAndReload()
        }
    }

    func canMove(_ kind: PayKind, by delta: Int) -> Bool {
        guard let i = methods.firstIndex(where: { $0.kind == kind }) else { return false }
        return methods.indices.contains(i + delta)
    }

    /// Rule 5: swap with the neighbour, then write `sort_order = 0..n-1` for rows whose value changed.
    /// Optimistic; reverted (and the list reloaded) on failure.
    func move(_ kind: PayKind, by delta: Int) async {
        guard !busy, let i = methods.firstIndex(where: { $0.kind == kind }), methods.indices.contains(i + delta) else { return }
        busy = true; defer { busy = false }
        let before = methods
        var after = methods
        after.swapAt(i, i + delta)
        for index in after.indices { after[index].sortOrder = index }
        methods = after
        let changed = after.filter { m in before.first { $0.kind == m.kind }?.sortOrder != m.sortOrder }
        do {
            for m in changed { try await service.updateSortOrder(kind: m.kind, sortOrder: m.sortOrder) }
        } catch {
            methods = before
            await failAndReload()
        }
    }

    private func failAndReload() async {
        actionFailed = true
        await load()
    }
}

/// Someone else's methods, for Settle Up (debtor) and the profile card (rules 7, 8, 16, 20).
@Observable @MainActor
final class PayOptionsModel {
    enum Phase: Equatable { case loading, loaded([PaymentMethod]), failed }

    private let service: any PaymentMethodsService
    private(set) var phase: Phase = .loading
    /// Rule 16: set once any pay button was tapped during this sheet visit.
    private(set) var linkOpened = false

    private var loadToken = 0

    init(service: any PaymentMethodsService = PaymentMethodsAPI()) { self.service = service }

    /// Rule 8: every time the sheet opens, no caching. A response for an older target never
    /// overwrites a newer load.
    func load(target: UUID) async {
        phase = .loading
        loadToken += 1
        let token = loadToken
        do {
            let fresh = try await service.methods(of: target)
            guard token == loadToken else { return }
            phase = .loaded(fresh)
        } catch is CancellationError {
            return
        } catch {
            guard token == loadToken else { return }
            phase = .failed
        }
    }

    func didOpenLink() { linkOpened = true }

    /// Rule 10: the section is for the debtor only.
    static func showsSettleSection(debtorID: UUID, me: UUID?) -> Bool { me != nil && debtorID == me }

    /// Rule 10: the field's amount when valid and within the debt, else the full debt.
    static func settleAmount(fieldText: String, debt: Decimal, currency: Currency) -> Decimal {
        PayLinks.settleAmount(fieldText: fieldText, debt: debt, currency: currency)
    }
}

extension GroupMember {
    /// The anonymized profile of a deleted account (rule: no card for it).
    var isDeletedUser: Bool { fullName == "Deleted user" }

    /// Profile card button: accepted members other than me, never the "Deleted user".
    func hasPayCard(me: UUID?) -> Bool { userID != me && !isDeletedUser }
}
