import Foundation
import Testing
@testable import Xpenzes

@Suite("Group detail logic")
struct GroupDetailLogicTests {
    let alex = GroupMember(id: 1, userID: UUID(), fullName: "Alex Kim")
    let sam = GroupMember(id: 2, userID: UUID(), fullName: "Sam Lee")

    func expense(_ id: Int, _ description: String, paidBy: UUID?, category: String?) -> GroupExpense {
        GroupExpense(id: id, paidBy: paidBy, description: description, amount: 10, currency: .usd,
                     category: category, receiptPath: nil, createdAt: .now)
    }

    var expenses: [GroupExpense] {
        [expense(1, "Ramen night", paidBy: alex.userID, category: "food"),
         expense(2, "Taxi", paidBy: sam.userID, category: "transport"),
         expense(3, "Snacks", paidBy: sam.userID, category: nil)]
    }

    @Test func searchMatchesDescriptionPayerAndCategory() {
        let f = { GroupDetailLogic.filter(expenses, members: [alex, sam], query: $0, category: nil).map(\.id) }
        #expect(f("ramen") == [1])
        #expect(f("SAM") == [2, 3])           // payer name, case-insensitive
        #expect(f("transport") == [2])        // category label
        #expect(f("  ") == [1, 2, 3])
    }

    @Test func categoryChipNarrowsAndMissingIsGeneral() {
        #expect(GroupDetailLogic.filter(expenses, members: [], query: "", category: "food").map(\.id) == [1])
        #expect(GroupDetailLogic.filter(expenses, members: [], query: "", category: "general").map(\.id) == [3])
    }

    @Test func usedCategoriesInStandardOrder() {
        let withSettlement = expenses + [expense(4, "💸 Settled", paidBy: nil, category: "settlement")]
        #expect(GroupDetailLogic.usedCategories(withSettlement).map(\.id) == ["general", "food", "transport", "settlement"])
    }

    @Test func formulaSkipsDustAndKeepsSign() {
        let text = GroupDetailLogic.formula([.eur: 20, .usd: Decimal(string: "-3.5")!, .jpy: Decimal(string: "0.4")!])
        #expect(text == "-$3.50 USD + €20.00 EUR")
    }

    @Test func onlyPayerOrOwnerManages() {
        let e = expense(1, "x", paidBy: alex.userID, category: nil)
        #expect(GroupDetailLogic.canManage(e, me: alex.userID, owner: sam.userID))
        #expect(GroupDetailLogic.canManage(e, me: sam.userID, owner: sam.userID))
        #expect(!GroupDetailLogic.canManage(e, me: UUID(), owner: sam.userID))
        #expect(!GroupDetailLogic.canManage(e, me: nil, owner: sam.userID))
    }

    @Test func creatorAlsoManagesAndIsShown() {
        let jo = GroupMember(id: 3, userID: UUID(), fullName: "Jo Park")
        var e = expense(1, "x", paidBy: alex.userID, category: nil)
        e.createdBy = jo.userID
        // Rule 1: the creator manages it even though they didn't pay and don't own the group.
        #expect(GroupDetailLogic.canManage(e, me: jo.userID, owner: sam.userID))
        #expect(GroupDetailLogic.canManage(e, me: alex.userID, owner: sam.userID))
        #expect(!GroupDetailLogic.canManage(e, me: UUID(), owner: sam.userID))
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam, jo], me: alex.userID) == "Added by Jo")
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam, jo], me: jo.userID) == "Added by you")
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam], me: alex.userID) == "Added by a former member")
        e.createdBy = alex.userID
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam, jo], me: sam.userID) == nil) // payer added it
    }

    @Test func qrCodeRenders() {
        #expect(QRCode.image(for: Invite.url(code: "abc123")) != nil)
    }
}

@Suite("Member friend state")
struct MemberFriendStateTests {
    let me = UUID(), other = UUID(), third = UUID()

    func link(_ id: Int, _ from: UUID, _ to: UUID, _ status: String) -> FriendLink {
        FriendLink(id: id, userID: from, friendID: to, status: status)
    }

    @Test func states() {
        let state = { (links: [FriendLink]) in GroupDetailLogic.friendState(me: me, other: other, links: links) }
        #expect(state([]) == MemberFriendState.notFriends)
        #expect(state([link(1, me, other, "pending")]) == .requested)
        #expect(state([link(2, other, me, "pending")]) == .incoming(requestID: 2))
        #expect(state([link(3, me, other, "accepted"), link(4, other, me, "accepted")]) == .friends)
        // Both sent requests: accepting theirs is the useful action.
        #expect(state([link(5, me, other, "pending"), link(6, other, me, "pending")]) == .incoming(requestID: 6))
        // Rows with someone else don't count.
        #expect(state([link(7, me, third, "accepted")]) == MemberFriendState.notFriends)
        #expect(GroupDetailLogic.friendState(me: me, other: me, links: []) == nil)
        #expect(GroupDetailLogic.friendState(me: nil, other: other, links: []) == nil)
    }

    @Test func deletedAccount() {
        let deleted = GroupMember(id: 1, userID: other, fullName: "Deleted user")
        let sam = GroupMember(id: 2, userID: other, fullName: "Sam Lee")
        #expect(deleted.firstName == "Deleted user")
        #expect(sam.firstName == "Sam")
        #expect(MemberName.first(" ") == nil)
        #expect(GroupDetailLogic.friendState(me: me, member: deleted, links: []) == nil)
        #expect(GroupDetailLogic.friendState(me: me, member: deleted, links: [link(1, me, other, "pending")]) == nil)
        #expect(GroupDetailLogic.friendState(me: me, member: sam, links: []) == MemberFriendState.notFriends)
    }
}
