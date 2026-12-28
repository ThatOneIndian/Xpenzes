import Foundation
import Testing
@testable import Xpenzes

/// specs/saved-data.md
@MainActor
struct SavedScreensTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "SavedScreensTests-\(UUID().uuidString)")
    private let screens: SavedScreens
    private let alex = UUID(), blair = UUID()

    private struct Offline: Error {}

    init() { screens = SavedScreens(directory: directory) }

    private func money(_ text: String) -> Decimal { Decimal(string: text)! }

    private var debt: PairDebt {
        PairDebt(groupID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, debtorID: alex, creditorID: blair, currency: nil,
                 amount: money("0.1"), amountUSD: money("0.1000000000000000000001"),
                 breakdown: [.jpy: money("1200"), .eur: money("-3.2")])
    }

    private var home: HomeData {
        var activity = MyExpenseActivity()
        activity.paid = [.init(amount: money("12.3"), currency: .usd)]
        activity.shares = [.init(amount: money("999999999.99"), currency: .twd, category: nil, description: "💸 x",
                                 createdAt: Date(timeIntervalSince1970: 1_800_000_000.25), rateToUSD: money("0.00641234567890123456789"))]
        return HomeData(firstName: "Alex", hasGroups: true, debts: [debt], activity: activity, names: [blair: "Blair"],
                        toFinalize: [PendingItem(id: 7, groupID: debt.groupID, groupName: nil, description: "Hotel", amount: 80, currency: .gbp)])
    }

    private func save(_ data: HomeData, for user: UUID, ticket: Int? = nil) {
        screens.save(SavedHome(data), screen: "home", userID: user, ticket: ticket ?? screens.ticket)
    }
    private func read(_ user: UUID) -> HomeData? { screens.read(SavedHome.self, screen: "home", userID: user)?.data.data }

    @Test func comesBackExactlyWithMoneyAsText() throws {
        save(home, for: alex)
        #expect(read(alex) == home)
        let text = try String(contentsOf: directory.appending(path: "home.json"), encoding: .utf8)
        #expect(text.contains(#""amount_usd":"0.1000000000000000000001""#))
        #expect(text.contains(#""rate":"0.00641234567890123456789""#))
    }

    @Test func anotherAccountNeverGetsIt() {
        save(home, for: alex)
        #expect(read(blair) == nil)
    }

    @Test func signOutDeletesItAndStopsALoadThatWasStillRunning() {
        save(home, for: alex)
        let before = screens.ticket
        screens.clear()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        save(home, for: alex, ticket: before)
        #expect(read(alex) == nil)
        save(home, for: blair)
        #expect(read(blair) != nil)
    }

    @Test func unreadableDataCountsAsNothingSaved() throws {
        #expect(read(alex) == nil)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("nonsense".utf8).write(to: directory.appending(path: "home.json"))
        #expect(read(alex) == nil)
    }

    @Test func homeOpensWithSavedDataThenShowsTheFresh() async {
        save(home, for: alex)
        var fresh = home
        fresh.debts = []
        let model = HomeModel(fetch: { [fresh] _ in fresh }, savedScreens: screens)
        model.open(userID: alex)
        #expect(model.phase == .loaded)
        #expect(model.data == home)
        #expect(model.saved?.failed == false)
        await model.load(userID: alex)
        #expect(model.data == fresh)
        #expect(model.saved == nil)
        #expect(read(alex) == fresh)
    }

    @Test func aFailedLoadKeepsTheSavedDataAndSaysSo() async {
        save(home, for: alex)
        let model = HomeModel(fetch: { _ in throw Offline() }, savedScreens: screens)
        await model.load(userID: alex)
        #expect(model.phase == .loaded)
        #expect(model.data == home)
        #expect(model.saved?.failed == true)
        #expect(read(alex) == home)
    }

    @Test func nothingSavedLoadsAsBefore() async {
        let model = HomeModel(fetch: { _ in throw Offline() }, savedScreens: screens)
        model.open(userID: alex)
        #expect(model.phase == .loading)
        await model.load(userID: alex)
        guard case .failed = model.phase else { Issue.record("expected the error"); return }
    }

    @Test func switchingAccountsDropsTheData() {
        save(home, for: alex)
        let model = HomeModel(fetch: { _ in throw Offline() }, savedScreens: screens)
        model.open(userID: alex)
        model.open(userID: blair)
        #expect(model.phase == .loading)
        #expect(model.data == HomeData())
        #expect(model.saved == nil)
    }

    @Test func groupsOpenWithSavedDataAndKeepKnownArchives() async {
        let groups = [GroupSummary(id: debt.groupID, name: "Trip", isDirect: false)]
        let first = GroupsData(groups: groups, debts: [debt], archivedIDs: [debt.groupID])
        await GroupsModel(fetch: { _ in first }, savedScreens: screens).load(userID: alex)

        let second = GroupsData(groups: groups, debts: [], archivedIDs: nil) // the archive list couldn't be read
        let model = GroupsModel(fetch: { _ in second }, savedScreens: screens)
        model.open(userID: alex)
        #expect(model.phase == .loaded)
        #expect(model.debts == [debt])
        #expect(model.archivedIDs == [debt.groupID])
        #expect(model.saved != nil)
        await model.load(userID: alex)
        #expect(model.saved == nil)
        #expect(model.debts.isEmpty)
        #expect(screens.read(GroupsData.self, screen: "groups", userID: alex)?.data.archivedIDs == [debt.groupID])
    }

    /// deleted-groups.md rule 8
    @Test func deletedGroupsAreKeptWhenUnreadableButNotSaved() async {
        let gone = DeletedGroup(id: debt.groupID, name: "Trip", deletedBy: nil, daysLeft: 31)
        let answers = Answers([GroupsData(deleted: [gone]), GroupsData(deleted: nil), GroupsData(deleted: [])])
        let model = GroupsModel(fetch: { _ in await answers.next() }, savedScreens: screens)
        await model.load(userID: alex)
        #expect(model.deleted == [gone])
        await model.load(userID: alex) // couldn't be read
        #expect(model.deleted == [gone])

        let reopened = GroupsModel(fetch: { _ in throw Offline() }, savedScreens: screens)
        reopened.open(userID: alex)
        #expect(reopened.phase == .loaded)
        #expect(reopened.deleted.isEmpty)

        await model.load(userID: alex)
        #expect(model.deleted.isEmpty)
    }

    private actor Answers {
        private var left: [GroupsData]
        init(_ answers: [GroupsData]) { left = answers }
        func next() -> GroupsData { left.removeFirst() }
    }
}
