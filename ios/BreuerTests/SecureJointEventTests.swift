import Foundation
import XCTest
@testable import Breuer

/// docs/CLIENT-PROTOCOL.md section 8 end to end: two families linked to one
/// event, with its schedule, encrypted feed and chat.
final class SecureJointEventTests: XCTestCase {
    private let alice = "aaaaaaaa-0000-4000-8000-000000000001"   // admin, family A
    private let ann = "aaaaaaaa-0000-4000-8000-000000000011"     // adult, family A
    private let bob = "bbbbbbbb-0000-4000-8000-000000000002"     // admin, family B
    private let ben = "bbbbbbbb-0000-4000-8000-000000000012"     // adult, family B
    private let familyA = "fa000000-0000-4000-8000-000000000001"
    private let familyB = "fb000000-0000-4000-8000-000000000002"

    private func phone(_ user: String, _ backend: FakeBackend) async throws -> TestPhone {
        let phone = TestPhone(user: user, backend: backend)
        _ = try await phone.core.start()
        try await phone.core.confirmRecoveryCodeWritten()
        return phone
    }

    func testJointEventAcrossTwoFamilies() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(familyA, members: [alice, ann], admins: [alice], name: "Breuer")
        _ = await backend.createFamily(familyB, members: [bob, ben], admins: [bob], name: "Klein")
        let alice1 = try await phone(alice, backend)
        let ann1 = try await phone(ann, backend)
        let bob1 = try await phone(bob, backend)
        let ben1 = try await phone(ben, backend)

        // Only admins create events; Alice does, and invites family B.
        do {
            _ = try await ann1.events.createJointEvent(familyId: familyA, title: "Not allowed")
            XCTFail("adults cannot create joint events")
        } catch {}
        let eventId = try await alice1.events.createJointEvent(familyId: familyA, title: "Chaim and Rivky's wedding")
        let code = try await alice1.events.createJointEventLink(eventId: eventId)
        XCTAssertEqual(JointEventRules.sanitizeLinkCode(code.lowercased()), code)
        do {
            _ = try await ben1.events.acceptJointEventLink(code: code, familyId: familyB)
            XCTFail("only an admin of the family being linked accepts")
        } catch {}
        let accepted = try await bob1.events.acceptJointEventLink(code: code, familyId: familyB)
        XCTAssertEqual(accepted, eventId)

        // Both families see it; Ben and Ann join; Bob does not.
        let benEvents = try await ben1.events.jointEvents()
        let event = try XCTUnwrap(benEvents.first { $0.id == eventId })
        XCTAssertEqual(Set(event.familyIds), [familyA, familyB])
        XCTAssertEqual(event.familyNames, [familyA: "Breuer", familyB: "Klein"],
                       "people who can see the event read the linked families' names")
        XCTAssertEqual(JointEventRules.familiesText(event, ownNames: [familyB: "Klein"], unknown: "?",
                                                    and: { "\($0) and \($1)" }), "Breuer and Klein")
        let benAccess = JointEventAccess(event: event, isMember: false, myRoles: [familyB: .adult])
        XCTAssertTrue(benAccess.canJoin)
        XCTAssertFalse(benAccess.canEditSchedule)
        try await ben1.events.joinJointEvent(eventId: eventId)
        try await ann1.events.joinJointEvent(eventId: eventId)
        let members = try await alice1.events.jointEventMembers(eventId: eventId)
        XCTAssertEqual(Set(members), [alice, ann, ben])

        // The combined feed: founded by Alice, Ann's and Ben's phones added.
        let groups = try await alice1.core.jointEventGroups(eventId: eventId)
        let feed = try XCTUnwrap(groups.feed)
        let chat = try XCTUnwrap(groups.chat)
        let bobGroups = try await bob1.core.jointEventGroups(eventId: eventId)
        XCTAssertNil(bobGroups.feed, "not joined: no access to the event's groups")
        _ = try await alice1.core.syncGroup(id: feed)
        let benFeedState = try await ben1.core.syncGroup(id: feed)
        XCTAssertEqual(benFeedState, .ready)

        let photo = PreparedImage(full: Data(repeating: 9, count: 3000), width: 2048, height: 1365,
                                  thumbnail: Data(repeating: 8, count: 300), thumbnailWidth: 400, thumbnailHeight: 267)
        _ = try await alice1.core.publish(groupId: feed, body: "The chuppah is at 6", images: [photo])
        try await ben1.core.messageArrived(groupId: feed)
        let benPosts = try await ben1.store.posts(groupId: feed, before: nil, limit: 10)
        XCTAssertEqual(benPosts.map(\.payload.body), ["The chuppah is at 6"])
        XCTAssertEqual(benPosts.first?.senderUser, alice)
        let full = try XCTUnwrap(benPosts.first?.payload.fullImage)
        let decrypted = try await ben1.core.attachmentData(full, groupId: feed)
        XCTAssertEqual(decrypted, Data(repeating: 9, count: 3000))

