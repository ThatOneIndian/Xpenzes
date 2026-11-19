import Testing
@testable import Xpenzes

@Suite("Friends")
struct FriendsTests {
    @Test("search text can't change the PostgREST filter")
    func sanitizedQuery() {
        #expect(FriendsAPI.sanitizedQuery("  darsh ") == "darsh")
        #expect(FriendsAPI.sanitizedQuery("a,b)or(id.eq.1") == "aborid.eq.1")
        #expect(FriendsAPI.sanitizedQuery("50%*") == "50")
        #expect(FriendsAPI.sanitizedQuery("\"x\":y") == "xy")
    }
}
