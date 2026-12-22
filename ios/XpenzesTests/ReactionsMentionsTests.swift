import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// shared/fixtures/mentions.json, every case.
@Suite("Mentions fixture")
struct MentionsFixtureTests {
    struct File: Decodable {
        struct Query: Decodable { let text: String; let expected: String? }
        struct Insert: Decodable { let text: String; let name: String; let expected: String }
        struct Pick: Decodable { let id: String; let name: String }
        struct Resolve: Decodable { let text: String; let picked: [Pick]; let expected: [String] }
        struct Ranges: Decodable { let body: String; let names: [String]; let expected: [[Int]] }
        struct Match: Decodable { let query: String; let fullName: String; let username: String?; let expected: Bool }
        let query: [Query]
        let insert: [Insert]
        let resolve: [Resolve]
        let ranges: [Ranges]
        let match: [Match]
    }

    let file: File = try! Fixtures.decode(File.self, from: "mentions.json")

    /// Fixture ids ("u1") as stable UUIDs.
    static func uuid(_ id: String) -> UUID {
        let hex = id.unicodeScalars.map { String(format: "%02x", $0.value) }.joined()
        let padded = (hex + String(repeating: "0", count: 32)).prefix(32)
        let s = Array(padded)
        return UUID(uuidString: "\(String(s[0..<8]))-\(String(s[8..<12]))-\(String(s[12..<16]))-\(String(s[16..<20]))-\(String(s[20..<32]))")!
    }

