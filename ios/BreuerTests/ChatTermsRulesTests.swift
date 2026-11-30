import Foundation
import XCTest
@testable import Breuer

/// Wire formats of sections 7 to 9 and the pure rules (no crypto, no server).
final class ChatTermsRulesTests: XCTestCase {
    private let key = Data(repeating: 7, count: 77)
    private let sent = Date(timeIntervalSince1970: 1_764_460_800.25)

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Formats

    func testChatMessageFormat() throws {
        let message = ChatPayload(id: "11111111-2222-3333-4444-555555555555", body: "Gut Shabbos",
                                  attachments: [.init(path: "g/a", mime: "image/jpeg", width: 10, height: 20, key: key)],
                                  replyTo: nil, sentAt: sent)
        let json = try object(message.encoded())
        XCTAssertEqual(json["v"] as? Int, 1)
        XCTAssertEqual(json["type"] as? String, "chat")
        XCTAssertEqual(json["id"] as? String, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(json["body"] as? String, "Gut Shabbos")
        XCTAssertTrue(json["reply_to"] is NSNull, "reply_to is written as null")
        XCTAssertEqual(json["sent_at"] as? String, "2025-11-30T00:00:00.250Z")
        let attachment = try XCTUnwrap((json["attachments"] as? [[String: Any]])?.first)
        XCTAssertEqual(attachment["key"] as? String, key.base64EncodedString())

        let reply = ChatPayload(id: "A", body: "", attachments: [], replyTo: "11111111-2222-3333-4444-555555555555",
                                sentAt: sent)
        XCTAssertEqual(try object(reply.encoded())["reply_to"] as? String, "11111111-2222-3333-4444-555555555555")

        // Other apps' messages decode by type.
        let fromAndroid = #"{"v":1,"type":"chat","id":"X","body":"hi","attachments":[],"reply_to":null,"sent_at":"2026-11-30T10:00:00Z"}"#
        guard case .chat(let decoded)? = AppMessage.decode(Data(fromAndroid.utf8)) else {
            return XCTFail("a chat message")
        }
        XCTAssertEqual(decoded.id, "x")
        XCTAssertNil(decoded.replyTo)
        XCTAssertNil(AppMessage.decode(Data(#"{"v":2,"type":"chat"}"#.utf8)))
        XCTAssertNil(AppMessage.decode(Data(#"{"v":1,"type":"reaction"}"#.utf8)))
    }

    func testChatTitleAndTermsKeyFormats() throws {
        let title = try object(ChatTitlePayload(title: "Cousins").encoded())
        XCTAssertEqual(title as NSDictionary, ["v": 1, "type": "chat_title", "title": "Cousins"] as NSDictionary)
        let termsKey = try object(TermsKeyPayload(entryId: "ABC", key: key).encoded())
        XCTAssertEqual(termsKey as NSDictionary,
                       ["v": 1, "type": "terms_key", "entry_id": "abc", "key": key.base64EncodedString()] as NSDictionary)
        guard case .termsKey(let decoded)? = AppMessage.decode(try TermsKeyPayload(entryId: "abc", key: key).encoded())
        else { return XCTFail("a terms key") }
        XCTAssertEqual(decoded.key, key)
        guard case .chatTitle(let decodedTitle)? = AppMessage.decode(try ChatTitlePayload(title: "T").encoded())
        else { return XCTFail("a chat title") }
        XCTAssertEqual(decodedTitle.title, "T")
        XCTAssertEqual(ChatRules.cleanTitle("  The\n  cousins  "), "The cousins")
    }

    func testTermsEntryFormat() throws {
        let entry = TermsEntryPayload(entryId: "E1", subjectUser: "U1", status: .notTalking, note: "Since Purim",
                                      since: "2026-03-03")
        let json = try object(entry.encoded())
        XCTAssertEqual(json as NSDictionary, [
            "v": 1, "type": "terms", "entry_id": "e1", "subject_user": "u1", "status": "not_talking",
            "note": "Since Purim", "since": "2026-03-03",
        ] as NSDictionary)
        XCTAssertEqual(TermsEntryPayload.decode(try entry.encoded()), entry)
        XCTAssertNil(TermsEntryPayload.decode(Data(#"{"v":1,"type":"terms","entry_id":"e","subject_user":"u","status":"angry"}"#.utf8)))
        XCTAssertEqual(TermsStatus.allCases.map(\.rawValue), ["great", "fine", "cool", "not_talking", "complicated"])
        XCTAssertEqual(TermsAudience.allCases.map(\.rawValue), ["self", "pair", "family", "circle"])

        let calendar = TestDates.gregorianUTC
        XCTAssertEqual(TermsDay.string(from: TestDates.noon(2026, 3, 3), calendar: calendar), "2026-03-03")
        XCTAssertEqual(TermsDay.date(from: "2026-03-03", calendar: calendar), TestDates.noon(2026, 3, 3))
        XCTAssertNil(TermsDay.date(from: "2026-02-30", calendar: calendar))
        XCTAssertNil(TermsDay.date(from: "3/3/2026", calendar: calendar))
    }

    func testBackupHistoryKeepsChatsAndTermsKeys() throws {
        let chat = ChatMessage(messageId: 5, groupId: "g", senderUser: "u", senderDevice: "d",
                               content: .message(ChatPayload(id: "c1", body: "hi", attachments: [], replyTo: nil,
                                                             sentAt: sent)),
                               receivedAt: sent, fromBackup: false)
        let title = ChatMessage(messageId: 6, groupId: "g", senderUser: "u", senderDevice: "d", content: .title("Plans"),
                                receivedAt: sent, fromBackup: false)
        let older = TermsKey(entryId: "e1", key: Data([1]), senderUser: "u", groupId: nil, messageId: nil, savedAt: sent)
        let newer = TermsKey(entryId: "e1", key: Data([2]), senderUser: "u", groupId: nil, messageId: nil,
                             savedAt: sent.addingTimeInterval(5))
        let history = FeedHistory(posts: [], chats: [chat, title], termsKeys: [newer, older], deleted: [9])
        let json = try object(history.encoded())
        XCTAssertEqual(json["terms_keys"] as? [String: String], ["e1": Data([2]).base64EncodedString()])
        let chats = try XCTUnwrap(json["chats"] as? [[String: Any]])
        XCTAssertEqual((chats[1]["message"] as? [String: Any])?["type"] as? String, "chat_title")

        let decoded = try XCTUnwrap(FeedHistory.decode(try history.encoded()))
        XCTAssertEqual(decoded.chats.count, 2)
        XCTAssertEqual(decoded.termsKeys["e1"], Data([2]))
        XCTAssertEqual(decoded.chatMessages(receivedAt: sent).map(\.title), [nil, "Plans"])

        // A backup written by an app that does not know chats yet still reads.
        let web = Data(#"{"v":1,"posts":[],"deleted":[3]}"#.utf8)
        let fromWeb = try XCTUnwrap(FeedHistory.decode(web))
        XCTAssertTrue(fromWeb.chats.isEmpty)
        let merged = decoded.merged(with: fromWeb)
        XCTAssertEqual(merged.termsKeys["e1"], Data([2]), "merging keeps this device's keys")
        XCTAssertEqual(merged.chats.count, 2)
        XCTAssertEqual(merged.deleted, [3, 9])
        let mergedDeleting = merged.merged(with: FeedHistory(deleted: [5]))
        XCTAssertEqual(mergedDeleting.chats.map(\.messageId), [6])
    }

    // MARK: Chats

    func testChatNamesAndOrder() {
        let me = "a"
        let direct = ChatRecord(id: "1", isDirect: true, groupId: "g1", memberIds: ["b", "a"], createdAt: sent)
        let group = ChatRecord(id: "2", isDirect: false, groupId: "g2", memberIds: ["a", "b", "c"], createdAt: sent)
        let names = ["b": "Bob", "c": "Carol"]
        let join: ([String]) -> String = { $0.joined(separator: ", ") }
        XCTAssertEqual(ChatRules.displayName(for: direct, title: nil, me: me, names: names, unknown: "?", joiner: join), "Bob")
        XCTAssertEqual(ChatRules.displayName(for: group, title: nil, me: me, names: names, unknown: "?", joiner: join),
                       "Bob, Carol")
        XCTAssertEqual(ChatRules.displayName(for: group, title: "Cousins", me: me, names: names, unknown: "?",
                                             joiner: join), "Cousins")
        let titleMessage = ChatMessage(messageId: 1, groupId: "g1", senderUser: "b", senderDevice: "d",
                                       content: .title("Ignored"), receivedAt: sent, fromBackup: false)
        XCTAssertNil(ChatRules.storedTitle(for: direct, titleMessage: titleMessage), "direct chats have no title")

        let newer = ChatMessage(messageId: 9, groupId: "g1", senderUser: "b", senderDevice: "d",
                                content: .message(ChatPayload(id: "m", body: "", attachments: [], replyTo: nil,
                                                              sentAt: sent.addingTimeInterval(60))),
                                receivedAt: sent, fromBackup: false)
        let sorted = ChatRules.sorted([ChatSummary(chat: group, title: nil, lastMessage: nil, unread: 0),
                                       ChatSummary(chat: direct, title: nil, lastMessage: newer, unread: 1)])
        XCTAssertEqual(sorted.map(\.id), ["1", "2"])

        XCTAssertEqual(ChatRules.eligiblePeople(familyMembers: ["a", "b"], activeEventMembers: ["C", "b"], me: "a"),
                       ["b", "c"])
        XCTAssertEqual(ChatRules.addable(to: group, eligible: ["b", "d"]), ["d"])
        XCTAssertEqual(ChatRules.addable(to: direct, eligible: ["d"]), [])
        XCTAssertEqual(ChatRules.directChat(with: "B", in: [group, direct], me: "a")?.id, "1")
        XCTAssertTrue(ChatRules.isDirect(selection: ["b"]))
        XCTAssertFalse(ChatRules.isDirect(selection: ["b", "c"]))
        let photo = ChatPayload(id: "p", body: " ", attachments: [.init(path: "g/x", mime: "image/jpeg", width: 1,
                                                                        height: 1, key: key)],
                                replyTo: nil, sentAt: sent)
        XCTAssertEqual(ChatRules.preview(of: photo, photoText: "Photo"), "Photo")
    }

    // MARK: Tracker

    private func entry(_ id: String, author: String, subject: String, status: TermsStatus, audience: TermsAudience,
                       at seconds: Double) -> TermsEntry {
        TermsEntry(record: TermsEntryRecord(id: id, authorId: author, familyId: "f", audience: audience,
                                            groupId: audience == .onlyMe ? nil : "g", ciphertext: Data([1]),
                                            updatedAt: Date(timeIntervalSince1970: seconds)),
                   payload: TermsEntryPayload(entryId: id, subjectUser: subject, status: status, note: "",
                                              since: ""))
    }

    func testCircleIsEveryoneWhoseNewestEntryIsGreatOrFine() {
        let entries = [
            entry("1", author: "a", subject: "b", status: .great, audience: .onlyMe, at: 1),
            entry("2", author: "a", subject: "c", status: .fine, audience: .family, at: 2),
            entry("3", author: "a", subject: "c", status: .notTalking, audience: .onlyMe, at: 3),   // newest for c
            entry("4", author: "a", subject: "d", status: .cool, audience: .pair, at: 4),
            entry("5", author: "a", subject: "e", status: .great, audience: .family, at: 5),          // e left the family
            entry("6", author: "x", subject: "d", status: .great, audience: .family, at: 6),          // someone else's
        ]
        let family: Set<String> = ["a", "b", "c", "d", "x"]
        XCTAssertEqual(TermsRules.circleMembers(entries, author: "a", familyMembers: family), ["b"])
        XCTAssertFalse(TermsRules.usesCircle(entries, author: "a"))
        XCTAssertEqual(TermsRules.wantedCircle(entries, author: "a", familyMembers: family), [],
                       "no circle entry: nobody is listed")
        let withCircle = entries + [entry("7", author: "a", subject: "d", status: .fine, audience: .circle, at: 7)]
        XCTAssertEqual(TermsRules.wantedCircle(withCircle, author: "a", familyMembers: family), ["b", "d"])
        XCTAssertEqual(TermsRules.mine(withCircle, me: "a").first?.id, "7")
        XCTAssertEqual(TermsRules.sharedWithMe(withCircle, me: "a").map(\.id), ["6"])
        XCTAssertTrue(TermsStatus.great.isGoodTerms)
        XCTAssertFalse(TermsStatus.complicated.isGoodTerms)
    }

    func testAudienceChangePlan() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // First pass: send everything to everyone; nobody left.
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b"], keyed: [], lastResend: nil, now: now),
                       TermsKeyPlan(rekey: false, resendAll: true))
        // Nothing changed.
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b"], keyed: ["a", "b"],
                                          lastResend: KeyResend(at: now, devices: ["a", "b"]), now: now),
                       TermsKeyPlan(rekey: false, resendAll: false))
        // A device joined: re-send current keys.
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b", "c"], keyed: ["a", "b"], lastResend: nil, now: now),
                       TermsKeyPlan(rekey: false, resendAll: true))
        // A device left: re-key.
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a"], keyed: ["a", "b"], lastResend: nil, now: now).rekey, true)
        // Daily: membership changed since the last full re-send a day ago.
        let dayAgo = now.addingTimeInterval(-TermsKeyPlan.dailyInterval)
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b"], keyed: ["a", "b"],
                                          lastResend: KeyResend(at: dayAgo, devices: ["a"]), now: now),
                       TermsKeyPlan(rekey: false, resendAll: true))
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b"], keyed: ["a", "b"],
                                          lastResend: KeyResend(at: now.addingTimeInterval(-60), devices: ["a"]),
                                          now: now),
                       TermsKeyPlan(rekey: false, resendAll: false), "not before a day has passed")
        XCTAssertEqual(TermsRules.keyPlan(devices: ["a", "b"], keyed: ["a", "b"],
                                          lastResend: KeyResend(at: dayAgo, devices: ["a", "b"]), now: now),
                       TermsKeyPlan(rekey: false, resendAll: false), "not when nothing changed")
    }

    func testWhoCanReadAnEntry() {
        func record(_ audience: TermsAudience) -> TermsEntryRecord {
            TermsEntryRecord(id: "e", authorId: "a", familyId: "f", audience: audience,
                             groupId: audience == .onlyMe ? nil : "g", ciphertext: Data([1]), updatedAt: Date())
        }
        XCTAssertTrue(TermsRules.canRead(record(.onlyMe), viewer: "a", trackerEnabled: true, audienceMembers: []))
        XCTAssertFalse(TermsRules.canRead(record(.onlyMe), viewer: "b", trackerEnabled: true, audienceMembers: ["b"]))
        XCTAssertTrue(TermsRules.canRead(record(.circle), viewer: "b", trackerEnabled: true, audienceMembers: ["a", "b"]))
        XCTAssertFalse(TermsRules.canRead(record(.circle), viewer: "c", trackerEnabled: true, audienceMembers: ["a", "b"]))
        XCTAssertFalse(TermsRules.canRead(record(.family), viewer: "a", trackerEnabled: false, audienceMembers: ["a"]),
                       "nothing is shown while the tracker is off")
        XCTAssertTrue(TermsRules.isValidSubject("B", author: "a", familyMembers: ["a", "b"]))
        XCTAssertFalse(TermsRules.isValidSubject("a", author: "a", familyMembers: ["a", "b"]))
        XCTAssertFalse(TermsRules.isValidSubject("z", author: "a", familyMembers: ["a", "b"]))
    }

    // MARK: Joint events

    func testJointEventAccess() {
        let event = JointEventRecord(id: "e", title: "Wedding", status: .active, createdByFamily: "f1",
                                     createdAt: sent, familyIds: ["f1", "f2"])
        let child = JointEventAccess(event: event, isMember: true, myRoles: ["f2": .child])
        XCTAssertTrue(child.canPost)
        XCTAssertFalse(child.canEditSchedule)
        XCTAssertFalse(child.canArchive)
        let outsider = JointEventAccess(event: event, isMember: false, myRoles: ["f3": .admin])
        XCTAssertFalse(outsider.canJoin)
        XCTAssertFalse(outsider.canArchive)
        let admin = JointEventAccess(event: event, isMember: false, myRoles: ["f1": .admin])
        XCTAssertTrue(admin.canJoin)
        XCTAssertTrue(admin.canInviteFamily)
        XCTAssertFalse(admin.canEditSchedule, "admins edit the schedule once they join")
        XCTAssertTrue(admin.canDeleteOthersPosts)
        XCTAssertFalse(child.canDeleteOthersPosts)
        XCTAssertTrue(JointEventRules.canCreate(role: .admin))
        XCTAssertFalse(JointEventRules.canCreate(role: .adult))

        let archived = JointEventRecord(id: "z", title: "Aufruf", status: .archived, createdByFamily: nil,
                                        createdAt: sent, familyIds: ["f1"])
        XCTAssertEqual(JointEventRules.sorted([archived, event]).map(\.id), ["e", "z"])
        let archivedAccess = JointEventAccess(event: archived, isMember: true, myRoles: ["f1": .admin])
        XCTAssertFalse(archivedAccess.canPost)
        XCTAssertFalse(archivedAccess.canJoin)
        XCTAssertTrue(archivedAccess.canLeave)
        XCTAssertTrue(archivedAccess.canDeleteOthersPosts, "removing posts stays possible after archiving")
        XCTAssertEqual(JointEventRules.sanitizeLinkCode(" abcd-2345 "), "ABCD2345")
    }

    func testLinkedFamiliesText() {
        let english: (String, String) -> String = { "\($0) and \($1)" }
        let yiddish: (String, String) -> String = { "\($0) און \($1)" }
        var event = JointEventRecord(id: "e", title: "Wedding", status: .active, createdByFamily: "f2",
                                     createdAt: sent, familyIds: ["f1", "f2"],
                                     familyNames: ["f1": "Klein", "f2": "Breuer"])
        XCTAssertEqual(JointEventRules.familiesText(event, ownNames: [:], unknown: "Another family", and: english),
                       "Breuer and Klein", "the creating family first")
        XCTAssertEqual(JointEventRules.familiesText(event, ownNames: [:], unknown: "x", and: yiddish),
                       "Breuer און Klein")
        // Own families' names win; a hidden name falls back.
        event = JointEventRecord(id: "e", title: "Wedding", status: .active, createdByFamily: "f1",
                                 createdAt: sent, familyIds: ["f1", "f2", "f3", "f4"],
                                 familyNames: ["f2": "Weiss", "f3": "Adler"])
        XCTAssertEqual(JointEventRules.familiesText(event, ownNames: ["f1": "Breuer"], unknown: "Another family",
                                                    and: english),
                       "Breuer, Adler, Another family and Weiss")
        let single = JointEventRecord(id: "s", title: "Aufruf", status: .active, createdByFamily: nil,
                                      createdAt: sent, familyIds: ["f9"])
        XCTAssertEqual(JointEventRules.familiesText(single, ownNames: [:], unknown: "Another family", and: english),
                       "Another family")
    }

    func testScheduleGroupingAndValidation() {
        let calendar = TestDates.gregorianUTC
        func item(_ title: String, _ day: Int, _ hour: Int) -> ScheduleItemRecord {
            ScheduleItemRecord(id: title, eventId: "e", title: title,
                               startsAt: TestDates.date(2027, 6, day, hour: hour), endsAt: nil, location: "",
                               notes: "", createdBy: nil)
        }
        let days = ScheduleGrouping.groupByDay([item("Seudah", 13, 20), item("Vort", 10, 19), item("Chuppah", 13, 18)],
                                               calendar: calendar)
        XCTAssertEqual(days.map { $0.items.map(\.title) }, [["Vort"], ["Chuppah", "Seudah"]])
        let start = TestDates.noon(2027, 6, 13)
        XCTAssertTrue(ScheduleGrouping.isValid(ScheduleItemDraft(title: "Chuppah", startsAt: start, endsAt: nil,
                                                                 location: "", notes: "")))
        XCTAssertFalse(ScheduleGrouping.isValid(ScheduleItemDraft(title: "  ", startsAt: start, endsAt: nil,
                                                                  location: "", notes: "")))
        XCTAssertFalse(ScheduleGrouping.isValid(ScheduleItemDraft(title: "x", startsAt: start,
                                                                  endsAt: start.addingTimeInterval(-60),
                                                                  location: "", notes: "")))
    }
}
