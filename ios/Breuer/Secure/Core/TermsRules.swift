import Foundation

// Pure decisions for the good-terms tracker (docs/CLIENT-PROTOCOL.md,
// section 9), kept apart from I/O so they can be unit-tested.

/// A tracker entry as this phone sees it: the server row and, when this
/// phone has its key, the decrypted contents.
struct TermsEntry: Hashable, Sendable, Identifiable {
    let record: TermsEntryRecord
    /// Nil while the key has not arrived (or the entry cannot be read).
    let payload: TermsEntryPayload?
    /// The key that opened it (the author sends this one to the audience).
    let openedWith: Data?

    init(record: TermsEntryRecord, payload: TermsEntryPayload?, openedWith: Data? = nil) {
        self.record = record
        self.payload = payload
        self.openedWith = openedWith
    }

    var id: String { record.id }
    var isReadable: Bool { payload != nil }
}

enum TermsRules {
    /// Who may read a row: the author, or (except for "only me") the members
    /// of its audience group, and only while the family has the tracker on.
    /// Mirrors the "terms: author and audience read" policy.
    static func canRead(_ record: TermsEntryRecord, viewer: String, trackerEnabled: Bool,
                        audienceMembers: Set<String>) -> Bool {
        guard trackerEnabled else { return false }
        if record.authorId == viewer.lowercased() { return true }
        guard record.audience != .onlyMe, record.groupId != nil else { return false }
        return audienceMembers.contains(viewer.lowercased())
    }

    /// The author's newest readable entry per person (by last update).
    static func newestBySubject(_ entries: [TermsEntry], author: String) -> [String: TermsEntry] {
        var newest: [String: TermsEntry] = [:]
        for entry in entries where entry.record.authorId == author.lowercased() {
            guard let subject = entry.payload?.subjectUser else { continue }
            if let known = newest[subject] {
                let newer = (entry.record.updatedAt, entry.record.id) > (known.record.updatedAt, known.record.id)
                if !newer { continue }
            }
            newest[subject] = entry
        }
        return newest
    }

    /// Everyone whose newest entry from `author` is great or fine, among the
    /// family's current members (never the author).
    static func circleMembers(_ entries: [TermsEntry], author: String, familyMembers: Set<String>) -> Set<String> {
        let me = author.lowercased()
        let family = Set(familyMembers.map { $0.lowercased() })
        return Set(newestBySubject(entries, author: me)
            .filter { $0.key != me && family.contains($0.key) && ($0.value.payload?.status.isGoodTerms ?? false) }
            .map(\.key))
    }

    /// The circle is kept in step only while the author has an entry for that
    /// audience; otherwise its list would show the server (and the people on
    /// it) who the author is on good terms with for no reason.
    static func usesCircle(_ entries: [TermsEntry], author: String) -> Bool {
        entries.contains { $0.record.authorId == author.lowercased() && $0.record.audience == .circle }
    }

    /// The people the circle group should hold.
    static func wantedCircle(_ entries: [TermsEntry], author: String, familyMembers: Set<String>) -> Set<String> {
        usesCircle(entries, author: author)
            ? circleMembers(entries, author: author, familyMembers: familyMembers)
            : []
    }

    /// Entries others shared with this person, newest first.
    static func sharedWithMe(_ entries: [TermsEntry], me: String) -> [TermsEntry] {
        entries
            .filter { $0.record.authorId != me.lowercased() }
            .sorted { ($0.record.updatedAt, $0.record.id) > ($1.record.updatedAt, $1.record.id) }
    }

    /// This person's own entries, newest first.
    static func mine(_ entries: [TermsEntry], me: String) -> [TermsEntry] {
        entries
            .filter { $0.record.authorId == me.lowercased() }
            .sorted { ($0.record.updatedAt, $0.record.id) > ($1.record.updatedAt, $1.record.id) }
    }

    /// A pair entry must be about the other person of the pair; the subject
    /// can never be the author.
    static func isValidSubject(_ subject: String, author: String, familyMembers: Set<String>) -> Bool {
        let subject = subject.lowercased()
        return subject != author.lowercased() && familyMembers.contains { $0.lowercased() == subject }
    }

    /// The keys that may open `record`: sent by its author (or restored from
    /// this person's own backup), in its audience group; newest first.
    static func usableKeys(_ keys: [TermsKey], for record: TermsEntryRecord) -> [TermsKey] {
        keys
            .filter { $0.entryId == record.id }
            .filter { $0.senderUser == nil || $0.senderUser == record.authorId }
            .filter { $0.groupId == nil || record.audience == .onlyMe || $0.groupId == record.groupId }
            .sorted { $0.savedAt > $1.savedAt }
    }

    /// What the author does for one audience group (section 9, "Audience
    /// changes"). `devices`: the group's devices now (without this one);
    /// `keyed`: those that had the keys after the last pass (empty before
    /// the first).
    static func keyPlan(devices: Set<String>, keyed: Set<String>, lastResend: KeyResend?, now: Date) -> TermsKeyPlan {
        let left = !keyed.isEmpty && !keyed.subtracting(devices).isEmpty
        let joined = !devices.subtracting(keyed).isEmpty
        let daily = lastResend.map {
            now.timeIntervalSince($0.at) >= TermsKeyPlan.dailyInterval && $0.devices != devices
        } ?? false
        return TermsKeyPlan(rekey: left, resendAll: joined || daily)
    }
}

/// See `TermsRules.keyPlan`.
struct TermsKeyPlan: Equatable, Sendable {
    static let dailyInterval: TimeInterval = 24 * 60 * 60

    /// Re-encrypt every entry with a new key and send the new keys.
    var rekey: Bool
    /// Send every current key again.
    var resendAll: Bool
}

/// When the author last sent every key of a group, and to which devices.
struct KeyResend: Hashable, Sendable {
    let at: Date
    let devices: Set<String>
}
