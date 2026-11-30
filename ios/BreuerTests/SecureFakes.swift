import Foundation
@testable import Breuer

// In-memory stand-ins for the server, the Keychain vault, the SwiftData
// store and the clock. FakeBackend follows the rules of
// supabase/migrations/20261129000002_encryption.sql that the protocol
// depends on: the epoch compare-and-set, no device-list or backup rollback,
// one-time key packages before the last-resort one, revoked devices; for
// chats, joint events and the tracker: who may chat with whom, direct chats
// unique per pair, web devices refused in chat groups, the joint-event RPCs
// and archiving, and the row-level security of `terms_entries`; from the
// later migrations: who may delete posts and encrypted photos
// (`is_group_family_admin`, event feeds included) and the linked families'
// names visible to people who can see a joint event.

actor FakeBackend {
    struct KeyPackageRow { let id: Int; let deviceId: String; let data: Data; let lastResort: Bool }
    struct LinkRow { let id: String; let userId: String; let request: Data; var response: Data?; let expiresAt: Date }
    struct WelcomeRow { let record: WelcomeRecord; let recipient: String }
    struct GroupRow {
        var kind: GroupKind
        var familyId: String?
        var chatId: String?
        var eventId: String?
        var owner: String?
        var epoch: UInt64
    }
    struct ChatRow { let id: String; let isDirect: Bool; let directKey: String?; let createdAt: Date }
    struct EventRow { let id: String; let title: String; var status: JointEventStatus; let family: String; let createdAt: Date }

    var devices: [String: DeviceRecord] = [:]
    var lists: [String: SignedListRecord] = [:]
    var backups: [String: BackupRecord] = [:]
    var keyPackages: [KeyPackageRow] = []
    var groups: [String: GroupRow] = [:]
    var groupMembers: [String: Set<String>] = [:]
    /// family id -> user -> role
    var families: [String: [String: MemberRole]] = [:]
    var chats: [String: ChatRow] = [:]
    var chatMembers: [String: Set<String>] = [:]
    var events: [String: EventRow] = [:]
    var eventFamilies: [String: Set<String>] = [:]
    var eventMembers: [String: Set<String>] = [:]
    var eventLinks: [String: (eventId: String, used: Bool)] = [:]
    var schedule: [String: ScheduleItemRecord] = [:]
    var trackerOn: Set<String> = []
    var terms: [String: TermsEntryRecord] = [:]
    /// Key packages of web devices someone tried to claim for a chat group
    /// (the server refuses them; the apps must not even ask).
    var refusedWebChatClaims = 0
    var messages: [MessageRecord] = []
    var welcomes: [WelcomeRow] = []
    var linkRows: [String: LinkRow] = [:]
    var media: [String: Data] = [:]
    /// Who uploaded each media file (`storage.objects.owner`).
    var mediaOwners: [String: String] = [:]
    /// family id -> name (`families.name`).
    var familyNames: [String: String] = [:]
    private var nextId = 1

    /// When set, the next `postMessage` fails with `epoch_conflict` once.
    var injectEpochConflict = false

    private func newId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    private func newDate() -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(newId())) }

    // Setup helpers
    /// A family and its group (trigger `on_family_created`); everyone is an
    /// admin unless `admins` says otherwise (then the others are adults).
    func createFamily(_ familyId: String, members: [String], admins: Set<String>? = nil,
                      name: String? = nil) -> String {
        let groupId = UUID().lowercasedString
        familyNames[familyId] = name
        groups[groupId] = GroupRow(kind: .family, familyId: familyId, epoch: 0)
        groupMembers[groupId] = Set(members)
        families[familyId] = Dictionary(uniqueKeysWithValues: members.map {
            ($0, (admins?.contains($0) ?? true) ? MemberRole.admin : .adult)
        })
        return groupId
    }

    func addMember(_ user: String, to groupId: String) {
        groupMembers[groupId, default: []].insert(user)
        if let row = groups[groupId], row.kind == .family, let family = row.familyId {
            families[family, default: [:]][user] = families[family]?[user] ?? .adult
        }
    }

    /// Leaving a family also leaves its circle and pair groups and drops the
    /// person's entries there (trigger `sync_family_group_members`).
    func removeMember(_ user: String, from groupId: String) {
        groupMembers[groupId]?.remove(user)
        guard let row = groups[groupId], row.kind == .family, let family = row.familyId else { return }
        families[family]?[user] = nil
        for (id, group) in groups where group.familyId == family {
            groupMembers[id]?.remove(user)
            if (group.kind == .circle || group.kind == .pair) && group.owner == user {
                groups[id] = nil
                groupMembers[id] = nil
            }
        }
        terms = terms.filter { !($0.value.familyId == family && $0.value.authorId == user) }
    }
    func epoch(of groupId: String) -> UInt64 { groups[groupId]?.epoch ?? 0 }
    func setInjectEpochConflict(_ value: Bool) { injectEpochConflict = value }
    /// What a malicious server could do: replace a person's stored list.
    func replaceList(of user: String, with record: SignedListRecord) { lists[user] = record }
    func messageCount(kind: String) -> Int { messages.filter { $0.kind == kind }.count }
    func keyPackageCount(deviceId: String, lastResort: Bool) -> Int {
        keyPackages.filter { $0.deviceId == deviceId && $0.lastResort == lastResort }.count
    }
    func ciphertexts() -> [Data] {
        messages.map(\.ciphertext) + Array(media.values) + terms.values.map(\.ciphertext)
    }
    func group(_ id: String) -> GroupRow? { groups[id] }
    func termsRows() -> [TermsEntryRecord] { Array(terms.values) }
    func linkFamily(_ familyId: String, toEvent eventId: String) { eventFamilies[eventId, default: []].insert(familyId) }

    // SecureServer, for `user`
    func registerDevice(user: String, id: String, platform: DevicePlatform, label: String?, key: Data) throws {
        guard devices[id] == nil else { throw FakeError.duplicate }
        devices[id] = DeviceRecord(id: id, userId: user, platform: platform.rawValue, label: label,
                                   signatureKey: key, createdAt: Date(timeIntervalSince1970: Double(newId())),
                                   revokedAt: nil)
    }

    func device(id: String) -> DeviceRecord? { devices[id] }

    func devices(userIds: [String]) -> [DeviceRecord] {
        devices.values.filter { userIds.contains($0.userId) }
    }

    func revokeDevice(user: String, id: String) throws {
        guard let row = devices[id], row.userId == user else { throw FakeError.denied }
        devices[id] = DeviceRecord(id: row.id, userId: row.userId, platform: row.platform, label: row.label,
                                   signatureKey: row.signatureKey, createdAt: row.createdAt, revokedAt: Date())
    }

    func deviceLists(userIds: [String]) -> [SignedListRecord] { userIds.compactMap { lists[$0] } }

    func publishDeviceList(user: String, version: UInt64, signed: Data) throws {
        if let current = lists[user], current.version >= version { throw ServerFailure.versionRollback }
        lists[user] = SignedListRecord(userId: user, version: version, signedList: signed)
    }

    func backup(user: String) -> BackupRecord? { backups[user] }

    func putBackup(user: String, version: UInt64, blob: Data) throws {
        if let current = backups[user], current.version >= version { throw ServerFailure.versionRollback }
        backups[user] = BackupRecord(version: version, blob: blob)
    }

    func keyPackageStock(deviceId: String) -> KeyPackageStock {
        KeyPackageStock(oneTime: keyPackageCount(deviceId: deviceId, lastResort: false),
                        hasLastResort: keyPackageCount(deviceId: deviceId, lastResort: true) > 0)
    }

    func uploadKeyPackages(user: String, deviceId: String, packages: [Data], lastResort: Bool) throws {
        guard let row = devices[deviceId], row.userId == user, !row.isRevoked else { throw FakeError.denied }
        if lastResort {
            guard packages.count == 1, keyPackageCount(deviceId: deviceId, lastResort: true) == 0 else {
                throw FakeError.duplicate
            }
        }
        for package in packages {
            keyPackages.append(KeyPackageRow(id: newId(), deviceId: deviceId, data: package, lastResort: lastResort))
        }
    }

    func claimKeyPackage(user: String, deviceId: String, groupId: String) throws -> Data {
        guard groupMembers[groupId]?.contains(user) == true else { throw FakeError.denied }
        guard let device = devices[deviceId], !device.isRevoked else { throw ServerFailure.deviceRevoked }
        if device.platform == "web", groups[groupId]?.kind.isChat == true {
            refusedWebChatClaims += 1
            throw FakeError.denied
        }
        guard groupMembers[groupId]?.contains(device.userId) == true else { throw FakeError.denied }
        if let index = keyPackages.firstIndex(where: { $0.deviceId == deviceId && !$0.lastResort }) {
            return keyPackages.remove(at: index).data
        }
        if let lastResort = keyPackages.first(where: { $0.deviceId == deviceId && $0.lastResort }) {
            return lastResort.data
        }
        throw ServerFailure.noKeyPackage
    }

    func familyGroup(familyId: String) -> GroupRecord? {
        groups.first { $0.value.kind == .family && $0.value.familyId == familyId }
            .map { GroupRecord(id: $0.key, epoch: $0.value.epoch, kind: .family) }
    }

    func group(id: String) -> GroupRecord? { groups[id].map { GroupRecord(id: id, epoch: $0.epoch, kind: $0.kind) } }

    func groupMembers(groupId: String) -> [String] { Array(groupMembers[groupId] ?? []) }

    func postMessage(user: String, groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) throws -> (id: Int64, epoch: UInt64) {
        guard var group = groups[groupId], groupMembers[groupId]?.contains(user) == true else { throw FakeError.denied }
        guard let device = devices[senderDevice], device.userId == user, !device.isRevoked else { throw FakeError.denied }
        if device.platform == "web", group.kind.isChat { throw FakeError.denied }
        if kind == "application", let event = group.eventId, events[event]?.status == .archived {
            throw FakeError.denied
        }
        if injectEpochConflict {
            injectEpochConflict = false
            throw ServerFailure.epochConflict
        }
        guard epoch == group.epoch else { throw ServerFailure.epochConflict }
        if kind == "commit" {
            group.epoch += 1
            groups[groupId] = group
        }
        let id = Int64(newId())
        messages.append(MessageRecord(id: id, groupId: groupId, epoch: epoch, kind: kind, senderUser: user,
                                      senderDevice: senderDevice, ciphertext: ciphertext, createdAt: Date()))
        return (id, group.epoch)
    }

    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) -> [MessageRecord] {
        Array(messages
            .filter { row in row.groupId == groupId && row.id > afterId && (minEpoch.map { row.epoch >= $0 } ?? true) }
            .sorted { $0.id < $1.id }
            .prefix(limit))
    }

    func existingMessageIds(groupId: String, among ids: [Int64]) -> Set<Int64> {
        Set(messages.filter { $0.groupId == groupId && ids.contains($0.id) }.map(\.id))
    }

    /// "mls messages: sender or family admin deletes application messages".
    func deleteMessage(user: String, id: Int64) throws {
        guard let row = messages.first(where: { $0.id == id }), row.kind == "application",
              row.senderUser == user || isGroupFamilyAdmin(user, row.groupId) else { throw FakeError.denied }
        messages.removeAll { $0.id == id }
    }

    /// `is_group_family_admin`: an admin of the family of a family group, or
    /// of a family linked to the event of an event feed (not its chat).
    private func isGroupFamilyAdmin(_ user: String, _ groupId: String) -> Bool {
        guard let group = groups[groupId] else { return false }
        switch group.kind {
        case .family: return group.familyId.map { role(user, in: $0) == .admin } ?? false
        case .eventFeed: return group.eventId.map { isLinkedAdmin(user, $0) } ?? false
        default: return false
        }
    }

    func welcomes(deviceId: String) -> [WelcomeRecord] {
        welcomes.filter { $0.recipient == deviceId }.map(\.record)
    }

    func sendWelcome(user: String, recipientDevice: String, groupId: String, welcome: Data) throws {
        guard groupMembers[groupId]?.contains(user) == true,
              let device = devices[recipientDevice], !device.isRevoked,
              groupMembers[groupId]?.contains(device.userId) == true,
              !(device.platform == "web" && groups[groupId]?.kind.isChat == true) else { throw FakeError.denied }
        welcomes.append(WelcomeRow(record: WelcomeRecord(id: UUID().lowercasedString, groupId: groupId, welcome: welcome),
                                   recipient: recipientDevice))
    }

    func deleteWelcome(id: String) { welcomes.removeAll { $0.record.id == id } }

    func createLinkRequest(user: String, request: Data) -> String {
        let id = UUID().lowercasedString
        linkRows[id] = LinkRow(id: id, userId: user, request: request, response: nil,
                               expiresAt: Date().addingTimeInterval(600))
        return id
    }

    func linkRequests(user: String) -> [LinkRequestRecord] {
        linkRows.values.filter { $0.userId == user }.map {
            LinkRequestRecord(id: $0.id, request: $0.request, response: $0.response, expiresAt: $0.expiresAt)
        }
    }

    func respond(user: String, id: String, response: Data) throws {
        guard var row = linkRows[id], row.userId == user else { throw FakeError.denied }
        row.response = response
        linkRows[id] = row
    }

    func deleteLinkRequest(id: String) { linkRows[id] = nil }

    func upload(user: String, path: String, data: Data) throws {
        guard media[path] == nil else { throw FakeError.duplicate }
        media[path] = data
        mediaOwners[path] = user
    }

    func download(path: String) throws -> Data {
        guard let data = media[path] else { throw FakeError.missing }
        return data
    }

    /// Storage deletes what the policies allow (the uploader, or a family
    /// admin of the group the folder belongs to) and quietly skips the rest.
    func remove(user: String, paths: [String]) {
        for path in paths {
            let groupId = String(path.split(separator: "/").first ?? "")
            guard mediaOwners[path] == user || isGroupFamilyAdmin(user, groupId) else { continue }
            media[path] = nil
            mediaOwners[path] = nil
        }
    }

    // MARK: Chats

    private func sharesFamily(_ a: String, _ b: String) -> Bool {
        families.values.contains { $0[a] != nil && $0[b] != nil }
    }

    /// `can_chat_with`: a shared family, or an active joint event both joined.
    func canChat(_ me: String, with other: String) -> Bool {
        if sharesFamily(me, other) { return true }
        return eventMembers.contains { id, members in
            members.contains(me) && members.contains(other) && events[id]?.status == .active
        }
    }

    func createChat(user: String, memberIds: [String], isDirect: Bool) throws -> (chatId: String, groupId: String) {
        let people = Set(memberIds + [user])
        guard people.count >= 2, people.count <= 256 else { throw FakeError.denied }
        for other in people where other != user {
            guard canChat(user, with: other) else { throw FakeError.denied }
        }
        var chatId: String
        if isDirect {
            guard people.count == 2 else { throw FakeError.denied }
            let key = people.sorted().joined(separator: ":")
            if let existing = chats.values.first(where: { $0.directKey == key }) {
                chatId = existing.id
            } else {
                chatId = UUID().lowercasedString
                chats[chatId] = ChatRow(id: chatId, isDirect: true, directKey: key, createdAt: newDate())
            }
        } else {
            chatId = UUID().lowercasedString
            chats[chatId] = ChatRow(id: chatId, isDirect: false, directKey: nil, createdAt: newDate())
        }
        let groupId: String
        if let existing = groups.first(where: { $0.value.kind == .chat && $0.value.chatId == chatId })?.key {
            groupId = existing
        } else {
            groupId = UUID().lowercasedString
            groups[groupId] = GroupRow(kind: .chat, chatId: chatId, epoch: 0)
        }
        chatMembers[chatId, default: []].formUnion(people)
        groupMembers[groupId, default: []].formUnion(people)
        return (chatId, groupId)
    }

    private func chatGroupId(_ chatId: String) -> String? {
        groups.first { $0.value.kind == .chat && $0.value.chatId == chatId }?.key
    }

    func addChatMember(user: String, chatId: String, other: String) throws {
        guard chatMembers[chatId]?.contains(user) == true, let chat = chats[chatId], !chat.isDirect,
              canChat(user, with: other), let groupId = chatGroupId(chatId) else { throw FakeError.denied }
        chatMembers[chatId, default: []].insert(other)
        groupMembers[groupId, default: []].insert(other)
    }

    func leaveChat(user: String, chatId: String) {
        chatMembers[chatId]?.remove(user)
        if let groupId = chatGroupId(chatId) { groupMembers[groupId]?.remove(user) }
        if chatMembers[chatId]?.isEmpty ?? true {
            chats[chatId] = nil
            if let groupId = chatGroupId(chatId) {
                groups[groupId] = nil
                messages.removeAll { $0.groupId == groupId }
            }
        }
    }

    func chats(user: String) -> [ChatRecord] {
        chats.values.compactMap { chat in
            guard let members = chatMembers[chat.id], members.contains(user),
                  let groupId = chatGroupId(chat.id) else { return nil }
            return ChatRecord(id: chat.id, isDirect: chat.isDirect, groupId: groupId, memberIds: Array(members),
                              createdAt: chat.createdAt)
        }
    }

    func chatCount() -> Int { chats.count }

    // MARK: Joint events

    private func role(_ user: String, in family: String) -> MemberRole? { families[family]?[user] }

    private func isLinkedMember(_ user: String, _ event: String) -> Bool {
        (eventFamilies[event] ?? []).contains { role(user, in: $0) != nil }
    }

    private func isLinkedAdmin(_ user: String, _ event: String) -> Bool {
        (eventFamilies[event] ?? []).contains { role(user, in: $0) == .admin }
    }

    private func canSee(_ user: String, _ event: String) -> Bool {
        eventMembers[event]?.contains(user) == true || isLinkedMember(user, event)
    }

    private func eventGroupIds(_ event: String) -> [String] {
        groups.filter { $0.value.eventId == event }.map(\.key)
    }

    private func setEventMember(_ user: String, _ event: String, present: Bool) {
        if present {
            eventMembers[event, default: []].insert(user)
        } else {
            eventMembers[event]?.remove(user)
        }
        for groupId in eventGroupIds(event) {
            if present {
                groupMembers[groupId, default: []].insert(user)
            } else {
                groupMembers[groupId]?.remove(user)
            }
        }
    }

    func createJointEvent(user: String, familyId: String, title: String) throws -> String {
        guard role(user, in: familyId) == .admin else { throw FakeError.denied }
        let id = UUID().lowercasedString
        events[id] = EventRow(id: id, title: title, status: .active, family: familyId, createdAt: newDate())
        eventFamilies[id] = [familyId]
        groups[UUID().lowercasedString] = GroupRow(kind: .eventFeed, eventId: id, epoch: 0)
        groups[UUID().lowercasedString] = GroupRow(kind: .eventChat, eventId: id, epoch: 0)
        setEventMember(user, id, present: true)
        return id
    }

    func createJointEventLink(user: String, eventId: String) throws -> String {
        guard isLinkedAdmin(user, eventId), events[eventId]?.status == .active else { throw FakeError.denied }
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        let code = String((0..<8).map { _ in alphabet.randomElement()! })
        eventLinks[code] = (eventId, false)
        return code
    }

    func acceptJointEventLink(user: String, code: String, familyId: String) throws -> String {
        guard role(user, in: familyId) == .admin, let link = eventLinks[code], !link.used,
              events[link.eventId]?.status == .active,
              eventFamilies[link.eventId]?.contains(familyId) != true else { throw FakeError.denied }
        eventLinks[code] = (link.eventId, true)
        eventFamilies[link.eventId, default: []].insert(familyId)
        return link.eventId
    }

    func joinJointEvent(user: String, eventId: String) throws {
        guard isLinkedMember(user, eventId), events[eventId]?.status == .active else { throw FakeError.denied }
        setEventMember(user, eventId, present: true)
    }

    func leaveJointEvent(user: String, eventId: String) { setEventMember(user, eventId, present: false) }

    func removeJointEventMember(user: String, eventId: String, member: String) throws {
        guard isLinkedAdmin(user, eventId) else { throw FakeError.denied }
        setEventMember(member, eventId, present: false)
    }

    func archiveJointEvent(user: String, eventId: String) throws {
        guard isLinkedAdmin(user, eventId) else { throw FakeError.denied }
        events[eventId]?.status = .archived
    }

    func jointEvents(user: String) -> [JointEventRecord] {
        events.values.filter { canSee(user, $0.id) }.map {
            JointEventRecord(id: $0.id, title: $0.title, status: $0.status, createdByFamily: $0.family,
                             createdAt: $0.createdAt, familyIds: Array(eventFamilies[$0.id] ?? []).sorted(),
                             familyNames: (eventFamilies[$0.id] ?? []).reduce(into: [:]) { names, family in
                                 names[family] = familyNames[family]
                             })
        }
    }

    func jointEventMembers(user: String, eventId: String) throws -> [String] {
        guard canSee(user, eventId) else { return [] }
        return Array(eventMembers[eventId] ?? []).sorted()
    }

    func eventGroups(user: String, eventId: String) -> [GroupRecord] {
        eventGroupIds(eventId).compactMap { id in
            guard groupMembers[id]?.contains(user) == true, let row = groups[id] else { return nil }
            return GroupRecord(id: id, epoch: row.epoch, kind: row.kind)
        }
    }

    private func canEditSchedule(_ user: String, _ event: String) -> Bool {
        events[event]?.status == .active && eventMembers[event]?.contains(user) == true
            && (eventFamilies[event] ?? []).contains { [.admin, .adult].contains(role(user, in: $0)) }
    }

    func schedule(user: String, eventId: String) -> [ScheduleItemRecord] {
        guard canSee(user, eventId) else { return [] }
        return schedule.values.filter { $0.eventId == eventId }.sorted { $0.startsAt < $1.startsAt }
    }

    func addScheduleItem(user: String, eventId: String, draft: ScheduleItemDraft) throws {
        guard canEditSchedule(user, eventId) else { throw FakeError.denied }
        let id = UUID().lowercasedString
        schedule[id] = ScheduleItemRecord(id: id, eventId: eventId, title: draft.title, startsAt: draft.startsAt,
                                          endsAt: draft.endsAt, location: draft.location, notes: draft.notes,
                                          createdBy: user)
    }

    func updateScheduleItem(user: String, id: String, draft: ScheduleItemDraft) throws {
        guard let item = schedule[id], canEditSchedule(user, item.eventId) else { throw FakeError.denied }
        schedule[id] = ScheduleItemRecord(id: id, eventId: item.eventId, title: draft.title, startsAt: draft.startsAt,
                                          endsAt: draft.endsAt, location: draft.location, notes: draft.notes,
                                          createdBy: item.createdBy)
    }

    func deleteScheduleItem(user: String, id: String) throws {
        guard let item = schedule[id], canEditSchedule(user, item.eventId) else { throw FakeError.denied }
        schedule[id] = nil
    }

    // MARK: Good-terms tracker

    func trackerEnabled(user: String, familyId: String) -> Bool {
        role(user, in: familyId) != nil && trackerOn.contains(familyId)
    }

    func setTracker(user: String, familyId: String, enabled: Bool) throws {
        guard role(user, in: familyId) == .admin else { throw FakeError.denied }
        if enabled { trackerOn.insert(familyId) } else { trackerOn.remove(familyId) }
    }

    func createPairGroup(user: String, familyId: String, other: String) throws -> String {
        guard trackerEnabled(user: user, familyId: familyId), other != user, role(other, in: familyId) != nil else {
            throw FakeError.denied
        }
        if let existing = groups.first(where: { id, row in
            row.kind == .pair && row.familyId == familyId
                && groupMembers[id]?.contains(user) == true && groupMembers[id]?.contains(other) == true
        }) {
            return existing.key
        }
        let id = UUID().lowercasedString
        groups[id] = GroupRow(kind: .pair, familyId: familyId, owner: user, epoch: 0)
        groupMembers[id] = [user, other]
        return id
    }

    func circleGroup(user: String, familyId: String) -> GroupRecord? {
        groups.first { $0.value.kind == .circle && $0.value.familyId == familyId && $0.value.owner == user }
            .map { GroupRecord(id: $0.key, epoch: $0.value.epoch, kind: .circle) }
    }

    func createCircleGroup(user: String, familyId: String) throws -> String {
        guard trackerEnabled(user: user, familyId: familyId) else { throw FakeError.denied }
        if let existing = circleGroup(user: user, familyId: familyId) { return existing.id }
        let id = UUID().lowercasedString
        groups[id] = GroupRow(kind: .circle, familyId: familyId, owner: user, epoch: 0)
        groupMembers[id] = [user]
        return id
    }

    func setCircleMembers(user: String, groupId: String, userIds: [String]) throws {
        guard let row = groups[groupId], row.kind == .circle, row.owner == user, let family = row.familyId,
              userIds.allSatisfy({ role($0, in: family) != nil }) else { throw FakeError.denied }
        groupMembers[groupId] = Set(userIds + [user])
    }

    /// The "terms: author and audience read" policy.
    func termsEntries(user: String, familyId: String) -> [TermsEntryRecord] {
        let enabled = trackerOn.contains(familyId)
        return terms.values.filter { row in
            row.familyId == familyId
                && TermsRules.canRead(row, viewer: user, trackerEnabled: enabled,
                                      audienceMembers: row.groupId.flatMap { groupMembers[$0] } ?? [])
        }
    }

    /// `terms_audience_ok`.
    private func audienceOK(user: String, audience: TermsAudience, groupId: String?, familyId: String) -> Bool {
        guard let groupId else { return audience == .onlyMe }
        guard let row = groups[groupId], row.familyId == familyId else { return false }
        switch audience {
        case .onlyMe: return false
        case .family: return row.kind == .family
        case .pair: return row.kind == .pair && groupMembers[groupId]?.contains(user) == true
        case .circle: return row.kind == .circle && row.owner == user
        }
    }

    func insertTerms(user: String, id: String, familyId: String, audience: TermsAudience, groupId: String?,
                     ciphertext: Data) throws {
        guard terms[id] == nil, trackerEnabled(user: user, familyId: familyId),
              audienceOK(user: user, audience: audience, groupId: groupId, familyId: familyId) else {
            throw FakeError.denied
        }
        terms[id] = TermsEntryRecord(id: id, authorId: user, familyId: familyId, audience: audience, groupId: groupId,
                                     ciphertext: ciphertext, updatedAt: newDate())
    }

    func updateTerms(user: String, id: String, audience: TermsAudience, groupId: String?, ciphertext: Data) throws {
        guard let row = terms[id], row.authorId == user, trackerEnabled(user: user, familyId: row.familyId),
              audienceOK(user: user, audience: audience, groupId: groupId, familyId: row.familyId) else {
            throw FakeError.denied
        }
        terms[id] = TermsEntryRecord(id: id, authorId: user, familyId: row.familyId, audience: audience,
                                     groupId: groupId, ciphertext: ciphertext, updatedAt: newDate())
    }

    func deleteTerms(user: String, id: String) throws {
        guard terms[id]?.authorId == user else { throw FakeError.denied }
        terms[id] = nil
    }
}

