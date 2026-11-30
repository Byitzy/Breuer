import Foundation
import XCTest
@testable import Breuer

/// docs/CLIENT-PROTOCOL.md section 9 end to end: who can read which tracker
/// entry, with the real crypto core and the server's row-level security.
final class SecureTermsTests: XCTestCase {
    private let alice = "aaaaaaaa-0000-4000-8000-000000000001"
    private let bob = "bbbbbbbb-0000-4000-8000-000000000002"
    private let carol = "cccccccc-0000-4000-8000-000000000003"
    private let dave = "dddddddd-0000-4000-8000-000000000004"
    private let family = "ffffffff-0000-4000-8000-000000000006"
    private var everyone: Set<String> { [alice, bob, carol, dave] }

    private func phone(_ user: String, _ backend: FakeBackend) async throws -> (TestPhone, String) {
        let phone = TestPhone(user: user, backend: backend)
        _ = try await phone.core.start()
        let code = try await XCTUnwrapAsync(await phone.core.recoveryCodeToShow)
        try await phone.core.confirmRecoveryCodeWritten()
        return (phone, code)
    }

    private func draft(_ subject: String, _ status: TermsStatus, _ note: String, _ audience: TermsAudience) -> TermsDraft {
        TermsDraft(subject: subject, status: status, note: note, since: "2026-09-14", audience: audience)
    }

