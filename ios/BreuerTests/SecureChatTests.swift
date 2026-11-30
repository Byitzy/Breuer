import Foundation
import XCTest
@testable import Breuer

/// docs/CLIENT-PROTOCOL.md section 7 end to end: phones on the real crypto
/// core and an in-memory server.
final class SecureChatTests: XCTestCase {
    private let alice = "aaaaaaaa-0000-4000-8000-000000000001"
    private let bob = "bbbbbbbb-0000-4000-8000-000000000002"
    private let carol = "cccccccc-0000-4000-8000-000000000003"
    private let dave = "dddddddd-0000-4000-8000-000000000004"
    private let eve = "eeeeeeee-0000-4000-8000-000000000005"
    private let family = "ffffffff-0000-4000-8000-000000000006"

    private func phone(_ user: String, _ backend: FakeBackend) async throws -> TestPhone {
        let phone = TestPhone(user: user, backend: backend)
        _ = try await phone.core.start()
        try await phone.core.confirmRecoveryCodeWritten()
        return phone
    }

    private func image(_ seed: UInt8) -> PreparedImage {
        PreparedImage(full: Data(repeating: seed, count: 4000), width: 2048, height: 1536,
                      thumbnail: Data(repeating: seed &+ 1, count: 400), thumbnailWidth: 400, thumbnailHeight: 300)
    }

    private func chats(_ phone: TestPhone, _ backend: FakeBackend) async throws -> [ChatRecord] {
        try await FakeServer(backend: backend, user: phone.user).chats()
    }

    /// Syncs every chat of `phone` and returns the summaries.
    private func refresh(_ phone: TestPhone, _ backend: FakeBackend) async throws -> [ChatSummary] {
        let list = try await chats(phone, backend)
        await phone.core.syncChats(list)
        return try await phone.core.chatSummaries(list)
    }