enum FakeError: Error { case duplicate, denied, missing }

/// The server as seen by one signed-in person.
struct FakeServer: SecureServer {
    let backend: FakeBackend
    let user: String

    func registerDevice(id: String, platform: DevicePlatform, label: String?, signatureKey: Data) async throws {
        try await backend.registerDevice(user: user, id: id, platform: platform, label: label, key: signatureKey)
    }
    func device(id: String) async throws -> DeviceRecord? { await backend.device(id: id) }
    func devices(userIds: [String]) async throws -> [DeviceRecord] { await backend.devices(userIds: userIds) }
    func revokeDevice(id: String) async throws { try await backend.revokeDevice(user: user, id: id) }
    func deviceLists(userIds: [String]) async throws -> [SignedListRecord] { await backend.deviceLists(userIds: userIds) }
    func publishDeviceList(version: UInt64, signed: Data) async throws {
        try await backend.publishDeviceList(user: user, version: version, signed: signed)
    }
    func backup() async throws -> BackupRecord? { await backend.backup(user: user) }
    func putBackup(version: UInt64, blob: Data) async throws {
        try await backend.putBackup(user: user, version: version, blob: blob)
    }
    func keyPackageStock(deviceId: String) async throws -> KeyPackageStock {
        await backend.keyPackageStock(deviceId: deviceId)
    }
    func uploadKeyPackages(deviceId: String, packages: [Data], lastResort: Bool) async throws {
        try await backend.uploadKeyPackages(user: user, deviceId: deviceId, packages: packages, lastResort: lastResort)
    }
    func claimKeyPackage(deviceId: String, groupId: String) async throws -> Data {
        try await backend.claimKeyPackage(user: user, deviceId: deviceId, groupId: groupId)
    }
    func familyGroup(familyId: String) async throws -> GroupRecord? { await backend.familyGroup(familyId: familyId) }
    func group(id: String) async throws -> GroupRecord? { await backend.group(id: id) }
    func groupMembers(groupId: String) async throws -> [String] { await backend.groupMembers(groupId: groupId) }
    func postMessage(groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) async throws -> (id: Int64, epoch: UInt64) {
        try await backend.postMessage(user: user, groupId: groupId, epoch: epoch, kind: kind,
                                      ciphertext: ciphertext, senderDevice: senderDevice)
    }
    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) async throws -> [MessageRecord] {
        await backend.messages(groupId: groupId, afterId: afterId, minEpoch: minEpoch, limit: limit)
    }
    func existingMessageIds(groupId: String, among ids: [Int64]) async throws -> Set<Int64> {
        await backend.existingMessageIds(groupId: groupId, among: ids)
    }
    func deleteMessage(id: Int64) async throws { try await backend.deleteMessage(user: user, id: id) }
    func welcomes(deviceId: String) async throws -> [WelcomeRecord] { await backend.welcomes(deviceId: deviceId) }
    func sendWelcome(recipientDevice: String, groupId: String, welcome: Data) async throws {
        try await backend.sendWelcome(user: user, recipientDevice: recipientDevice, groupId: groupId, welcome: welcome)
    }
    func deleteWelcome(id: String) async throws { await backend.deleteWelcome(id: id) }
    func createLinkRequest(request: Data) async throws -> String {
        await backend.createLinkRequest(user: user, request: request)
    }
    func linkRequests() async throws -> [LinkRequestRecord] { await backend.linkRequests(user: user) }
    func linkRequest(id: String) async throws -> LinkRequestRecord? {
        await backend.linkRequests(user: user).first { $0.id == id }
    }
    func respondToLinkRequest(id: String, response: Data) async throws {
        try await backend.respond(user: user, id: id, response: response)
    }
    func deleteLinkRequest(id: String) async throws { await backend.deleteLinkRequest(id: id) }
    func uploadMedia(path: String, data: Data) async throws { try await backend.upload(user: user, path: path, data: data) }
    func downloadMedia(path: String) async throws -> Data { try await backend.download(path: path) }
    func removeMedia(paths: [String]) async throws { await backend.remove(user: user, paths: paths) }

    func createChat(memberIds: [String], isDirect: Bool) async throws -> (chatId: String, groupId: String) {
        try await backend.createChat(user: user, memberIds: memberIds, isDirect: isDirect)
    }
    func addChatMember(chatId: String, userId: String) async throws {
        try await backend.addChatMember(user: user, chatId: chatId, other: userId)
    }
    func leaveChat(chatId: String) async throws { await backend.leaveChat(user: user, chatId: chatId) }
    func chats() async throws -> [ChatRecord] { await backend.chats(user: user) }
    func eventGroups(eventId: String) async throws -> [GroupRecord] {
        await backend.eventGroups(user: user, eventId: eventId)
    }
    func termsTrackerEnabled(familyId: String) async throws -> Bool {
        await backend.trackerEnabled(user: user, familyId: familyId)
    }
    func setTermsTracker(familyId: String, enabled: Bool) async throws {
        try await backend.setTracker(user: user, familyId: familyId, enabled: enabled)
    }
    func createPairGroup(familyId: String, otherUser: String) async throws -> String {
        try await backend.createPairGroup(user: user, familyId: familyId, other: otherUser)
    }
    func createCircleGroup(familyId: String) async throws -> String {
        try await backend.createCircleGroup(user: user, familyId: familyId)
    }
    func circleGroup(familyId: String) async throws -> GroupRecord? {
        await backend.circleGroup(user: user, familyId: familyId)
    }
    func setCircleMembers(groupId: String, userIds: [String]) async throws {
        try await backend.setCircleMembers(user: user, groupId: groupId, userIds: userIds)
    }
    func termsEntries(familyId: String) async throws -> [TermsEntryRecord] {
        await backend.termsEntries(user: user, familyId: familyId)
    }
    func insertTermsEntry(id: String, familyId: String, audience: TermsAudience, groupId: String?,
                          ciphertext: Data) async throws {
        try await backend.insertTerms(user: user, id: id, familyId: familyId, audience: audience, groupId: groupId,
                                      ciphertext: ciphertext)
    }
    func updateTermsEntry(id: String, audience: TermsAudience, groupId: String?, ciphertext: Data) async throws {
        try await backend.updateTerms(user: user, id: id, audience: audience, groupId: groupId, ciphertext: ciphertext)
    }
    func deleteTermsEntry(id: String) async throws { try await backend.deleteTerms(user: user, id: id) }
}

