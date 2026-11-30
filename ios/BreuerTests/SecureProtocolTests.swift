import Foundation
import XCTest
@testable import Breuer

/// docs/CLIENT-PROTOCOL.md end to end: several phones, each a `SecureCore`
/// on the real crypto core, sharing an in-memory server.
final class SecureProtocolTests: XCTestCase {
    private let alice = "aaaaaaaa-0000-4000-8000-000000000001"
    private let bob = "bbbbbbbb-0000-4000-8000-000000000002"
    private let family = "ffffffff-0000-4000-8000-000000000003"

    /// First device: recovery code shown, confirmed, backup uploaded.
    private func firstDevice(_ user: String, backend: FakeBackend) async throws -> (TestPhone, String) {
        let phone = TestPhone(user: user, backend: backend)
        let status = try await phone.core.start()
        XCTAssertEqual(status, .needsRecoveryCode)
        let code = try await XCTUnwrapAsync(await phone.core.recoveryCodeToShow)
        try await phone.core.confirmRecoveryCodeWritten()
        let ready = await phone.core.status
        XCTAssertEqual(ready, .ready)
        return (phone, code)
    }

    private func image(_ seed: UInt8) -> PreparedImage {
        PreparedImage(full: Data(repeating: seed, count: 5000), width: 2048, height: 1536,
                      thumbnail: Data(repeating: seed &+ 1, count: 500), thumbnailWidth: 400, thumbnailHeight: 300)
    }

    func testFirstDeviceSetsUpIdentityBackupAndKeyPackages() async throws {
        let backend = FakeBackend()
        let (phone, code) = try await firstDevice(alice, backend: backend)
        XCTAssertEqual(RecoveryCodeInput.words(in: code).count, 24)
        let codeAfter = await phone.core.recoveryCodeToShow
        XCTAssertNil(codeAfter, "the code is shown once")

        let deviceId = try await XCTUnwrapAsync(await phone.core.deviceId)
        let lists = await backend.lists
        XCTAssertEqual(lists[alice]?.version, 1)
        let backup = await backend.backups[alice]
        XCTAssertEqual(backup?.version, 1)
        let oneTime = await backend.keyPackageCount(deviceId: deviceId, lastResort: false)
        let lastResort = await backend.keyPackageCount(deviceId: deviceId, lastResort: true)
        XCTAssertEqual(oneTime, 20)
        XCTAssertEqual(lastResort, 1)
        let row = await backend.devices[deviceId]
        XCTAssertEqual(row?.platform, "ios")

        // Relaunch: the sealed state comes back; no new device is registered.
        let again = phone.relaunched(backend: backend)
        let status = try await again.core.start()
        XCTAssertEqual(status, .ready)
        let sameId = await again.core.deviceId
        XCTAssertEqual(sameId, deviceId)
        let deviceCount = await backend.devices.count
        XCTAssertEqual(deviceCount, 1)
    }

