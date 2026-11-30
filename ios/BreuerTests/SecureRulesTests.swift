import Foundation
import XCTest
@testable import Breuer

/// Pure protocol rules (no crypto, no server).
final class SecureRulesTests: XCTestCase {
    // MARK: bytea

    func testByteaHexRoundTrip() throws {
        let data = Data([0x00, 0x01, 0x7f, 0x80, 0xab, 0xff])
        XCTAssertEqual(ByteaHex.encode(data), "\\x00017f80abff")
        XCTAssertEqual(ByteaHex.decode("\\x00017F80ABFF"), data)
        XCTAssertEqual(ByteaHex.decode("\\x"), Data())
        XCTAssertNil(ByteaHex.decode("00017f"))
        XCTAssertNil(ByteaHex.decode("\\x0"))
        XCTAssertNil(ByteaHex.decode("\\xzz"))
    }

    func testByteaCodableUsesHexNotBase64() throws {
        struct Row: Codable { let ciphertext: Bytea }
        let json = try JSONEncoder().encode(Row(ciphertext: Bytea(Data([1, 2, 3]))))
        XCTAssertEqual(String(decoding: json, as: UTF8.self), #"{"ciphertext":"\\x010203"}"#)
        let decoded = try JSONDecoder().decode(Row.self, from: Data(#"{"ciphertext":"\\xdeadbeef"}"#.utf8))
        XCTAssertEqual(decoded.ciphertext.data, Data([0xde, 0xad, 0xbe, 0xef]))
        XCTAssertThrowsError(try JSONDecoder().decode(Row.self, from: Data(#"{"ciphertext":"AQID"}"#.utf8)))
    }

    func testGroupIdIsUUIDBytes() {
        let id = "6f9619ff-8b86-d011-b42d-00c04fc964ff"
        let bytes = GroupIdCodec.bytes(for: id)
        XCTAssertEqual(bytes, Data([0x6f, 0x96, 0x19, 0xff, 0x8b, 0x86, 0xd0, 0x11,
                                    0xb4, 0x2d, 0x00, 0xc0, 0x4f, 0xc9, 0x64, 0xff]))
        XCTAssertEqual(bytes.flatMap(GroupIdCodec.groupId(from:)), id)
        XCTAssertEqual(GroupIdCodec.bytes(for: id.uppercased()), bytes)
        XCTAssertNil(GroupIdCodec.groupId(from: Data([1, 2, 3])))
    }

    // MARK: post JSON

    func testPostPayloadMatchesProtocolFormat() throws {
        let key = Data(repeating: 7, count: 77)
        let sent = Date(timeIntervalSince1970: 1_764_460_800.25)
        let post = PostPayload(
            id: "11111111-2222-3333-4444-555555555555",
            body: "Mazel tov",
            attachments: [
                .init(path: "g/a", mime: "image/jpeg", width: 2048, height: 1536, key: key),
                .init(path: "g/b", mime: "image/jpeg", width: 400, height: 300, key: key, role: "thumb"),
            ],
            sentAt: sent
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: post.encoded()) as? [String: Any])
        XCTAssertEqual(object["v"] as? Int, 1)
        XCTAssertEqual(object["type"] as? String, "post")
        XCTAssertEqual(object["id"] as? String, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(object["body"] as? String, "Mazel tov")
        XCTAssertEqual(object["sent_at"] as? String, "2025-11-30T00:00:00.250Z")
        let attachments = try XCTUnwrap(object["attachments"] as? [[String: Any]])
        XCTAssertEqual(attachments.count, 2)
        XCTAssertEqual(attachments[0]["path"] as? String, "g/a")
        XCTAssertEqual(attachments[0]["w"] as? Int, 2048)
        XCTAssertEqual(attachments[0]["h"] as? Int, 1536)
        XCTAssertEqual(attachments[0]["key"] as? String, key.base64EncodedString())
        XCTAssertNil(attachments[0]["role"])
        XCTAssertEqual(attachments[1]["role"] as? String, "thumb")

        let decoded = try XCTUnwrap(PostPayload.decode(post.encoded()))
        XCTAssertEqual(decoded, post)
        XCTAssertEqual(decoded.fullImage?.path, "g/a")
        XCTAssertEqual(decoded.thumbnail?.path, "g/b")
    }

    func testPostPayloadReadsOtherClientsAndIgnoresOtherTypes() {
        let web = #"{"v":1,"type":"post","id":"ABC","body":"hi","attachments":[],"sent_at":"2026-11-30T10:00:00Z","extra":1}"#
        let post = PostPayload.decode(Data(web.utf8))
        XCTAssertEqual(post?.id, "abc")
        XCTAssertEqual(post?.body, "hi")
        XCTAssertNil(PostPayload.decode(Data(#"{"v":2,"type":"post","id":"a","sent_at":"2026-11-30T10:00:00Z"}"#.utf8)))
        XCTAssertNil(PostPayload.decode(Data(#"{"v":1,"type":"reaction","id":"a","sent_at":"2026-11-30T10:00:00Z"}"#.utf8)))
        XCTAssertNil(PostPayload.decode(Data("not json".utf8)))
        XCTAssertNil(PostPayload.decode(Data(#"{"v":1,"type":"post","id":"a","sent_at":"yesterday"}"#.utf8)))
        let badKey = #"{"v":1,"type":"post","id":"a","sent_at":"2026-11-30T10:00:00Z","attachments":[{"path":"g/a","key":"%%%"}]}"#
        XCTAssertNil(PostPayload.decode(Data(badKey.utf8)))
    }

    func testMediaPathsStayInTheirGroup() {
        let group = "6f9619ff-8b86-d011-b42d-00c04fc964ff"
        let path = EncryptedMediaPath.make(groupId: group.uppercased())
        XCTAssertTrue(path.hasPrefix(group + "/"))
        XCTAssertTrue(EncryptedMediaPath.belongs(path, to: group))
        XCTAssertFalse(EncryptedMediaPath.belongs("other/\(UUID().lowercasedString)", to: group))
        XCTAssertFalse(EncryptedMediaPath.belongs("\(group)/a/b", to: group))
        XCTAssertFalse(EncryptedMediaPath.belongs("\(group)/", to: group))
    }

    // MARK: history backup

    private func entry(_ id: Int64, body: String = "x") -> FeedHistory.Entry {
        FeedHistory.Entry(messageId: id, groupId: "g", senderUser: "u", senderDevice: "d",
                          post: PostPayload(id: "p\(id)", body: body, attachments: [],
                                            sentAt: Date(timeIntervalSince1970: Double(id))))
    }

    func testHistoryMergeKeepsDeletionsDeleted() throws {
        let mine = FeedHistory(posts: [entry(1), entry(2)], deleted: [3])
        let theirs = FeedHistory(posts: [entry(2), entry(3), entry(4)], deleted: [1])
        let merged = mine.merged(with: theirs)
        XCTAssertEqual(merged.posts.map(\.messageId), [2, 4])
        XCTAssertEqual(merged.deleted, [1, 3])

        let decoded = try XCTUnwrap(FeedHistory.decode(merged.encoded()))
        XCTAssertEqual(decoded, merged)
        XCTAssertEqual(FeedHistory.decode(Data()), FeedHistory())
        XCTAssertNil(FeedHistory.decode(Data(#"{"v":9}"#.utf8)))
    }

    func testHistoryKeepsUnreadableEntries() throws {
        let json = #"{"v":1,"deleted":[],"posts":[{"message_id":5,"group_id":"G","sender_user":"U","sender_device":"D","post":{"v":1,"type":"post","id":"a","body":"ok","sent_at":"2026-11-30T10:00:00Z"}},{"message_id":6,"post":{}}]}"#
        let history = try XCTUnwrap(FeedHistory.decode(Data(json.utf8)))
        XCTAssertEqual(history.posts.map(\.messageId), [5])
        XCTAssertEqual(history.otherPosts.map(\.messageId), [6])
        let posts = history.feedPosts(receivedAt: Date())
        XCTAssertEqual(posts.first?.groupId, "g")
        XCTAssertEqual(posts.first?.fromBackup, true)
    }

    /// docs/CLIENT-PROTOCOL.md 1a: every app keeps top-level keys and entries
    /// it does not use when it merges and re-uploads.
    func testHistoryMergeKeepsWhatOtherAppsWrote() throws {
        let server = #"""
        {"v":1,
         "future_section":{"a":[1,2.5,true,null,"x"]},
         "posts":[
           {"message_id":5,"group_id":"g","sender_user":"u","sender_device":"d","pinned":true,
            "post":{"v":1,"type":"post","id":"p5","body":"hi","attachments":[],"sent_at":"2026-11-30T10:00:00Z","mood":"glad"}},
           {"message_id":6,"group_id":"g","sender_user":"u","sender_device":"d","post":{"v":1,"type":"poll","id":"p6"}},
           {"message_id":7,"group_id":"g","sender_user":"u","sender_device":"d","post":{"v":1,"type":"poll","id":"p7"}},
           {"groupId":"G","messageId":9,"id":"P","author":"U","body":"old web shape","sentAt":"2026-11-30T10:00:00.000Z"}],
         "chats":[
           {"message_id":8,"group_id":"c","sender_user":"u","sender_device":"d","message":{"v":1,"type":"reaction","to":"m1"}}],
         "terms_keys":{"e1":"AQ==","e2":{"future":"shape"}},
         "deleted":[7]}
        """#
        let theirs = try XCTUnwrap(FeedHistory.decode(Data(server.utf8)))
        XCTAssertEqual(theirs.posts.map(\.messageId), [5])
        XCTAssertEqual(theirs.otherPosts.count, 3)
        XCTAssertEqual(theirs.otherChats.count, 1)
        XCTAssertEqual(theirs.otherKeys.keys.sorted(), ["future_section"])

        // This phone's history (from its store) has post 5 without the extra
        // fields and a post of its own. The web's old flat entry is kept as is.
        var mine = FeedHistory(posts: [entry(5, body: "hi"), entry(10)])
        mine.termsKeys = ["e3": Data([3])]
        let merged = mine.merged(with: theirs)
        let written = try object(merged.encoded())

        XCTAssertEqual(theirs.otherKeys["future_section"],
                       .object(["a": .array([.int(1), .double(2.5), .bool(true), .null, .string("x")])]))
        XCTAssertNotNil(written["future_section"])
        let posts = try XCTUnwrap(written["posts"] as? [[String: Any]])
        XCTAssertEqual(posts.count, 4)
        XCTAssertEqual(Set(posts.compactMap { $0["message_id"] as? Int }), [5, 6, 10],
                       "deleted entries go, unreadable ones stay")
        XCTAssertTrue(posts.contains { $0["body"] as? String == "old web shape" })
        let five = try XCTUnwrap(posts.first { $0["message_id"] as? Int == 5 })
        XCTAssertEqual(five["pinned"] as? Bool, true)
        XCTAssertEqual((five["post"] as? [String: Any])?["mood"] as? String, "glad")
        let chats = try XCTUnwrap(written["chats"] as? [[String: Any]])
        XCTAssertEqual(chats.first?["message_id"] as? Int, 8)
        let keys = try XCTUnwrap(written["terms_keys"] as? [String: Any])
        XCTAssertEqual(keys["e1"] as? String, "AQ==")
        XCTAssertEqual(keys["e3"] as? String, Data([3]).base64EncodedString())
        XCTAssertEqual((keys["e2"] as? [String: Any])?["future"] as? String, "shape")
        XCTAssertEqual(written["deleted"] as? [Int], [7])

        // Read back and merged again (the next upload): nothing changes.
        let again = try XCTUnwrap(FeedHistory.decode(merged.encoded()))
        XCTAssertEqual(again.otherKeys, theirs.otherKeys)
        XCTAssertEqual(again.merged(with: theirs), again)
        XCTAssertEqual(try again.merged(with: theirs).encoded(), try merged.encoded())
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: published device list

    func testPublishedDeviceListFormat() throws {
        let key = Data(repeating: 7, count: 32)
        let signed = Data([0x01, 0x10, 0x20])
        let stored = PublishedDeviceList.encode(identityKey: key, signedList: signed)
        XCTAssertEqual(stored.prefix(5), Data("BRDL".utf8) + Data([0x01]))
        XCTAssertEqual(stored.count, 5 + 32 + 3)
        XCTAssertEqual(PublishedDeviceList.decode(stored), .init(identityKey: key, signedList: signed))
        XCTAssertEqual(PublishedDeviceList.decode(stored.dropFirst(0)), .init(identityKey: key, signedList: signed))
        XCTAssertEqual(PublishedDeviceList.decode(signed), .init(identityKey: nil, signedList: signed))
        XCTAssertNil(PublishedDeviceList.decode(Data("BRDL".utf8) + Data([0x02]) + key + signed))
        XCTAssertNil(PublishedDeviceList.decode(Data()))
        XCTAssertNil(PublishedDeviceList.decode(Data([0x05, 1, 2])))
    }

    // MARK: key packages

    func testKeyPackageStockPolicy() {
        XCTAssertEqual(KeyPackagePolicy.plan(for: .init(oneTime: 0, hasLastResort: false)),
                       .init(oneTimeToUpload: 20, uploadLastResort: true))
        XCTAssertEqual(KeyPackagePolicy.plan(for: .init(oneTime: 9, hasLastResort: true)),
                       .init(oneTimeToUpload: 11, uploadLastResort: false))
        XCTAssertTrue(KeyPackagePolicy.plan(for: .init(oneTime: 10, hasLastResort: true)).isEmpty)
        XCTAssertEqual(KeyPackagePolicy.plan(for: .init(oneTime: 15, hasLastResort: false)),
                       .init(oneTimeToUpload: 0, uploadLastResort: true))
        XCTAssertTrue(KeyPackagePolicy.plan(for: .init(oneTime: 25, hasLastResort: true)).isEmpty)
    }

    // MARK: reconciliation

    private let keyA = Data(repeating: 1, count: 32)
    private let keyB = Data(repeating: 2, count: 32)
    private let keyC = Data(repeating: 3, count: 32)

    func testReconcileAddsMissingTrustedDevicesOnly() {
        let me = MemberRef(userId: "alice", deviceId: "a1")
        let lists: [String: DeviceListValue?] = [
            "alice": DeviceListValue(userId: "alice", version: 2, devices: [
                TrustedDevice(deviceId: "a1", signatureKey: keyA), TrustedDevice(deviceId: "a2", signatureKey: keyB)]),
            "bob": DeviceListValue(userId: "bob", version: 1, devices: [
                TrustedDevice(deviceId: "b1", signatureKey: keyC), TrustedDevice(deviceId: "b2", signatureKey: keyC)]),
            "carol": DeviceListValue?.none,
        ]
        let plan = Reconciliation.plan(
            members: ["alice", "bob", "carol"], lists: lists,
            activeDevices: ["a1", "a2", "b1"],          // b2 revoked; carol has no list
            groupMembers: [MLSMember(userId: "alice", deviceId: "a1", signatureKey: keyA)],
            me: me)
        XCTAssertEqual(plan.add, [MemberRef(userId: "alice", deviceId: "a2"), MemberRef(userId: "bob", deviceId: "b1")])
        XCTAssertEqual(plan.remove, [])
    }

    func testReconcileRemovesLeaversAndUnlistedDevices() {
        let me = MemberRef(userId: "alice", deviceId: "a1")
        let lists: [String: DeviceListValue?] = [
            "alice": DeviceListValue(userId: "alice", version: 3, devices: [TrustedDevice(deviceId: "a1", signatureKey: keyA)]),
            "bob": DeviceListValue(userId: "bob", version: 1, devices: [TrustedDevice(deviceId: "b1", signatureKey: keyB)]),
            "dave": DeviceListValue?.none,
        ]
        let group = [
            MLSMember(userId: "alice", deviceId: "a1", signatureKey: keyA),
            MLSMember(userId: "alice", deviceId: "a2", signatureKey: keyB),   // removed from alice's list
            MLSMember(userId: "bob", deviceId: "b1", signatureKey: keyC),     // wrong key
            MLSMember(userId: "carol", deviceId: "c1", signatureKey: keyC),   // left the family
            MLSMember(userId: "dave", deviceId: "d1", signatureKey: keyC),    // list unknown: keep
        ]
        let plan = Reconciliation.plan(members: ["alice", "bob", "dave"], lists: lists,
                                       activeDevices: ["a1", "b1", "d1"], groupMembers: group, me: me)
        XCTAssertEqual(plan.remove, [MemberRef(userId: "alice", deviceId: "a2"),
                                     MemberRef(userId: "bob", deviceId: "b1"),
                                     MemberRef(userId: "carol", deviceId: "c1")])
        // b1 is listed but its current MLS leaf has another key; it is removed
        // first and added again on a later run.
        XCTAssertEqual(plan.add, [])
    }

    func testReconcileNeverRemovesItself() {
        let me = MemberRef(userId: "alice", deviceId: "a1")
        let plan = Reconciliation.plan(
            members: [], lists: [:], activeDevices: [],
            groupMembers: [MLSMember(userId: "alice", deviceId: "a1", signatureKey: keyA)], me: me)
        XCTAssertTrue(plan.isEmpty)
    }

    func testUnauthorizedCommitMembers() {
        let lists = ["bob": DeviceListValue(userId: "bob", version: 1, devices: [TrustedDevice(deviceId: "b1", signatureKey: keyB)])]
        let added = [MLSMember(userId: "bob", deviceId: "b1", signatureKey: keyB),
                     MLSMember(userId: "bob", deviceId: "b9", signatureKey: keyB),
                     MLSMember(userId: "eve", deviceId: "e1", signatureKey: keyC)]
        XCTAssertEqual(Reconciliation.unauthorized(added, lists: lists).map(\.deviceId), ["b9", "e1"])
    }

    func testReconcileSchedule() {
        var schedule = ReconcileSchedule()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(schedule.isDue(now: t0, triggeredByChange: false))
        schedule.markRun(at: t0)
        XCTAssertFalse(schedule.isDue(now: t0.addingTimeInterval(59), triggeredByChange: false))
        XCTAssertTrue(schedule.isDue(now: t0.addingTimeInterval(59), triggeredByChange: true))
        XCTAssertTrue(schedule.isDue(now: t0.addingTimeInterval(60), triggeredByChange: false))
        XCTAssertTrue(ReconcileSchedule.shouldProceed(epochBefore: 4, epochNow: 4))
        XCTAssertFalse(ReconcileSchedule.shouldProceed(epochBefore: 4, epochNow: 5))
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            XCTAssertTrue((0...20).contains(ReconcileSchedule.jitter(using: &generator)))
        }
    }

    // MARK: server errors

    func testServerErrorClassification() {
        XCTAssertEqual(ServerErrorClassifier.classify(code: "PT409", message: "epoch_conflict"), .epochConflict)
        XCTAssertEqual(ServerErrorClassifier.classify(code: "PT409", message: "version_rollback"), .versionRollback)
        XCTAssertEqual(ServerErrorClassifier.classify(code: "P0002", message: "no_key_package"), .noKeyPackage)
        XCTAssertEqual(ServerErrorClassifier.classify(code: "P0002", message: "device not found or revoked"), .deviceRevoked)
        XCTAssertNil(ServerErrorClassifier.classify(code: "42501", message: "not a member of this group"))
    }

    // MARK: recovery code and QR

    func testRecoveryCodeInput() {
        let typed = " 1. Abandon  ability\nable,about-above "
        XCTAssertEqual(RecoveryCodeInput.words(in: typed), ["abandon", "ability", "able", "about", "above"])
        XCTAssertEqual(RecoveryCodeInput.normalized(typed), "abandon ability able about above")
        XCTAssertFalse(RecoveryCodeInput.isComplete(typed))
        XCTAssertTrue(RecoveryCodeInput.isComplete(Array(repeating: "zoo", count: 24).joined(separator: " ")))
        XCTAssertEqual(RecoveryCodeInput.numbered("a b").map(\.number), [1, 2])
    }

    func testLinkQRCode() throws {
        let request = Data([0x01] + Array(repeating: 0xfb, count: 60))
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        let text = LinkQRCode.text(requestId: id, request: request)
        XCTAssertTrue(text.hasPrefix("BRLINK1.6f9619ff-8b86-d011-b42d-00c04fc964ff."))
        XCTAssertFalse(text.contains("+") || text.contains("/") || text.contains("="))
        XCTAssertEqual(LinkQRCode.decode(" \(text)\n"), .init(requestId: id.lowercased(), request: request))
        // Plain base64 (no row id) is accepted too.
        XCTAssertEqual(LinkQRCode.decode(request.base64EncodedString()), .init(requestId: nil, request: request))
        XCTAssertNil(LinkQRCode.decode("https://example.com"))
        XCTAssertNil(LinkQRCode.decode("BRLINK1.not-a-uuid.AQID"))
        XCTAssertNil(LinkQRCode.decode("BRLINK1.\(id).%%%"))
        XCTAssertNil(LinkQRCode.decode(Data([0x02, 1, 2]).base64EncodedString()))
        XCTAssertEqual(Base64URL.decode(Base64URL.encode(Data([0xff, 0xfe, 0x00]))), Data([0xff, 0xfe, 0x00]))
    }

    func testDeviceListChanges() {
        let list = DeviceListValue(userId: "u", version: 4, devices: [TrustedDevice(deviceId: "a", signatureKey: keyA)])
        let added = DeviceListChange.adding(TrustedDevice(deviceId: "b", signatureKey: keyB), to: list, userId: "u")
        XCTAssertEqual(added.version, 5)
        XCTAssertEqual(added.devices.map(\.deviceId), ["a", "b"])
        let first = DeviceListChange.adding(TrustedDevice(deviceId: "a", signatureKey: keyA), to: nil, userId: "u")
        XCTAssertEqual(first.version, 1)
        let removed = DeviceListChange.removing(deviceId: "A", from: added)
        XCTAssertEqual(removed.version, 6)
        XCTAssertEqual(removed.devices.map(\.deviceId), ["b"])
    }
}