extension FakeServer: JointEventServer {
    func jointEvents() async throws -> [JointEventRecord] { await backend.jointEvents(user: user) }
    func jointEventMembers(eventId: String) async throws -> [String] {
        try await backend.jointEventMembers(user: user, eventId: eventId)
    }
    func createJointEvent(familyId: String, title: String) async throws -> String {
        try await backend.createJointEvent(user: user, familyId: familyId, title: title)
    }
    func createJointEventLink(eventId: String) async throws -> String {
        try await backend.createJointEventLink(user: user, eventId: eventId)
    }
    func acceptJointEventLink(code: String, familyId: String) async throws -> String {
        try await backend.acceptJointEventLink(user: user, code: code, familyId: familyId)
    }
    func joinJointEvent(eventId: String) async throws { try await backend.joinJointEvent(user: user, eventId: eventId) }
    func leaveJointEvent(eventId: String) async throws { await backend.leaveJointEvent(user: user, eventId: eventId) }
    func removeJointEventMember(eventId: String, userId: String) async throws {
        try await backend.removeJointEventMember(user: user, eventId: eventId, member: userId)
    }
    func archiveJointEvent(eventId: String) async throws {
        try await backend.archiveJointEvent(user: user, eventId: eventId)
    }
    func schedule(eventId: String) async throws -> [ScheduleItemRecord] {
        await backend.schedule(user: user, eventId: eventId)
    }
    func addScheduleItem(eventId: String, _ item: ScheduleItemDraft) async throws {
        try await backend.addScheduleItem(user: user, eventId: eventId, draft: item)
    }
    func updateScheduleItem(id: String, _ item: ScheduleItemDraft) async throws {
        try await backend.updateScheduleItem(user: user, id: id, draft: item)
    }
    func deleteScheduleItem(id: String) async throws { try await backend.deleteScheduleItem(user: user, id: id) }
}