    @Test func query() {
        #expect(file.query.count >= 10)
        for c in file.query { #expect(MentionText.query(c.text) == c.expected, "\(c.text.debugDescription)") }
    }

    @Test func insert() {
        for c in file.insert { #expect(MentionText.insert(c.text, name: c.name) == c.expected, "\(c.text.debugDescription)") }
    }

    @Test func resolve() {
        for c in file.resolve {
            let picks = c.picked.map { MentionPick(userID: Self.uuid($0.id), name: $0.name) }
            #expect(MentionText.resolve(c.text, picked: picks) == c.expected.map(Self.uuid), "\(c.text.debugDescription)")
        }
    }

    @Test func ranges() {
        for c in file.ranges {
            let got = MentionText.ranges(c.body, names: c.names).map { [$0.location, $0.length] }
            #expect(got == c.expected, "\(c.body.debugDescription)")
        }
    }

    @Test func match() {
        for c in file.match {
            #expect(MentionText.matches(c.query, fullName: c.fullName, username: c.username) == c.expected, "\(c.query) \(c.fullName)")
        }
    }
}

@Suite("Reactions and mentions logic")
struct ReactionsMentionsLogicTests {
    let me = UUID(), other = UUID()

    @Test func paletteOrderAndNames() {
        #expect(ReactionEmoji.allCases.map(\.rawValue) == ["👍", "❤️", "😂", "😮", "😢", "🎉"])
        #expect(ReactionEmoji.allCases.map(\.name) == ["thumbs_up", "heart", "laugh", "wow", "sad", "party"])
        #expect(ReactionEmoji.heart.rawValue.unicodeScalars.map(\.value) == [0x2764, 0xFE0F])
    }

    @Test func chipsInPaletteOrderWithMine() {
        let list = [Reaction(userID: other, emoji: "🎉"), Reaction(userID: me, emoji: "👍"),
                    Reaction(userID: other, emoji: "👍"), Reaction(userID: other, emoji: "x")]
        let chips = ReactionLogic.chips(list, me: me)
        #expect(chips.map(\.emoji) == [.thumbsUp, .party])
        #expect(chips.map(\.count) == [2, 1])
        #expect(chips.map(\.mine) == [true, false])
        #expect(ReactionLogic.chips([], me: me).isEmpty)
    }

    @Test func toggleAddsThenRemoves() {
        let (added, wasAdded) = ReactionLogic.toggled([], emoji: .laugh, me: me)
        #expect(wasAdded && added == [Reaction(userID: me, emoji: "😂")])
        let (removed, wasAdded2) = ReactionLogic.toggled(added + [Reaction(userID: other, emoji: "😂")], emoji: .laugh, me: me)
        #expect(!wasAdded2 && removed == [Reaction(userID: other, emoji: "😂")])
    }

    @Test func realtimeRecordDecodes() {
        let record: [String: AnyJSON] = ["message_id": .integer(7), "user_id": .string(me.uuidString.lowercased()), "emoji": .string("🎉")]
        let decoded = ReactionLogic.decode(record, itemKey: "message_id")
        #expect(decoded?.itemID == 7 && decoded?.reaction == Reaction(userID: me, emoji: "🎉"))
        #expect(ReactionLogic.decode(["message_id": .integer(7)], itemKey: "message_id") == nil)
    }

    @Test func candidatesSkipMeAndUnnamed() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let list = MentionsAPI.candidates([(me, "Me Too", nil), (a, "Sam Lee", "slee"), (b, "Deleted user", nil),
                                           (c, "  ", nil), (d, nil, nil)], me: me)
        #expect(list == [MentionCandidate(userID: a, fullName: "Sam Lee", username: "slee")])
        #expect(list[0].firstName == "Sam")
    }

    @Test func suggestionsFollowTheTrailingQuery() {
        let sam = MentionCandidate(userID: UUID(), fullName: "Sam Lee", username: nil)
        let kai = MentionCandidate(userID: UUID(), fullName: "Kai Sato", username: "kai")
        #expect(MentionText.suggestions(for: "hi @s", candidates: [sam, kai]) == [sam, kai])
        #expect(MentionText.suggestions(for: "hi @k", candidates: [sam, kai]) == [kai])
        #expect(MentionText.suggestions(for: "hi", candidates: [sam, kai]).isEmpty)
        let many = (0..<8).map { MentionCandidate(userID: UUID(), fullName: "Al \($0)", username: nil) }
        #expect(MentionText.suggestions(for: "@", candidates: many).count == 5)
    }

    @Test func directoryNamesAndPicks() {
        let sam = MentionCandidate(userID: UUID(), fullName: "Sam Lee", username: nil)
        let dir = MentionDirectory(isDirect: false, candidates: [sam])
        #expect(dir.names(for: [sam.userID, UUID()]) == ["Sam"])
        #expect(dir.picks(for: [sam.userID]) == [MentionPick(userID: sam.userID, name: "Sam")])
    }

    /// Someone who is mentioned sees their own name highlighted, but is never offered it.
    @Test func aMentionOfMeIsHighlighted() {
        let sam = UUID()
        let dir = MentionsAPI.groupDirectory([(me, "John Doe", nil), (sam, "Sam Lee", nil)], me: me)
        #expect(dir.names(for: [me, sam, UUID()]) == ["John", "Sam"])
        #expect(dir.candidates.map(\.userID) == [sam])
        #expect(dir.picks(for: [me]).isEmpty)
        #expect(MentionsAPI.groupDirectory([(me, nil, nil)], me: me).me == nil)
    }

    @Test func attributedBodyKeepsText() {
        let text = MentionStyle.attributed("🎉 @Sam hi @Sammy", names: ["Sam"])
        #expect(String(text.characters) == "🎉 @Sam hi @Sammy")
        #expect(text.runs.count == 3)
    }

    @Test func notificationKindsRender() {
        let comment = NotificationRenderer.render(kind: "comment_mention", type: "comment", message: "fallback",
            params: NotificationParams(sender: "Sam Lee", description: "Dinner", preview: "@Kai hi"))
        #expect(comment.title == "New Mention")
        #expect(comment.text == "Sam mentioned you on \"Dinner\": @Kai hi")
        let chat = NotificationRenderer.render(kind: "chat_mention", type: "chat_mention", message: "fallback",
            params: NotificationParams(sender: "Sam Lee", preview: "@Kai hi", groupName: "Trip"))
        #expect(chat.text == "Sam mentioned you in Trip: @Kai hi")
        let broken = NotificationRenderer.render(kind: "chat_mention", type: "chat_mention", message: "fallback",
            params: NotificationParams(sender: "Sam Lee", preview: "@Kai hi"))
        #expect(broken.text == "fallback" && broken.title == "New Mention")
    }

    @Test func chatMentionPushOpensTheChat() {
        let group = UUID()
        #expect(PushRoute.from(userInfo: ["type": "chat_mention", "group_id": group.uuidString]) == .chat(groupID: group))
        #expect(PushRoute.from(userInfo: ["type": "comment", "group_id": group.uuidString]) == .notifications)
    }
}

/// Reactions and mentions through the real models with fake services.
@MainActor
struct ReactionsMentionsModelTests {
    final class FakeReactions: @unchecked Sendable {
        struct Boom: Error {}
        var failAdd: Error?
        var failRemove = false
        private(set) var calls: [String] = []
        var service: ReactionService {
            ReactionService(
                add: { [self] id, emoji in calls.append("add \(id) \(emoji)"); if let failAdd { throw failAdd } },
                remove: { [self] id, _, emoji in calls.append("remove \(id) \(emoji)"); if failRemove { throw Boom() } })
        }
    }

