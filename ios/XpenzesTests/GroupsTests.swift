import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/invite.json
@Suite("Invite fixture")
struct InviteFixtureTests {
    struct File: Decodable {
        struct Build: Decodable { let code: String; let expected: String }
        struct Parse: Decodable { let url: String?; let expected: String? }
        let buildShareUrl: [Build]
        let parseInviteCode: [Parse]
    }
    let file: File = try! Fixtures.decode(File.self, from: "invite.json")

    @Test func build() {
        for c in file.buildShareUrl { #expect(Invite.url(code: c.code) == c.expected) }
    }

    @Test func parse() {
        for c in file.parseInviteCode { #expect(Invite.code(from: c.url) == c.expected, "\(c.url ?? "nil")") }
    }
}

@Suite("Group pins")
struct GroupPinsTests {
    func group(_ n: Int) -> GroupSummary {
        GroupSummary(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(n)")!, name: "G\(n)", isDirect: false)
    }

    @Test func pinnedFirstKeepingListOrder() {
        let groups = [group(1), group(2), group(3), group(4)]
        let sorted = GroupPins.sorted(groups, pins: [group(4).id, group(2).id])
        #expect(sorted.map(\.name) == ["G2", "G4", "G1", "G3"])
    }

    @Test func togglePersistsPerUser() {
        let defaults = UserDefaults(suiteName: "pins-test-\(UUID())")!
        let me = UUID(), other = UUID()
        let pins = GroupPins(userID: me, defaults: defaults)
        pins.toggle(group(1).id)
        pins.toggle(group(2).id)
        #expect(pins.ids == [group(2).id, group(1).id])
        pins.toggle(group(2).id)
        #expect(pins.ids == [group(1).id])
        #expect(GroupPins(userID: other, defaults: defaults).ids.isEmpty)
    }
}

/// specs/archive-group.md
@Suite("Archived groups")
struct GroupArchiveTests {
    func group(_ n: Int) -> GroupSummary {
        GroupSummary(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(n)")!, name: "G\(n)", isDirect: false)
    }

    @Test("rules 6, 7: archived groups leave the main list, ignore pins and keep list order")
    func sections() {
        let groups = [group(1), group(2), group(3), group(4), group(5)]
        let s = GroupArchive.sections(groups, pins: [group(4).id, group(3).id], archived: [group(4).id, group(2).id])
        #expect(s.active.map(\.name) == ["G3", "G1", "G5"])
        #expect(s.archived.map(\.name) == ["G2", "G4"])
    }

    @Test("rule 6: unarchiving brings a pinned group back to the top")
    func pinSurvives() {
        let groups = [group(1), group(2)]
        #expect(GroupArchive.sections(groups, pins: [group(2).id], archived: []).active.map(\.name) == ["G2", "G1"])
    }

    @Test("nothing archived, everything archived, and a group I'm no longer in")
    func edges() {
        let groups = [group(1), group(2)]
        #expect(GroupArchive.sections(groups, pins: [], archived: []).archived.isEmpty)
        #expect(GroupArchive.sections(groups, pins: [], archived: Set(groups.map(\.id))).active.isEmpty)
        #expect(GroupArchive.sections(groups, pins: [], archived: [group(9).id]).active == groups)
    }
}

/// specs/deleted-groups.md rule 3: what `get_deleted_groups` returns, as the row shows it.
@Suite("Deleted groups")
struct DeletedGroupTests {
    func group(name: String?, by: String?) throws -> DeletedGroup {
        func json(_ text: String?) -> String { text.map { "\"\($0)\"" } ?? "null" }
        return try JSONDecoder().decode(DeletedGroup.self, from: Data("""
            {"group_id": "00000000-0000-0000-0000-000000000001", "name": \(json(name)), "deleted_at": "2026-12-28T03:00:00+00:00",
             "deleted_by_name": \(json(by)), "days_left": 31}
            """.utf8))
    }

    @Test func row() throws {
        let row = try group(name: "Trip", by: "Ana Lee")
        #expect(row.name == "Trip" && row.deletedBy == "Ana Lee" && row.daysLeft == 31)
    }

    @Test func missingNames() throws {
        #expect(try group(name: " ", by: nil).name == "Unnamed Group")
        #expect(try group(name: "Trip", by: nil).deletedBy == nil)
        #expect(try group(name: "Trip", by: "Deleted user").deletedBy == nil)
    }
}

@MainActor
@Suite("Invite routing")
struct AppRouterTests {
    @Test func signedInOpensJoinInGroupsTab() {
        let router = AppRouter(defaults: UserDefaults(suiteName: "router-\(UUID())")!)
        router.handleInvite(code: "abc123", signedIn: true)
        #expect(router.selectedTab == .groups)
        #expect(router.groupsPath == [.join(code: "abc123")])
    }

    @Test("signed out: remembered, opened once after sign-in")
    func pendingInviteOpensOnce() {
        let router = AppRouter(defaults: UserDefaults(suiteName: "router-\(UUID())")!)
        router.handleInvite(code: "abc123", signedIn: false)
        #expect(router.groupsPath.isEmpty)
        router.openPendingInviteIfAny()
        #expect(router.groupsPath == [.join(code: "abc123")])
        router.groupsPath = []
        router.openPendingInviteIfAny()
        #expect(router.groupsPath.isEmpty)
    }

    @Test func joinSuccessReplacesJoinWithGroup() {
        let router = AppRouter(defaults: UserDefaults(suiteName: "router-\(UUID())")!)
        router.openJoin(code: "x")
        let id = UUID()
        router.replaceJoin(withGroup: id)
        #expect(router.groupsPath == [.group(id: id, name: nil)])
    }

    @Test("signing out resets to Home but keeps a remembered invite")
    func signOutResetsTabsKeepsPendingInvite() {
        let router = AppRouter(defaults: UserDefaults(suiteName: "router-\(UUID())")!)
        router.selectedTab = .settings
        router.openJoin(code: "x")
        router.replaceJoin(withGroup: UUID())
        router.handleInvite(code: "later", signedIn: false)
        router.resetForSignedOut()
        #expect(router.selectedTab == .home)
        #expect(router.groupsPath.isEmpty)
        #expect(router.justJoinedGroupID == nil)
        router.openPendingInviteIfAny()
        #expect(router.groupsPath == [.join(code: "later")])
    }
}

/// specs/group-currency.md
@Suite("Group default currency")
struct GroupCurrencyTests {
    @Test func newExpenseStartsInTheGroupDefault() {
        #expect(GroupCurrency.starting(draftCurrency: nil, groupDefault: .jpy) == .jpy)
        #expect(GroupCurrency.starting(draftCurrency: nil, groupDefault: .twd) == .twd)
    }

    @Test func draftWins() {
        #expect(GroupCurrency.starting(draftCurrency: "EUR", groupDefault: .gbp) == .eur)
        // Drafts saved before this feature say USD; they still win.
        #expect(GroupCurrency.starting(draftCurrency: "USD", groupDefault: .jpy) == .usd)
    }

    @Test func emptyDraftDoesNotHoldTheCurrency() {
        #expect(GroupCurrency.draftCurrency(description: "", amount: " ", currency: "EUR") == nil)
        #expect(GroupCurrency.draftCurrency(description: "Taxi", amount: "", currency: "EUR") == "EUR")
        #expect(GroupCurrency.draftCurrency(description: "", amount: "12", currency: "EUR") == "EUR")
    }

    @Test func usdWhenNothingIsKnown() {
        #expect(GroupCurrency.starting(draftCurrency: nil, groupDefault: nil) == .usd)
    }

    @Test func parse() {
        #expect(GroupCurrency.parse("JPY") == .jpy)
        #expect(GroupCurrency.parse("twd") == .twd)
        #expect(GroupCurrency.parse("CAD") == nil)
        #expect(GroupCurrency.parse(nil) == nil)
        #expect(GroupCurrency.parse("") == nil)
    }
}