    func testUnconfirmedRecoveryCodeIsShownAgainAfterRelaunch() async throws {
        let backend = FakeBackend()
        let phone = TestPhone(user: alice, backend: backend)
        _ = try await phone.core.start()
        let first = await phone.core.recoveryCodeToShow
        let again = phone.relaunched(backend: backend)
        let status = try await again.core.start()
        XCTAssertEqual(status, .needsRecoveryCode)
        let second = await again.core.recoveryCodeToShow
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second, "a code that was never confirmed is replaced")
    }

    func testRestoreWithRecoveryCode() async throws {
        let backend = FakeBackend()
        let (_, code) = try await firstDevice(alice, backend: backend)
        let phone2 = TestPhone(user: alice, backend: backend)
        let status = try await phone2.core.start()
        XCTAssertEqual(status, .needsLink)

        do {
            try await phone2.core.restore(recoveryCode: "abandon abandon abandon")
            XCTFail("a wrong code must fail")
        } catch let error as SecureError {
            XCTAssertEqual(error, .wrongRecoveryCode)
        }
        try await phone2.core.restore(recoveryCode: "  " + code.uppercased() + "\n")
        let ready = await phone2.core.status
        XCTAssertEqual(ready, .ready)
        let devices = try await phone2.core.ownDevices()
        XCTAssertEqual(devices.count, 2)
        XCTAssertTrue(devices.allSatisfy(\.isTrusted))
        let version = await backend.lists[alice]?.version
        XCTAssertEqual(version, 2)
    }

    func testApproveFromAnotherDevice() async throws {
        let backend = FakeBackend()
        let (phone1, _) = try await firstDevice(alice, backend: backend)
        let phone2 = TestPhone(user: alice, backend: backend)
        _ = try await phone2.core.start()

        let qr = try await phone2.core.beginLink()
        let waiting = try await phone2.core.pollLink()
        XCTAssertNil(waiting)
        let shownOnOld = try await phone1.core.approveLink(qrText: qr)
        let shownOnNew = try await phone2.core.pollLink()
        XCTAssertEqual(shownOnOld, shownOnNew)
        XCTAssertEqual(shownOnOld.count, 6)
        try await phone2.core.acceptLink()
        let status = await phone2.core.status
        XCTAssertEqual(status, .ready)
        let rows = await backend.linkRows
        XCTAssertTrue(rows.isEmpty)

        // phone2 can now approve a third phone itself (it has the backup key).
        let phone3 = TestPhone(user: alice, backend: backend)
        _ = try await phone3.core.start()
        let qr3 = try await phone3.core.beginLink()
        let code3 = try await phone2.core.approveLink(qrText: qr3)
        let code3New = try await phone3.core.pollLink()
        XCTAssertEqual(code3, code3New)
    }

    func testAnotherPersonCannotAnswerALinkRequest() async throws {
        let backend = FakeBackend()
        _ = try await firstDevice(alice, backend: backend)
        let (bobPhone, _) = try await firstDevice(bob, backend: backend)
        let alice2 = TestPhone(user: alice, backend: backend)
        _ = try await alice2.core.start()
        let qr = try await alice2.core.beginLink()
        do {
            _ = try await bobPhone.core.approveLink(qrText: qr)
            XCTFail("Bob cannot see Alice's link request")
        } catch let error as SecureError {
            XCTAssertEqual(error, .linkNotFound)
        }
    }

    /// Founding, reconciliation, welcomes, posts with photos, deletion.
    func testFamilyFeedEndToEnd() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice, bob])
        let (alice1, aliceCode) = try await firstDevice(alice, backend: backend)
        let (bob1, _) = try await firstDevice(bob, backend: backend)

        // Bob registers a second phone but never approves it: it must stay out.
        let bobPending = TestPhone(user: bob, backend: backend)
        _ = try await bobPending.core.start()

        let syncedId = try await alice1.core.syncFamily(familyId: family)
        XCTAssertEqual(syncedId, groupId)
        let epoch = await backend.epoch(of: groupId)
        XCTAssertEqual(epoch, 2, "founding commit, then one commit adding Bob")
        let aliceState = await alice1.core.groupState(groupId)
        XCTAssertEqual(aliceState, .ready)

        _ = try await bob1.core.syncFamily(familyId: family)
        let bobState = await bob1.core.groupState(groupId)
        XCTAssertEqual(bobState, .ready)
        let pendingWelcomes = await backend.welcomes(deviceId: try XCTUnwrapAsync(await bobPending.core.deviceId))
        XCTAssertTrue(pendingWelcomes.isEmpty, "an unapproved device gets no welcome")

        // Alice posts text and a photo.
        let sent = try await alice1.core.publish(groupId: groupId, body: "Shabbos at Bubbe's", images: [image(1)])
        XCTAssertEqual(sent.payload.attachments.count, 2)
        XCTAssertEqual(sent.payload.thumbnail?.width, 400)
        try await bob1.core.messageArrived(groupId: groupId)
        let bobPosts = try await bob1.store.posts(groupId: groupId, before: nil, limit: 30)
        XCTAssertEqual(bobPosts.map(\.payload.body), ["Shabbos at Bubbe's"])
        XCTAssertEqual(bobPosts.first?.senderUser, alice)
        let full = try XCTUnwrap(bobPosts.first?.payload.fullImage)
        let photo = try await bob1.core.attachmentData(full, groupId: groupId)
        XCTAssertEqual(photo, Data(repeating: 1, count: 5000))
        let thumb = try XCTUnwrap(bobPosts.first?.payload.thumbnail)
        let thumbData = try await bob1.core.attachmentData(thumb, groupId: groupId)
        XCTAssertEqual(thumbData, Data(repeating: 2, count: 500))

        // The server holds no plaintext.
        for blob in await backend.ciphertexts() {
            XCTAssertNil(blob.range(of: Data("Shabbos".utf8)))
            XCTAssertNotEqual(blob, Data(repeating: 1, count: 5000))
        }

        // Bob answers; Alice receives it.
        _ = try await bob1.core.publish(groupId: groupId, body: "Coming!", images: [])
        try await alice1.core.messageArrived(groupId: groupId)
        let alicePosts = try await alice1.store.posts(groupId: groupId, before: nil, limit: 30)
        XCTAssertEqual(alicePosts.map(\.payload.body), ["Coming!", "Shabbos at Bubbe's"])

        // Paging: one at a time, newest first.
        let page1 = try await alice1.store.posts(groupId: groupId, before: nil, limit: 1)
        let page2 = try await alice1.store.posts(groupId: groupId,
                                                 before: (page1[0].sentAt, page1[0].messageId), limit: 1)
        XCTAssertEqual(page2.map(\.payload.body), ["Shabbos at Bubbe's"])

        // Alice deletes her post; Bob drops it on the next check.
        try await alice1.core.deletePost(sent)
        let mediaLeft = await backend.media.count
        XCTAssertEqual(mediaLeft, 0)
        let bobLoaded = try await bob1.store.posts(groupId: groupId, before: nil, limit: 30)
        try await bob1.core.checkDeletions(groupId: groupId, posts: bobLoaded)
        let bobAfter = try await bob1.store.posts(groupId: groupId, before: nil, limit: 30)
        XCTAssertEqual(bobAfter.map(\.payload.body), ["Coming!"])

        // A new phone restored from the recovery code joins via a welcome and
        // gets the earlier posts from the backup.
        try await alice1.core.flushBackupIfNeeded()
        let alice2 = TestPhone(user: alice, backend: backend)
        _ = try await alice2.core.start()
        try await alice2.core.restore(recoveryCode: aliceCode)
        try await alice1.core.reconcile(groupId: groupId, triggeredByChange: true, jitter: true)
        _ = try await alice2.core.syncFamily(familyId: family)
        let alice2State = await alice2.core.groupState(groupId)
        XCTAssertEqual(alice2State, .ready)
        let restored = try await alice2.store.posts(groupId: groupId, before: nil, limit: 30)
        XCTAssertEqual(restored.map(\.payload.body), ["Coming!"])
        XCTAssertTrue(restored.allSatisfy(\.fromBackup))

        // And it reads new posts.
        _ = try await bob1.core.publish(groupId: groupId, body: "Gut Shabbos", images: [])
        try await alice2.core.messageArrived(groupId: groupId)
        let latest = try await alice2.store.posts(groupId: groupId, before: nil, limit: 1)
        XCTAssertEqual(latest.first?.payload.body, "Gut Shabbos")
        XCTAssertEqual(latest.first?.fromBackup, false)
    }

    func testFoundingRaceHasOneWinner() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice, bob])
        let (alice1, _) = try await firstDevice(alice, backend: backend)
        let (bob1, _) = try await firstDevice(bob, backend: backend)

        let familyId = family
        let aliceCore = alice1.core
        let bobCore = bob1.core
        async let a = aliceCore.syncFamily(familyId: familyId)
        async let b = bobCore.syncFamily(familyId: familyId)
        _ = try await (a, b)

        // Whoever lost waits for a welcome; one more sync lets the winner add
        // them and them join.
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await bob1.core.syncFamily(familyId: family)
        _ = try await alice1.core.syncFamily(familyId: family)
        let aState = await alice1.core.groupState(groupId)
        let bState = await bob1.core.groupState(groupId)
        XCTAssertEqual(aState, .ready)
        XCTAssertEqual(bState, .ready)

        _ = try await alice1.core.publish(groupId: groupId, body: "one", images: [])
        try await bob1.core.messageArrived(groupId: groupId)
        let posts = try await bob1.store.posts(groupId: groupId, before: nil, limit: 5)
        XCTAssertEqual(posts.map(\.payload.body), ["one"])
    }

    func testPostRetriesAfterEpochConflict() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice, bob])
        let (alice1, _) = try await firstDevice(alice, backend: backend)
        let (bob1, _) = try await firstDevice(bob, backend: backend)
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await bob1.core.syncFamily(familyId: family)

        await backend.setInjectEpochConflict(true)
        _ = try await bob1.core.publish(groupId: groupId, body: "after a conflict", images: [])
        try await alice1.core.messageArrived(groupId: groupId)
        let posts = try await alice1.store.posts(groupId: groupId, before: nil, limit: 5)
        XCTAssertEqual(posts.map(\.payload.body), ["after a conflict"])
    }

    func testRemovingALostPhone() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice])
        let (alice1, code) = try await firstDevice(alice, backend: backend)
        let lost = TestPhone(user: alice, backend: backend)
        _ = try await lost.core.start()
        try await lost.core.restore(recoveryCode: code)
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await lost.core.syncFamily(familyId: family)
        let lostState = await lost.core.groupState(groupId)
        XCTAssertEqual(lostState, .ready)

        let lostId = try await XCTUnwrapAsync(await lost.core.deviceId)
        do {
            try await alice1.core.removeDevice(id: try XCTUnwrapAsync(await alice1.core.deviceId))
            XCTFail("this device cannot remove itself")
        } catch let error as SecureError {
            XCTAssertEqual(error, .cannotRemoveThisDevice)
        }
        try await alice1.core.removeDevice(id: lostId)
        let row = await backend.devices[lostId]
        XCTAssertNotNil(row?.revokedAt)
        let devices = try await alice1.core.ownDevices()
        XCTAssertEqual(devices.map(\.isThisDevice), [true])

        // New posts are unreadable for the lost phone; it learns it was removed.
        _ = try await alice1.core.publish(groupId: groupId, body: "after removal", images: [])
        try? await lost.core.messageArrived(groupId: groupId)
        let lostPosts = try await lost.store.posts(groupId: groupId, before: nil, limit: 5)
        XCTAssertTrue(lostPosts.isEmpty)
        let lostAfter = await lost.core.groupState(groupId)
        XCTAssertEqual(lostAfter, .waitingForWelcome)

        // On its next start it is a fresh, untrusted device.
        let relaunched = lost.relaunched(backend: backend)
        let status = try await relaunched.core.start()
        XCTAssertEqual(status, .needsLink)
        let newId = await relaunched.core.deviceId
        XCTAssertNotEqual(newId, lostId)
    }

    func testLeavingTheFamilyRemovesTheirDevices() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice, bob])
        let (alice1, _) = try await firstDevice(alice, backend: backend)
        let (bob1, _) = try await firstDevice(bob, backend: backend)
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await bob1.core.syncFamily(familyId: family)

        await backend.removeMember(bob, from: groupId)
        await alice1.core.membershipMayHaveChanged(groupId: groupId)
        let members = try await alice1.core.ownDevices()   // still works
        XCTAssertEqual(members.count, 1)
        _ = try await alice1.core.publish(groupId: groupId, body: "family only", images: [])
        // Bob can no longer read (the server would also hide the rows).
        try? await bob1.core.messageArrived(groupId: groupId)
        let bobPosts = try await bob1.store.posts(groupId: groupId, before: nil, limit: 5)
        XCTAssertTrue(bobPosts.isEmpty)
    }

    func testPublishedListCarriesTheIdentityKey() async throws {
        let backend = FakeBackend()
        let (phone, _) = try await firstDevice(alice, backend: backend)
        let record = try await XCTUnwrapAsync(await backend.lists[alice])
        let decoded = try XCTUnwrap(PublishedDeviceList.decode(record.signedList))
        let identity = try XCTUnwrap(decoded.identityKey)
        let list = try BreuerCryptoToolkit().verifyDeviceList(signedList: decoded.signedList, identityPublicKey: identity,
                                                              previous: nil)
        XCTAssertEqual(list.userId, alice)
        let deviceId = try await XCTUnwrapAsync(await phone.core.deviceId)
        let row = try await XCTUnwrapAsync(await backend.devices[deviceId])
        XCTAssertTrue(list.authorizes(deviceId: deviceId, signatureKey: row.signatureKey))
    }

    /// A server that swaps in a list signed by another identity key cannot
    /// get its device added: keys are pinned on first use.
    func testIdentityKeysArePinnedOnFirstUse() async throws {
        let backend = FakeBackend()
        let groupId = await backend.createFamily(family, members: [alice, bob])
        let (alice1, _) = try await firstDevice(alice, backend: backend)
        let (bob1, _) = try await firstDevice(bob, backend: backend)
        _ = try await alice1.core.syncFamily(familyId: family)
        _ = try await bob1.core.syncFamily(familyId: family)

        // A forged "Bob" identity with its own device, made elsewhere.
        let elsewhere = FakeBackend()
        let (forger, _) = try await firstDevice(bob, backend: elsewhere)
        let forgedId = try await XCTUnwrapAsync(await forger.core.deviceId)
        let forgedRow = try await XCTUnwrapAsync(await elsewhere.devices[forgedId])
        try await backend.registerDevice(user: bob, id: forgedId, platform: .ios, label: nil, key: forgedRow.signatureKey)
        let packages = await elsewhere.keyPackages.filter { $0.deviceId == forgedId && !$0.lastResort }.map(\.data)
        try await backend.uploadKeyPackages(user: bob, deviceId: forgedId, packages: packages, lastResort: false)
        let forgedList = try await XCTUnwrapAsync(await elsewhere.lists[bob])
        await backend.replaceList(of: bob, with: SignedListRecord(userId: bob, version: 2, signedList: forgedList.signedList))

        try await alice1.core.reconcile(groupId: groupId, triggeredByChange: true, jitter: false)
        let welcomes = await backend.welcomes(deviceId: forgedId)
        XCTAssertTrue(welcomes.isEmpty)
        let warned = await alice1.core.identityWarning
        XCTAssertTrue(warned)
    }
}

/// `XCTUnwrap` for values produced by `await`.
func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath,
                       line: UInt = #line) async throws -> T {
    let result = try await value()
    return try XCTUnwrap(result, file: file, line: line)
}