    nonisolated static let sam = MentionCandidate(userID: UUID(), fullName: "Sam Lee", username: "slee")
    nonisolated static let directory = MentionDirectory(isDirect: false, candidates: [sam])

    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    @Test func commentReactionToggleAndRevert() async {
        let fake = CommentsModelTests.Fake()
        fake.rows = [CommentsModelTests.comment(1, "hi")]
        let reactions = FakeReactions()
        let me = UUID()
        let model = CommentsModel(expenseID: 1, me: me, service: fake.service, reactionService: reactions.service)
        await model.load()
        await model.toggleReaction(.thumbsUp, on: model.comments[0])
        #expect(model.chips(model.comments[0]).map(\.mine) == [true])
        reactions.failRemove = true
        await model.toggleReaction(.thumbsUp, on: model.comments[0])
        #expect(model.chips(model.comments[0]).map(\.count) == [1])     // reverted
        #expect(model.actionError == "Couldn't update your reaction.")
        #expect(reactions.calls == ["add 1 👍", "remove 1 👍"])
    }

    @Test func commentMentionsAreSentResolved() async {
        let fake = CommentsModelTests.Fake()
        let model = CommentsModel(expenseID: 1, groupID: UUID(), me: UUID(), service: fake.service,
                                  loadDirectory: { _, _ in Self.directory })
        await model.load()
        await settle()
        model.draft = "thanks @s"
        #expect(model.suggestions == [Self.sam])
        model.pickMention(Self.sam)
        #expect(model.draft == "thanks @Sam ")
        #expect(model.suggestions.isEmpty)
        model.draft += "you rock"
        await model.send()
        #expect(fake.insertMentions == [[Self.sam.userID]])
        #expect(model.picks.isEmpty)
        // a removed "@Sam" is not sent
        model.draft = "@s"; model.pickMention(Self.sam); model.draft = "never mind"
        await model.send()
        #expect(fake.insertMentions.last == [])
    }

    @Test func chatReactionsComeFromThePageAndRealtime() async {
        let fake = ChatModelTests.Fake()
        fake.server = [ChatTests.msg(1, by: ChatTests.ben, body: "hi")]
        fake.server[0].reactions = [Reaction(userID: ChatTests.ben, emoji: "🎉")]
        let reactions = FakeReactions()
        let m = ChatModel(groupID: ChatTests.group, me: ChatTests.ana, service: fake.service, reactionService: reactions.service)
        await m.load()
        #expect(m.chips(m.messages[0]).map(\.count) == [1])
        m.applyReaction(Reaction(userID: UUID(), emoji: "🎉"), to: 1, added: true)
        #expect(m.chips(m.messages[0]).map(\.count) == [2])
        m.applyReaction(Reaction(userID: UUID(), emoji: "🎉"), to: 99, added: true)   // not loaded: ignored
        reactions.failAdd = PostgrestError(code: "23505", message: "duplicate")
        await m.toggleReaction(.party, on: m.messages[0])
        #expect(m.chips(m.messages[0]).first?.mine == true)                       // duplicate = success
        #expect(m.actionError == nil)
        // a soft delete clears them
        await m.receive(ChatMessage(id: 1, groupID: ChatTests.group, authorID: ChatTests.ben, body: "",
                                    createdAt: m.messages[0].createdAt, editedAt: nil, deletedAt: .now))
        #expect(m.chips(m.messages[0]).isEmpty)
        #expect(m.reactions[1] == nil)
    }

    @Test func chatMentionsTravelWithThePendingMessage() async {
        let fake = ChatModelTests.Fake()
        let m = ChatModel(groupID: ChatTests.group, me: ChatTests.ana, service: fake.service,
                          loadDirectory: { _, _ in Self.directory })
        await m.load()
        await settle()
        m.draft = "@sl"
        m.pickMention(Self.sam)
        m.draft += "lunch?"
        await m.send()
        #expect(fake.sendBodies == ["@Sam lunch?"])
        #expect(fake.sendMentions == [[Self.sam.userID]])
    }

    @Test func directChatsOfferNoSuggestions() async {
        let fake = ChatModelTests.Fake()
        let m = ChatModel(groupID: ChatTests.group, me: ChatTests.ana, service: fake.service,
                          loadDirectory: { _, _ in MentionDirectory(isDirect: true, candidates: [Self.sam]) })
        await m.load()
        await settle()
        m.draft = "@s"
        #expect(m.suggestions.isEmpty)
    }
}