/// One phone's Keychain and container.
final class FakeVault: DeviceVault, @unchecked Sendable {
    private let lock = NSLock()
    private var deviceIds: [String: String] = [:]
    private var stateKeys: [String: Data] = [:]
    private var sealed: [String: Data] = [:]
    private var backupKeys: [String: Data] = [:]
    private var pins: [String: Data] = [:]

    func deviceId(for userId: String) throws -> String? { lock.withLock { deviceIds[userId] } }
    func setDeviceId(_ deviceId: String?, for userId: String) throws { lock.withLock { deviceIds[userId] = deviceId } }
    func stateKey(for userId: String, create: Bool) throws -> Data? {
        lock.withLock {
            if let key = stateKeys[userId] { return key }
            guard create else { return nil }
            let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            stateKeys[userId] = key
            return key
        }
    }
    func loadSealedState(for userId: String) throws -> Data? { lock.withLock { sealed[userId] } }
    func saveSealedState(_ data: Data, for userId: String) throws { lock.withLock { sealed[userId] = data } }
    func backupKey(for userId: String) throws -> Data? { lock.withLock { backupKeys[userId] } }
    func setBackupKey(_ key: Data?, for userId: String) throws { lock.withLock { backupKeys[userId] = key } }
    func pinnedIdentityKey(of user: String, owner: String) throws -> Data? { lock.withLock { pins[owner + "/" + user] } }
    func pinIdentityKey(_ key: Data, of user: String, owner: String) throws {
        lock.withLock { pins[owner + "/" + user] = key }
    }
    func wipe(userId: String) throws {
        lock.withLock {
            deviceIds[userId] = nil
            stateKeys[userId] = nil
            sealed[userId] = nil
            backupKeys[userId] = nil
        }
    }
}