        // Cross-family the other way, and Ann (family A) reads Ben (family B).
        _ = try await ben1.core.publish(groupId: feed, body: "Mazel tov from family B", images: [])
        _ = try await ann1.core.syncGroup(id: feed)
        let annPosts = try await ann1.store.posts(groupId: feed, before: nil, limit: 10)
        XCTAssertTrue(annPosts.contains { $0.payload.body == "Mazel tov from family B" && $0.senderUser == ben })

        // The event chat (chat format, phones only).
        _ = try await alice1.core.syncGroup(id: chat)
        _ = try await ben1.core.syncGroup(id: chat)
        _ = try await ben1.core.sendChat(groupId: chat, body: "Who brings the flowers?", images: [], replyTo: nil)
        try await alice1.core.messageArrived(groupId: chat)
        let aliceChat = try await alice1.store.chatMessages(groupId: chat, beforeId: nil, limit: 5)
        XCTAssertEqual(aliceChat.first?.payload?.body, "Who brings the flowers?")
        do {
            try await alice1.core.setChatTitle(groupId: chat, title: "Renamed")
            XCTFail("an event chat has no title of its own")
        } catch {}

        // Sharing an active event lets Alice and Ben chat directly.
        let direct = try await alice1.core.createChat(with: [ben], isDirect: true)
        XCTAssertTrue(direct.isDirect)

        // The schedule: adult or admin members edit it.
        let start = TestDates.date(2027, 6, 13, hour: 18)
        try await ben1.events.addScheduleItem(eventId: eventId, ScheduleItemDraft(
            title: "Chuppah", startsAt: start, endsAt: nil, location: "Hall", notes: ""))
        try await alice1.events.addScheduleItem(eventId: eventId, ScheduleItemDraft(
            title: "Seudah", startsAt: start.addingTimeInterval(7200), endsAt: start.addingTimeInterval(14400),
            location: "Hall", notes: ""))
        do {
            try await bob1.events.addScheduleItem(eventId: eventId, ScheduleItemDraft(
                title: "Not a member", startsAt: start, endsAt: nil, location: "", notes: ""))
            XCTFail("only members edit the schedule")
        } catch {}
        let schedule = try await bob1.events.schedule(eventId: eventId)
        XCTAssertEqual(schedule.map(\.title), ["Chuppah", "Seudah"], "linked families can read it")
        let days = ScheduleGrouping.groupByDay(schedule, calendar: TestDates.gregorianUTC)
        XCTAssertEqual(days.count, 1)

        // Bob (admin of a linked family) archives it: read-only.
        let bobAccess = JointEventAccess(event: event, isMember: false, myRoles: [familyB: .admin])
        XCTAssertTrue(bobAccess.canArchive)
        XCTAssertTrue(bobAccess.canRemoveMembers)
        try await bob1.events.archiveJointEvent(eventId: eventId)
        do {
            _ = try await alice1.core.publish(groupId: feed, body: "After the event", images: [])
            XCTFail("archived events are read-only")
        } catch {}
        do {
            try await ben1.events.addScheduleItem(eventId: eventId, ScheduleItemDraft(
                title: "Late", startsAt: start, endsAt: nil, location: "", notes: ""))
            XCTFail("archived events are read-only")
        } catch {}
        let archived = try await XCTUnwrapAsync(try await alice1.events.jointEvents().first { $0.id == eventId })
        XCTAssertTrue(archived.isArchived)
        let archivedAccess = JointEventAccess(event: archived, isMember: true, myRoles: [familyA: .admin])
        XCTAssertFalse(archivedAccess.canPost)
        XCTAssertFalse(archivedAccess.canEditSchedule)
        // Earlier posts stay readable.
        let stillThere = try await ben1.store.posts(groupId: feed, before: nil, limit: 10)
        XCTAssertEqual(stillThere.count, 2)

