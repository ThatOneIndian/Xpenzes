import Foundation
import Testing
import UIKit
@testable import Xpenzes

/// specs/chat-photos.md: sizes (fixture), preparing, sending, captions, clean-up and the image store.
@MainActor
@Suite("Chat photos")
struct ChatPhotoTests {
    typealias T = ChatTests

    // MARK: Sizes

    private struct Fixture: Decodable {
        struct Size: Decodable { let width: Int; let height: Int }
        struct Case: Decodable { let width: Int; let height: Int; let expected: Size }
        let uploadSize: [Case], displaySize: [Case]
    }

    @Test func sizesMatchTheFixture() throws {
        let fixture = try Fixtures.decode(Fixture.self, from: "chatPhoto.json")
        for c in fixture.uploadSize {
            #expect(ChatPhoto.uploadSize(width: c.width, height: c.height) == .init(width: c.expected.width, height: c.expected.height))
        }
        for c in fixture.displaySize {
            #expect(ChatPhoto.displaySize(width: c.width, height: c.height) == .init(width: c.expected.width, height: c.expected.height))
        }
    }

    nonisolated private static func image(_ width: Int, _ height: Int, orientation: UIImage.Orientation = .up) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let base = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return UIImage(cgImage: base.cgImage!, scale: 1, orientation: orientation)
    }

    @Test func preparedPhotoIsUprightAndScaled() async throws {
        // Stored 3200x2400, displayed rotated: 2400x3200.
        let draft = try #require(await ChatPhoto.prepare(Self.image(3200, 2400, orientation: .right)))
        #expect(draft.width == 1200 && draft.height == 1600)
        let decoded = try #require(UIImage(data: draft.jpeg)?.cgImage)
        #expect(decoded.width == 1200 && decoded.height == 1600)
        #expect(draft.jpeg.count < 5 * 1024 * 1024)
    }

    @Test func dataThatIsNotAnImageIsRejected() async {
        #expect(await ChatPhoto.prepare(Data("hello".utf8)) == nil)
    }

    @Test func pathIsLowercaseGroupAuthorFile() {
        let path = ChatPhoto.newPath(groupID: T.group, authorID: T.ana)
        #expect(path.hasPrefix("\(T.group.uuidString.lowercased())/\(T.ana.uuidString.lowercased())/"))
        #expect(path.hasSuffix(".jpg") && path == path.lowercased())
    }

    // MARK: Decoding

    @Test func realtimeRecordCarriesThePhoto() throws {
        let message = try #require(ChatModel.decode([
            "id": 7, "group_id": .string(T.group.uuidString), "author_id": .string(T.ana.uuidString), "body": "",
            "created_at": "2026-12-22T10:00:00.123456+00:00", "edited_at": .null, "deleted_at": .null, "mentions": [],
            "photo_path": "g/a/f.jpg", "photo_width": 1600, "photo_height": 1200,
        ]))
        #expect(message.photo == ChatPhotoRef(path: "g/a/f.jpg", width: 1600, height: 1200))
        #expect(T.msg(1).photo == nil)
    }

    // MARK: Model

    final class Fake: @unchecked Sendable {
        struct Boom: Error {}
        private let lock = NSLock()
        private var _log: [String] = [], _paths: [String] = [], _cleanUps = 0
        var log: [String] { lock.withLock { _log } }
        var paths: [String] { lock.withLock { _paths } }
        var cleanUps: Int { lock.withLock { _cleanUps } }
        var failUpload = false, failInsert = false

        private func row(_ id: Int, _ body: String, _ photo: ChatPhotoRef?, deleted: Bool = false) -> ChatMessage {
            var m = T.msg(id, at: T.date(2026, 12, 22).addingTimeInterval(Double(id)), body: body, deleted: deleted)
            m.photoPath = photo?.path; m.photoWidth = photo?.width; m.photoHeight = photo?.height
            return m
        }

        var service: ChatService {
            ChatService(
                page: { _, _, _ in [] },
                send: { [self] _, body, _ in lock.withLock { _log.append("text \(body)") }; return row(100 + log.count, body, nil) },
                edit: { [self] id, body, _ in row(id, body, ChatPhotoRef(path: paths[0], width: 40, height: 30)) },
                delete: { [self] id in row(id, "", nil, deleted: true) },
                unread: { [] }, markRead: { _ in }, setMuted: { _, muted in muted }, setOpen: { _, _ in }, profileName: { _ in nil },
                uploadPhoto: { [self] path, _ in
                    lock.withLock { _log.append("upload"); _paths.append(path) }
                    if failUpload { throw Boom() }
                },
                sendPhoto: { [self] _, body, _, photo in
                    lock.withLock { _log.append("photo \(body)") }
                    if failInsert { throw Boom() }
                    return row(100 + log.count, body, photo)
                },
                cleanUpPhotos: { [self] in lock.withLock { _cleanUps += 1 } })
        }
    }

    private func modelWithPhoto(_ fake: Fake) async -> ChatModel {
        let m = ChatModel(groupID: T.group, me: T.ana, service: fake.service)
        await m.load()
        #expect(await m.attachPhoto { await ChatPhoto.prepare(Self.image(40, 30)) })
        return m
    }

    @Test func photoWithoutTextCanBeSent() async throws {
        let fake = Fake(), m = await modelWithPhoto(fake)
        #expect(m.canSend)
        await m.send()
        #expect(fake.log == ["upload", "photo "])
        #expect(m.pending.isEmpty && m.draftPhoto == nil && !m.canSend)
        #expect(m.messages.first?.photo == ChatPhotoRef(path: fake.paths[0], width: 40, height: 30))
        #expect(ChatPhotoStore.shared.cached(fake.paths[0]) != nil) // not downloaded again
    }

    @Test func removingThePhotoDisablesSend() async {
        let m = await modelWithPhoto(Fake())
        m.removePhoto()
        #expect(!m.canSend)
    }

    @Test func tooLongCaptionBlocksSend() async {
        let m = await modelWithPhoto(Fake())
        m.draft = String(repeating: "a", count: 2001)
        #expect(!m.canSend)
    }

    @Test func unreadablePhotoIsReported() async {
        let m = ChatModel(groupID: T.group, me: T.ana, service: Fake().service)
        #expect(await m.attachPhoto { nil } == false)
        #expect(m.draftPhoto == nil && !m.isPreparingPhoto)
    }

    @Test func textTypedAfterAPhotoArrivesAfterIt() async {
        let fake = Fake(), m = await modelWithPhoto(fake)
        m.draft = "Lunch!"
        async let photo: Void = m.send()
        #expect(await Wait.until { m.pending.count == 1 || !m.messages.isEmpty })
        m.draft = "yum"
        await m.send()
        await photo
        #expect(fake.log == ["upload", "photo Lunch!", "text yum"])
    }

    @Test func retryAfterAFailedUploadUsesANewFile() async throws {
        let fake = Fake(), m = await modelWithPhoto(fake)
        fake.failUpload = true
        await m.send()
        #expect(m.pending.first?.status == .failed(rateLimited: false))
        fake.failUpload = false
        await m.retry(try #require(m.pending.first).localID)
        #expect(m.pending.isEmpty && fake.paths.count == 2 && fake.paths[0] != fake.paths[1])
    }

    @Test func retryAfterAFailedInsertReusesTheFile() async throws {
        let fake = Fake(), m = await modelWithPhoto(fake)
        fake.failInsert = true
        await m.send()
        #expect(m.pending.first?.uploadedPath == fake.paths[0])
        fake.failInsert = false
        await m.retry(try #require(m.pending.first).localID)
        #expect(m.pending.isEmpty && fake.log == ["upload", "photo ", "photo "])
    }

    @Test func echoMatchesByFileNotByText() {
        var photo = PendingMessage(localID: UUID(), body: "", photo: ChatPhotoDraft(jpeg: Data(), width: 1, height: 1))
        photo.uploadedPath = "p1"
        var message = T.msg(1, body: "")
        message.photoPath = "p1"
        #expect(ChatLogic.isEcho(message, of: photo))
        message.photoPath = "p2"
        #expect(!ChatLogic.isEcho(message, of: photo))
        let text = PendingMessage(localID: UUID(), body: "hi")
        #expect(ChatLogic.isEcho(T.msg(2, body: "hi"), of: text))
        photo.uploadedPath = nil
        #expect(!ChatLogic.isEcho(T.msg(3, body: ""), of: photo))
    }

    @Test func captionCanBeEmptiedButNotThePlainText() async throws {
        let fake = Fake(), m = await modelWithPhoto(fake)
        m.draft = "Lunch!"
        await m.send()
        m.beginEdit(try #require(m.messages.first))
        m.draft = ""
        #expect(m.canSend)
        await m.send()
        #expect(m.editing == nil && m.messages.first?.body == "" && m.messages.first?.photo != nil)
        m.draft = "plain"
        await m.send()
        m.beginEdit(try #require(m.messages.last))
        m.draft = " "
        #expect(!m.canSend)
    }

    @Test func deletingAPhotoMessageRemovesItsFile() async throws {
        let fake = Fake(), m = await modelWithPhoto(fake)
        await m.send()
        await m.delete(try #require(m.messages.first))
        #expect(m.messages.first?.isDeleted == true && m.messages.first?.photo == nil)
        #expect(await Wait.until { fake.cleanUps == 1 })
    }

    // MARK: Store

    @Test func storeDownloadsOnceAndRecoversFromFailure() async throws {
        final class Source: @unchecked Sendable { var calls = 0; var fail = true }
        let source = Source()
        let jpeg = Self.image(20, 10).jpegData(compressionQuality: 0.7)!
        let store = ChatPhotoStore { _ in
            source.calls += 1
            if source.fail { throw Fake.Boom() }
            return jpeg
        }
        await #expect(throws: Fake.Boom.self) { _ = try await store.image("a") }
        source.fail = false
        async let first = store.image("a")
        async let second = store.image("a")
        _ = try await (first, second)
        _ = try await store.image("a")
        #expect(source.calls == 2)
    }
}