actor MemoryPostStore: SecureStore {
    private var posts: [Int64: FeedPost] = [:]
    private var chats: [Int64: ChatMessage] = [:]
    private var keys: [TermsKey] = []
    private var keyed: [String: Set<String>] = [:]
    private var resends: [String: KeyResend] = [:]
    private var lastRead: [String: Int64] = [:]
    private var deleted: Set<Int64> = []
    private var cursors: [String: Int64] = [:]
    private var dirty = false

    func save(_ new: [FeedPost]) async throws {
        for post in new where !deleted.contains(post.messageId) { posts[post.messageId] = post }
    }
    func markDeleted(messageIds: [Int64]) async throws {
        for id in messageIds {
            deleted.insert(id)
            posts[id] = nil
            chats[id] = nil
        }
    }
    func deletedIds() async throws -> Set<Int64> { deleted }
    func posts(groupId: String, before: (sentAt: Date, messageId: Int64)?, limit: Int) async throws -> [FeedPost] {
        let sorted = posts.values
            .filter { $0.groupId == groupId }
            .sorted { ($0.sentAt, $0.messageId) > ($1.sentAt, $1.messageId) }
        let page = sorted.filter { post in
            guard let before else { return true }
            return (post.sentAt, post.messageId) < (before.sentAt, before.messageId)
        }
        return Array(page.prefix(limit))
    }
    func allPosts() async throws -> [FeedPost] { Array(posts.values) }
    func post(messageId: Int64) async throws -> FeedPost? { posts[messageId] }
    func cursor(groupId: String) async throws -> Int64 { cursors[groupId] ?? 0 }
    func setCursor(_ id: Int64, groupId: String) async throws { cursors[groupId] = id }
    func isBackupDirty() async throws -> Bool { dirty }
    func setBackupDirty(_ value: Bool) async throws { dirty = value }

    // ChatStore
    func saveChatMessages(_ messages: [ChatMessage]) async throws {
        for message in messages where !deleted.contains(message.messageId) && chats[message.messageId] == nil {
            chats[message.messageId] = message
        }
    }
    func chatMessages(groupId: String, beforeId: Int64?, limit: Int) async throws -> [ChatMessage] {
        Array(chats.values
            .filter { message in
                message.groupId == groupId && message.payload != nil
                    && (beforeId.map { message.messageId < $0 } ?? true)
            }
            .sorted { $0.messageId > $1.messageId }
            .prefix(limit))
    }
    func chatMessage(messageId: Int64) async throws -> ChatMessage? { chats[messageId] }
    func chatMessage(groupId: String, payloadId: String) async throws -> ChatMessage? {
        chats.values.first { $0.groupId == groupId && $0.payload?.id == payloadId }
    }
    func allChatMessages() async throws -> [ChatMessage] { Array(chats.values) }
    func chatTitle(groupId: String) async throws -> ChatMessage? {
        chats.values.filter { $0.groupId == groupId && $0.title != nil }.max { $0.messageId < $1.messageId }
    }
    func unreadCount(groupId: String, afterId: Int64, excludingUser: String) async throws -> Int {
        chats.values.filter {
            $0.groupId == groupId && $0.payload != nil && $0.messageId > afterId && $0.senderUser != excludingUser
        }.count
    }
    func lastReadId(groupId: String) async throws -> Int64 { lastRead[groupId] ?? 0 }
    func setLastReadId(_ id: Int64, groupId: String) async throws { lastRead[groupId] = id }

    // TermsKeyStore
    func saveTermsKeys(_ new: [TermsKey]) async throws {
        for key in new {
            if let index = keys.firstIndex(where: { $0.entryId == key.entryId && $0.key == key.key }) {
                keys[index] = keys[index].updated(with: key)
            } else {
                keys.append(key)
            }
        }
    }
    func termsKeys(entryId: String) async throws -> [TermsKey] {
        keys.filter { $0.entryId == entryId }.sorted { $0.savedAt > $1.savedAt }
    }
    func allTermsKeys() async throws -> [TermsKey] { keys }
    func deleteTermsKeys(entryId: String) async throws { keys.removeAll { $0.entryId == entryId } }
    func keyedDevices(groupId: String) async throws -> Set<String> { keyed[groupId] ?? [] }
    func setKeyedDevices(_ devices: Set<String>, groupId: String) async throws { keyed[groupId] = devices }
    func keyResend(groupId: String) async throws -> KeyResend? { resends[groupId] }
    func setKeyResend(_ resend: KeyResend, groupId: String) async throws { resends[groupId] = resend }
}