    /// Notes of the entries `phone` can read, by entry id.
    private func readable(_ phone: TestPhone) async throws -> [String: String] {
        let entries = try await phone.core.termsEntries(familyId: family)
        return Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            entry.payload.map { (entry.id, $0.note) }
        })
    }

    func testTrackerVisibilityRules() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob, carol, dave], admins: [alice])
        let (alice1, aliceCode) = try await phone(alice, backend)
        let (bob1, _) = try await phone(bob, backend)
        let (carol1, _) = try await phone(carol, backend)
        let (dave1, _) = try await phone(dave, backend)
        for phone in [alice1, bob1, carol1, dave1] {
            _ = try await phone.core.syncFamily(familyId: family)
        }

        // Off by default; only admins switch it on.
        let off = try await alice1.core.termsTrackerEnabled(familyId: family)
        XCTAssertFalse(off)
        do {
            try await alice1.core.saveTermsEntry(familyId: family, draft: draft(bob, .great, "x", .onlyMe),
                                                 familyMembers: everyone)
            XCTFail("the tracker is off")
        } catch {}
        do {
            try await bob1.core.setTermsTracker(familyId: family, enabled: true)
            XCTFail("only admins switch it on")
        } catch {}
        try await alice1.core.setTermsTracker(familyId: family, enabled: true)

        // One entry per audience.
        let circleEntry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(bob, .great, "Bob helped with the move", .circle), familyMembers: everyone)
        let familyEntry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(carol, .notTalking, "Since the seder", .family), familyMembers: everyone)
        let selfEntry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(dave, .complicated, "Long story about Dave", .onlyMe), familyMembers: everyone)
        let pairEntry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(dave, .cool, "We should talk", .pair), familyMembers: everyone)
        do {
            try await alice1.core.saveTermsEntry(familyId: family, draft: draft(alice, .great, "me", .onlyMe),
                                                 familyMembers: everyone)
            XCTFail("an entry is about someone else")
        } catch let error as TermsError {
            XCTAssertEqual(error, .invalidSubject)
        }

        // The circle holds Bob only (his newest entry is great); Dave's newest is cool.
        let circle = try await XCTUnwrapAsync(await backend.circleGroup(user: alice, familyId: family))
        let circleMembers = await backend.groupMembers(groupId: circle.id)
        XCTAssertEqual(Set(circleMembers), [alice, bob])

        let aliceSees = try await readable(alice1)
        XCTAssertEqual(Set(aliceSees.keys), [circleEntry, familyEntry, selfEntry, pairEntry])
        XCTAssertEqual(aliceSees[selfEntry], "Long story about Dave")

        let bobSees = try await readable(bob1)
        XCTAssertEqual(Set(bobSees.keys), [circleEntry, familyEntry], "circle and family")
        XCTAssertEqual(bobSees[circleEntry], "Bob helped with the move")

        let carolEntries = try await carol1.core.termsEntries(familyId: family)
        XCTAssertEqual(carolEntries.map(\.id), [familyEntry], "not on the circle: the row is not even returned")
        XCTAssertEqual(carolEntries.first?.payload?.status, .notTalking)
        XCTAssertEqual(carolEntries.first?.payload?.subjectUser, carol)

        let daveSees = try await readable(dave1)
        XCTAssertEqual(Set(daveSees.keys), [familyEntry, pairEntry], "family and the pair, never the self entry")

        // "Shared with me" is what others wrote.
        let shared = TermsRules.sharedWithMe(try await bob1.core.termsEntries(familyId: family), me: bob)
        XCTAssertEqual(Set(shared.map(\.id)), [circleEntry, familyEntry])

        // The server never sees statuses, notes or subjects.
        for blob in await backend.ciphertexts() {
            for secret in ["Bob helped", "Since the seder", "Long story", "We should talk", "not_talking",
                           "complicated", carol, dave] {
                XCTAssertNil(blob.range(of: Data(secret.utf8)), secret)
            }
        }

        // Alice's new phone reads everything, the "only me" entry through the
        // terms_keys of her backup.
        let alice2 = TestPhone(user: alice, backend: backend)
        _ = try await alice2.core.start()
        try await alice2.core.restore(recoveryCode: aliceCode)
        let backupBlob = try await XCTUnwrapAsync(await backend.backups[alice]).blob
        let history = try BreuerCryptoToolkit().openBackup(backupKey: try BreuerCryptoToolkit()
            .backupKey(fromRecoveryCode: aliceCode), blob: backupBlob).history
        XCTAssertNotNil(FeedHistory.decode(history)?.termsKeys[selfEntry])
        let alice2Sees = try await readable(alice2)
        XCTAssertEqual(alice2Sees[selfEntry], "Long story about Dave")

        // Alice and Carol make up: Carol joins the circle and can read the circle entry.
        let familyRecord = try await XCTUnwrapAsync(try await alice1.core.termsEntries(familyId: family)
            .first { $0.id == familyEntry }?.record)
        try await alice1.core.saveTermsEntry(familyId: family, replacing: familyRecord,
                                             draft: draft(carol, .fine, "Made up at the wedding", .family),
                                             familyMembers: everyone)
        let afterMakingUp = await backend.groupMembers(groupId: circle.id)
        XCTAssertEqual(Set(afterMakingUp), [alice, bob, carol])
        let carolNow = try await readable(carol1)
        XCTAssertEqual(carolNow[circleEntry], "Bob helped with the move")
        XCTAssertEqual(carolNow[familyEntry], "Made up at the wedding", "the new version, with its new key")
        let bobNow = try await readable(bob1)
        XCTAssertEqual(bobNow[familyEntry], "Made up at the wedding")

        // Bob cools off: he leaves the circle and loses the circle entry.
        let circleRecord = try await XCTUnwrapAsync(try await alice1.core.termsEntries(familyId: family)
            .first { $0.id == circleEntry }?.record)
        try await alice1.core.saveTermsEntry(familyId: family, replacing: circleRecord,
                                             draft: draft(bob, .cool, "Bob forgot the kugel", .circle),
                                             familyMembers: everyone)
        let finalCircle = await backend.groupMembers(groupId: circle.id)
        XCTAssertEqual(Set(finalCircle), [alice, carol])
        let bobFinal = try await bob1.core.termsEntries(familyId: family)
        XCTAssertFalse(bobFinal.contains { $0.id == circleEntry })
        let carolFinal = try await readable(carol1)
        XCTAssertEqual(carolFinal[circleEntry], "Bob forgot the kugel")

        // Deleting removes the row for everyone.
        try await alice1.core.deleteTermsEntry(familyRecord, familyMembers: everyone)
        let daveAfterDelete = try await dave1.core.termsEntries(familyId: family)
        XCTAssertFalse(daveAfterDelete.contains { $0.id == familyEntry })

        // Switching the tracker off hides every row.
        try await alice1.core.setTermsTracker(familyId: family, enabled: false)
        let hidden = try await alice1.core.termsEntries(familyId: family)
        XCTAssertTrue(hidden.isEmpty)
    }

    func testOnlyMeEntryWrittenOnAnotherDeviceIsReadViaTheBackup() async throws {
        let backend = FakeBackend()
        _ = await backend.createFamily(family, members: [alice, bob])
        let (alice1, code) = try await phone(alice, backend)
        let (bob1, _) = try await phone(bob, backend)
        try await alice1.core.setTermsTracker(familyId: family, enabled: true)
        // Alice's second phone is set up before the entry exists.
        let alice2 = TestPhone(user: alice, backend: backend)
        _ = try await alice2.core.start()
        try await alice2.core.restore(recoveryCode: code)

        let entry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(bob, .fine, "Private note", .onlyMe), familyMembers: [alice, bob])
        let onPhone2 = try await alice2.core.termsEntries(familyId: family)
        XCTAssertEqual(onPhone2.first { $0.id == entry }?.payload?.note, "Private note")
        let bobEntries = try await bob1.core.termsEntries(familyId: family)
        XCTAssertTrue(bobEntries.isEmpty, "only me: nobody else gets the row")
    }

    /// Section 9, audience changes: someone joins the audience group, the
    /// author's phone re-sends the current key; they read the entry.
    func testNewAudienceMemberGetsTheCurrentKey() async throws {
        let backend = FakeBackend()
        let familyGroup = await backend.createFamily(family, members: [alice, bob], admins: [alice])
        let (alice1, _) = try await phone(alice, backend)
        let (bob1, _) = try await phone(bob, backend)
        let (dave1, _) = try await phone(dave, backend)
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await bob1.core.syncFamily(familyId: family)
        try await alice1.core.setTermsTracker(familyId: family, enabled: true)
        let entry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(bob, .great, "Always helps", .family), familyMembers: [alice, bob])
        let bobSees = try await readable(bob1)
        XCTAssertEqual(bobSees[entry], "Always helps")
        let keyMessagesBefore = await backend.messageCount(kind: "application")

        // Dave joins the family (and so the audience group).
        await backend.addMember(dave, to: familyGroup)
        await alice1.core.membershipMayHaveChanged(groupId: familyGroup)
        _ = try await dave1.core.syncFamily(familyId: family)
        _ = try await alice1.core.termsEntries(familyId: family, familyMembers: [alice, bob, dave])
        let keyMessagesAfter = await backend.messageCount(kind: "application")
        XCTAssertEqual(keyMessagesAfter, keyMessagesBefore + 1, "the current key, sent again")
        let daveSees = try await readable(dave1)
        XCTAssertEqual(daveSees[entry], "Always helps")

        // Nothing changed: nothing is sent again.
        _ = try await alice1.core.termsEntries(familyId: family, familyMembers: [alice, bob, dave])
        let unchanged = await backend.messageCount(kind: "application")
        XCTAssertEqual(unchanged, keyMessagesAfter)
    }

    /// Section 9, audience changes: someone leaves the audience group, the
    /// author's phone re-encrypts the entry with a new key that only the
    /// remaining audience receives.
    func testLeavingTheAudienceReKeysTheEntries() async throws {
        let backend = FakeBackend()
        let familyGroup = await backend.createFamily(family, members: [alice, bob, carol], admins: [alice])
        let (alice1, _) = try await phone(alice, backend)
        let (bob1, _) = try await phone(bob, backend)
        let (carol1, _) = try await phone(carol, backend)
        for phone in [alice1, bob1, carol1] { _ = try await phone.core.syncFamily(familyId: family) }
        try await alice1.core.setTermsTracker(familyId: family, enabled: true)
        let entry = try await alice1.core.saveTermsEntry(
            familyId: family, draft: draft(bob, .fine, "Fine for now", .family), familyMembers: [alice, bob, carol])
        let carolSees = try await readable(carol1)
        XCTAssertEqual(carolSees[entry], "Fine for now")
        let before = try await XCTUnwrapAsync(await backend.termsRows().first { $0.id == entry })
        let carolKeys = try await carol1.store.termsKeys(entryId: entry).map(\.key)
        XCTAssertFalse(carolKeys.isEmpty)

        // Carol leaves the family; Alice's phone removes her devices, then re-keys.
        await backend.removeMember(carol, from: familyGroup)
        await alice1.core.membershipMayHaveChanged(groupId: familyGroup)
        _ = try await alice1.core.termsEntries(familyId: family, familyMembers: [alice, bob])
        let after = try await XCTUnwrapAsync(await backend.termsRows().first { $0.id == entry })
        XCTAssertNotEqual(after.ciphertext, before.ciphertext, "new ciphertext under a new key")
        let toolkit = BreuerCryptoToolkit()
        for key in carolKeys {
            XCTAssertThrowsError(try toolkit.decryptAttachment(after.ciphertext, keyBytes: key),
                                 "Carol's old key does not open the new version")
        }
        let bobSees = try await readable(bob1)
        XCTAssertEqual(bobSees[entry], "Fine for now", "the remaining audience gets the new key")
        let aliceSees = try await readable(alice1)
        XCTAssertEqual(aliceSees[entry], "Fine for now")
    }

    func testKeysFromOtherMembersAreNotTrusted() async throws {
        // A key for Alice's entry sent by Bob is never used for it.
        let record = TermsEntryRecord(id: "e1", authorId: alice, familyId: family, audience: .family, groupId: "g1",
                                      ciphertext: Data([1]), updatedAt: Date())
        let now = Date()
        let keys = [
            TermsKey(entryId: "e1", key: Data([1]), senderUser: bob, groupId: "g1", messageId: 4, savedAt: now),
            TermsKey(entryId: "e1", key: Data([2]), senderUser: alice, groupId: "g2", messageId: 5, savedAt: now),
            TermsKey(entryId: "e1", key: Data([3]), senderUser: alice, groupId: "g1", messageId: 6, savedAt: now),
            TermsKey(entryId: "e1", key: Data([4]), senderUser: nil, groupId: nil, messageId: nil,
                     savedAt: now.addingTimeInterval(1)),
        ]
        XCTAssertEqual(TermsRules.usableKeys(keys, for: record).map(\.key), [Data([4]), Data([3])])
    }
}