    func testDirectChatIsUniquePerPair() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob, carol])
        let alice1 = try await phone(alice, backend)
        let bob1 = try await phone(bob, backend)

        let first = try await alice1.core.createChat(with: [bob], isDirect: true)
        let again = try await alice1.core.createChat(with: [bob], isDirect: true)
        let fromBob = try await bob1.core.createChat(with: [alice], isDirect: true)
        XCTAssertEqual(first.id, again.id)
        XCTAssertEqual(first.id, fromBob.id)
        XCTAssertEqual(first.groupId, fromBob.groupId)
        let count = await backend.chatCount()
        XCTAssertEqual(count, 1, "one direct chat per pair")
        // A group chat with the same person is a different chat.
        let group = try await alice1.core.createChat(with: [bob], isDirect: false)
        XCTAssertNotEqual(group.id, first.id)

        // Messages both ways, with a reply.
        let hello = try await alice1.core.sendChat(groupId: first.groupId, body: "Are you coming Shabbos?",
                                                   images: [], replyTo: nil)
        var bobList = try await refresh(bob1, backend)
        let direct = try XCTUnwrap(bobList.first { $0.chat.id == first.id })
        XCTAssertTrue(direct.chat.isDirect)
        XCTAssertNil(direct.title, "direct chats have no title")
        XCTAssertEqual(direct.lastMessage?.payload?.body, "Are you coming Shabbos?")
        XCTAssertEqual(direct.lastMessage?.senderUser, alice)
        XCTAssertEqual(direct.unread, 1)
        XCTAssertEqual(ChatRules.otherMembers(of: direct.chat, me: bob), [alice])

        try await bob1.core.markChatRead(groupId: first.groupId)
        _ = try await bob1.core.sendChat(groupId: first.groupId, body: "Yes, with the kids",
                                         images: [], replyTo: hello.payload?.id)
        bobList = try await refresh(bob1, backend)
        XCTAssertEqual(bobList.first { $0.chat.id == first.id }?.unread, 0, "own messages are not unread")

        let aliceList = try await refresh(alice1, backend)
        let aliceDirect = try XCTUnwrap(aliceList.first { $0.chat.id == first.id })
        XCTAssertEqual(aliceDirect.unread, 1)
        let answer = try XCTUnwrap(aliceDirect.lastMessage?.payload)
        XCTAssertEqual(answer.body, "Yes, with the kids")
        XCTAssertEqual(answer.replyTo, hello.payload?.id)
        let quoted = try await alice1.store.chatMessage(groupId: first.groupId, payloadId: try XCTUnwrap(answer.replyTo))
        XCTAssertEqual(quoted?.payload?.body, "Are you coming Shabbos?")
    }

    func testThreePersonGroupChat() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob, carol, dave])
        let alice1 = try await phone(alice, backend)
        let bob1 = try await phone(bob, backend)
        let carol1 = try await phone(carol, backend)
        let dave1 = try await phone(dave, backend)

        let chat = try await alice1.core.createChat(with: [bob, carol], isDirect: false, title: "Cousins")
        XCTAssertFalse(chat.isDirect)
        let sent = try await alice1.core.sendChat(groupId: chat.groupId, body: "Photos from the bar mitzvah",
                                                  images: [image(5)], replyTo: nil)
        XCTAssertEqual(sent.payload?.attachments.count, 2)

        for member in [bob1, carol1] {
            let list = try await refresh(member, backend)
            let summary = try XCTUnwrap(list.first { $0.chat.id == chat.id })
            XCTAssertEqual(summary.title, "Cousins")
            XCTAssertEqual(summary.chat.memberIds, [alice, bob, carol].sorted())
            let message = try XCTUnwrap(summary.lastMessage?.payload)
            XCTAssertEqual(message.body, "Photos from the bar mitzvah")
            let photo = try await member.core.attachmentData(try XCTUnwrap(message.fullImage), groupId: chat.groupId)
            XCTAssertEqual(photo, Data(repeating: 5, count: 4000))
        }

        // Anyone can rename; the newest title wins.
        try await carol1.core.setChatTitle(groupId: chat.groupId, title: "  Cousins\n club ")
        let renamed = try await refresh(bob1, backend).first { $0.chat.id == chat.id }
        XCTAssertEqual(renamed?.title, "Cousins club")

        // Carol leaves; the others' devices remove hers.
        try await carol1.core.leaveChat(chat)
        await alice1.core.membershipMayHaveChanged(groupId: chat.groupId)
        let devices = try await alice1.core.memberDevices(groupId: chat.groupId)
        XCTAssertFalse(devices.contains { $0.userId == carol })
        _ = try await alice1.core.sendChat(groupId: chat.groupId, body: "Without Carol", images: [], replyTo: nil)
        try? await carol1.core.messageArrived(groupId: chat.groupId)
        let carolMessages = try await carol1.store.chatMessages(groupId: chat.groupId, beforeId: nil, limit: 10)
        XCTAssertFalse(carolMessages.contains { $0.payload?.body == "Without Carol" })
        let carolChats = try await chats(carol1, backend)
        XCTAssertTrue(carolChats.isEmpty)

        // Dave is added: he reads what comes next, not what came before.
        let bobChat = try await XCTUnwrapAsync(try await chats(bob1, backend).first { $0.id == chat.id })
        try await bob1.core.addChatMember(dave, to: bobChat)
        _ = try await refresh(dave1, backend)
        _ = try await bob1.core.sendChat(groupId: chat.groupId, body: "Welcome Dave", images: [], replyTo: nil)
        let daveList = try await refresh(dave1, backend)
        let daveSummary = try XCTUnwrap(daveList.first { $0.chat.id == chat.id })
        XCTAssertEqual(daveSummary.lastMessage?.payload?.body, "Welcome Dave")
        XCTAssertEqual(daveSummary.title, "Cousins club", "the adding phone sends the title again")
        let daveAll = try await dave1.store.chatMessages(groupId: chat.groupId, beforeId: nil, limit: 10)
        XCTAssertEqual(daveAll.compactMap(\.payload?.body), ["Welcome Dave"])

        // Bob saw everything in order.
        _ = try await refresh(bob1, backend)
        let bobAll = try await bob1.store.chatMessages(groupId: chat.groupId, beforeId: nil, limit: 10)
        XCTAssertEqual(bobAll.compactMap(\.payload?.body),
                       ["Welcome Dave", "Without Carol", "Photos from the bar mitzvah"])

        // The server never sees plaintext: bodies, titles, photos.
        for blob in await backend.ciphertexts() {
            for secret in ["bar mitzvah", "Cousins", "Without Carol", "Welcome Dave"] {
                XCTAssertNil(blob.range(of: Data(secret.utf8)), secret)
            }
            XCTAssertNotEqual(blob, Data(repeating: 5, count: 4000))
        }
    }

    func testChatsOnlyWithPeopleYouShareAFamilyWith() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob])
        _ = await backend.createFamily("99999999-0000-4000-8000-000000000009", members: [eve])
        let alice1 = try await phone(alice, backend)
        do {
            _ = try await alice1.core.createChat(with: [eve], isDirect: true)
            XCTFail("Alice shares no family or event with Eve")
        } catch {}
        let count = await backend.chatCount()
        XCTAssertEqual(count, 0)
    }

    func testChatHistoryComesBackFromTheBackup() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob])
        let alice1 = TestPhone(user: alice, backend: backend)
        _ = try await alice1.core.start()
        let code = try await XCTUnwrapAsync(await alice1.core.recoveryCodeToShow)
        try await alice1.core.confirmRecoveryCodeWritten()
        let bob1 = try await phone(bob, backend)

        let chat = try await alice1.core.createChat(with: [bob], isDirect: false, title: "Plans")
        _ = try await refresh(bob1, backend)
        _ = try await bob1.core.sendChat(groupId: chat.groupId, body: "Sunday works", images: [], replyTo: nil)
        _ = try await refresh(alice1, backend)
        try await alice1.core.flushBackupIfNeeded()

        let alice2 = TestPhone(user: alice, backend: backend)
        _ = try await alice2.core.start()
        try await alice2.core.restore(recoveryCode: code)
        let restored = try await alice2.core.chatSummaries(try await chats(alice2, backend))
        XCTAssertEqual(restored.first?.title, "Plans")
        XCTAssertEqual(restored.first?.lastMessage?.payload?.body, "Sunday works")
        XCTAssertEqual(restored.first?.lastMessage?.fromBackup, true)
    }

    func testWebDevicesAreNeverAddedToChats() async throws {
        let backend = FakeBackend()
        let familyGroup = await backend.createFamily(family, members: [alice, bob])
        let alice1 = try await phone(alice, backend)
        let bob1 = TestPhone(user: bob, backend: backend)
        _ = try await bob1.core.start()
        let bobCode = try await XCTUnwrapAsync(await bob1.core.recoveryCodeToShow)
        try await bob1.core.confirmRecoveryCodeWritten()
        // Bob's browser, a trusted device (restored with his code).
        let bobWeb = TestPhone(user: bob, backend: backend, platform: .web)
        _ = try await bobWeb.core.start()
        try await bobWeb.core.restore(recoveryCode: bobCode)
        let webId = try await XCTUnwrapAsync(await bobWeb.core.deviceId)
        let webRow = await backend.devices[webId]
        XCTAssertEqual(webRow?.platform, "web")

        // The browser is in the family feed...
        _ = try await alice1.core.syncFamily(familyId: family)
        let familyDevices = try await alice1.core.memberDevices(groupId: familyGroup)
        XCTAssertTrue(familyDevices.contains { $0.deviceId == webId })

        // ...but never in a chat: not claimed, not welcomed, not a member.
        let chat = try await alice1.core.createChat(with: [bob], isDirect: true)
        _ = try await refresh(bob1, backend)
        let chatDevices = try await alice1.core.memberDevices(groupId: chat.groupId)
        XCTAssertTrue(chatDevices.contains { $0.userId == bob })
        XCTAssertFalse(chatDevices.contains { $0.deviceId == webId })
        let refused = await backend.refusedWebChatClaims
        XCTAssertEqual(refused, 0, "the app never asks for a web device's key package for a chat")
        let welcomes = await backend.welcomes(deviceId: webId)
        XCTAssertFalse(welcomes.contains { $0.groupId == chat.groupId })

        // The browser itself refuses chats.
        do {
            _ = try await bobWeb.core.syncGroup(id: chat.groupId)
            XCTFail("a web device does not join chat groups")
        } catch let error as SecureError {
            XCTAssertEqual(error, .groupUnavailable)
        }
        do {
            _ = try await bobWeb.core.sendChat(groupId: chat.groupId, body: "from the browser", images: [], replyTo: nil)
            XCTFail("a web device does not write to chats")
        } catch {}

        // Bob's phone reads Alice's message; reconciliation still leaves the browser out.
        _ = try await alice1.core.sendChat(groupId: chat.groupId, body: "Phones only", images: [], replyTo: nil)
        let bobList = try await refresh(bob1, backend)
        XCTAssertEqual(bobList.first?.lastMessage?.payload?.body, "Phones only")
        try await alice1.core.reconcile(groupId: chat.groupId, triggeredByChange: true, jitter: false)
        let after = try await alice1.core.memberDevices(groupId: chat.groupId)
        XCTAssertFalse(after.contains { $0.deviceId == webId })
    }
}
