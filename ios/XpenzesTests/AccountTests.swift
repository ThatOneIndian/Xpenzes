import Foundation
import Supabase
import Testing
@testable import Xpenzes

@Suite("Account")
struct AccountTests {
    @Test func onlyARefusedPasswordIsAWrongPassword() {
        func api(_ code: ErrorCode, _ status: Int) -> AuthError {
            .api(message: "", errorCode: code, underlyingData: Data(),
                 underlyingResponse: HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        #expect(AccountLogic.isWrongPassword(api(.invalidCredentials, 400)))
        #expect(!AccountLogic.isWrongPassword(api(.overRequestRateLimit, 429)))
        #expect(!AccountLogic.isWrongPassword(URLError(.notConnectedToInternet)))
        #expect(!AccountLogic.isWrongPassword(CancellationError()))
    }

    @Test("rule 3: password checks in order")
    func passwordOrder() {
        #expect(AccountLogic.passwordProblem(current: "", new: "x", confirmation: "y")?.title == "Missing Password")
        #expect(AccountLogic.passwordProblem(current: "old", new: "short", confirmation: "short")?.title == "Too Short")
        #expect(AccountLogic.passwordProblem(current: "old", new: "longenough", confirmation: "different")?.title == "Passwords Don't Match")
        #expect(AccountLogic.passwordProblem(current: "samepass1", new: "samepass1", confirmation: "samepass1")?.title == "Same Password")
        #expect(AccountLogic.passwordProblem(current: "old", new: "newpass12", confirmation: "newpass12") == nil)
    }

    @Test("rule 5: delete_my_account results")
    func deleteOutcomes() {
        #expect(AccountLogic.deleteOutcome("deleted") == .deleted)
        #expect(AccountLogic.deleteOutcome("wrong_confirmation") == .wrongConfirmation)
        #expect(AccountLogic.deleteOutcome("too_many_attempts") == .tooManyAttempts)
        #expect(AccountLogic.deleteOutcome("weird") == .unknown("weird"))
    }

    @Test("rule 10: says how to finish at Apple unless it was revoked")
    func deletedMessage() {
        #expect(AccountLogic.deletedMessage(hadApple: true, appleRevoked: false).contains("account.apple.com"))
        #expect(!AccountLogic.deletedMessage(hadApple: true, appleRevoked: true).contains("account.apple.com"))
        #expect(!AccountLogic.deletedMessage(hadApple: false, appleRevoked: false).contains("account.apple.com"))
    }
}