struct ImmediateClock: SecureClock {
    /// Strictly increasing, so keys and messages saved in a row keep their order.
    private static let counter = Counter()
    func now() -> Date { Date().addingTimeInterval(Self.counter.next() * 0.001) }
    func sleep(seconds: TimeInterval) async throws {}
    func randomJitter() -> TimeInterval { 0 }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    func next() -> Double { lock.withLock { value += 1; return value } }
}

/// A phone (or, with `platform: .web`, a browser) signed in as `user`, built
/// on the real crypto core.
struct TestPhone {
    let core: SecureCore
    let vault: FakeVault
    let store: MemoryPostStore
    let user: String
    let platform: DevicePlatform
    /// The joint-event RPCs as this person.
    let events: FakeServer

    init(user: String, backend: FakeBackend, vault: FakeVault = FakeVault(), store: MemoryPostStore = MemoryPostStore(),
         platform: DevicePlatform = .ios) {
        self.user = user
        self.vault = vault
        self.store = store
        self.platform = platform
        events = FakeServer(backend: backend, user: user)
        core = SecureCore(userId: user, platform: platform, deviceLabel: "Test phone",
                          server: FakeServer(backend: backend, user: user),
                          toolkit: BreuerCryptoToolkit(), vault: vault, store: store, clock: ImmediateClock())
    }

    /// Same phone, as after the app was relaunched.
    func relaunched(backend: FakeBackend) -> TestPhone {
        TestPhone(user: user, backend: backend, vault: vault, store: store, platform: platform)
    }
}