        // The server never saw the posts or the photo.
        for blob in await backend.ciphertexts() {
            XCTAssertNil(blob.range(of: Data("chuppah".utf8)))
            XCTAssertNil(blob.range(of: Data("flowers".utf8)))
            XCTAssertNotEqual(blob, Data(repeating: 9, count: 3000))
        }
    }

    /// Admins of a linked family delete other people's event posts and their
    /// photos (`is_group_family_admin`); other members only their own.
    func testLinkedFamilyAdminsModerateTheEventFeed() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(familyA, members: [alice, ann], admins: [alice])
        _ = await backend.createFamily(familyB, members: [bob, ben], admins: [bob])
        let alice1 = try await phone(alice, backend)
        let ann1 = try await phone(ann, backend)
        let bob1 = try await phone(bob, backend)
        let ben1 = try await phone(ben, backend)
        let eventId = try await alice1.events.createJointEvent(familyId: familyA, title: "Vort")
        let code = try await alice1.events.createJointEventLink(eventId: eventId)
        _ = try await bob1.events.acceptJointEventLink(code: code, familyId: familyB)
        try await ann1.events.joinJointEvent(eventId: eventId)
        try await ben1.events.joinJointEvent(eventId: eventId)
        let groups = try await alice1.core.jointEventGroups(eventId: eventId)
        let feed = try XCTUnwrap(groups.feed)
        let chat = try XCTUnwrap(groups.chat)
        for member in [alice1, ann1, ben1] {
            _ = try await member.core.syncGroup(id: feed)
            _ = try await member.core.syncGroup(id: chat)
        }

        let photo = PreparedImage(full: Data(repeating: 4, count: 2000), width: 2048, height: 1365,
                                  thumbnail: Data(repeating: 3, count: 200), thumbnailWidth: 400, thumbnailHeight: 267)
        _ = try await ben1.core.publish(groupId: feed, body: "Not for this feed", images: [photo])
        let mediaBefore = await backend.media.count
        XCTAssertEqual(mediaBefore, 2)
        try await ann1.core.messageArrived(groupId: feed)
        try await alice1.core.messageArrived(groupId: feed)

        // Ann is an adult in family A: not hers to delete.
        let annCopy = try await XCTUnwrapAsync(try await ann1.store.posts(groupId: feed, before: nil, limit: 5).first)
        do {
            try await ann1.core.deletePost(annCopy)
            XCTFail("only the sender or an admin of a linked family deletes")
        } catch {}
        let mediaAfterAnn = await backend.media.count
        XCTAssertEqual(mediaAfterAnn, 2)

        // Alice, admin of family A, removes Ben's (family B) post and photos.
        let aliceCopy = try await XCTUnwrapAsync(try await alice1.store.posts(groupId: feed, before: nil, limit: 5).first)
        try await alice1.core.deletePost(aliceCopy)
        let mediaAfterAlice = await backend.media.count
        XCTAssertEqual(mediaAfterAlice, 0)
        let benLoaded = try await ben1.store.posts(groupId: feed, before: nil, limit: 5)
        try await ben1.core.checkDeletions(groupId: feed, posts: benLoaded)
        let benAfter = try await ben1.store.posts(groupId: feed, before: nil, limit: 5)
        XCTAssertTrue(benAfter.isEmpty)

        // The rule is for the event feed only, not the event chat.
        let sent = try await ben1.core.sendChat(groupId: chat, body: "Hello", images: [], replyTo: nil)
        do {
            try await alice1.events.deleteMessage(id: sent.messageId)
            XCTFail("admins do not delete other people's event chat messages")
        } catch {}
        try await ben1.events.deleteMessage(id: sent.messageId)
    }

    func testRemovedEventMemberLosesTheFeed() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(familyA, members: [alice, ann], admins: [alice])
        let alice1 = try await phone(alice, backend)
        let ann1 = try await phone(ann, backend)
        let eventId = try await alice1.events.createJointEvent(familyId: familyA, title: "Sheva brachos")
        try await ann1.events.joinJointEvent(eventId: eventId)
        let feed = try await XCTUnwrapAsync(try await alice1.core.jointEventGroups(eventId: eventId).feed)
        _ = try await alice1.core.syncGroup(id: feed)
        _ = try await ann1.core.syncGroup(id: feed)

        try await alice1.events.removeJointEventMember(eventId: eventId, userId: ann)
        await alice1.core.membershipMayHaveChanged(groupId: feed)
        let devices = try await alice1.core.memberDevices(groupId: feed)
        XCTAssertFalse(devices.contains { $0.userId == ann })
        _ = try await alice1.core.publish(groupId: feed, body: "After Ann left", images: [])
        try? await ann1.core.messageArrived(groupId: feed)
        let annPosts = try await ann1.store.posts(groupId: feed, before: nil, limit: 10)
        XCTAssertTrue(annPosts.isEmpty)
    }
}
