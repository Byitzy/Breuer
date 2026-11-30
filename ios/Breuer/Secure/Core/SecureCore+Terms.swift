import Foundation

// The good-terms tracker (docs/CLIENT-PROTOCOL.md, section 9). Each entry is
// encrypted like an attachment (`encrypt_attachment` of the entry JSON); the
// ciphertext goes into `terms_entries`, the key either into the author's
// encrypted backup ("only me") or, as a `terms_key` message, into the
// audience group (pair, family or circle). The server never sees subjects,
// statuses or notes. Nobody is notified about entries.

/// What the author fills in.
struct TermsDraft: Hashable, Sendable {
    var subject: String
    var status: TermsStatus
    var note: String
    /// `YYYY-MM-DD`, or empty.
    var since: String
    var audience: TermsAudience
}

enum TermsError: Error, Equatable, Sendable {
    /// The subject must be another member of the family.
    case invalidSubject
    /// Only the author can change or delete an entry.
    case notAuthor
}

extension SecureCore {
    func termsTrackerEnabled(familyId: String) async throws -> Bool {
        try await server.termsTrackerEnabled(familyId: familyId.lowercased())
    }

    /// Family admins turn the tracker on or off (`set_terms_tracker`).
    func setTermsTracker(familyId: String, enabled: Bool) async throws {
        try await server.setTermsTracker(familyId: familyId.lowercased(), enabled: enabled)
    }

    /// The family's entries this person may read, decrypted where this phone
    /// has the key. Brings the audience groups up to date first, so `terms_key`
    /// messages have arrived; reads the backup again for this person's own
    /// "only me" keys written on another device. As the author, also sends
    /// keys that still have to go out (to new devices of the audience too)
    /// and keeps the circle in step.
    func termsEntries(familyId: String, familyMembers: Set<String>? = nil) async throws -> [TermsEntry] {
        guard status == .ready else { throw SecureError.notReady }
        let familyId = familyId.lowercased()
        let rows = try await server.termsEntries(familyId: familyId)
        for groupId in Set(rows.compactMap(\.groupId)).sorted() {
            _ = try? await syncGroup(id: groupId)
        }
        var entries = try await decryptTermsEntries(rows)
        if entries.contains(where: { !$0.isReadable && $0.record.authorId == userId && $0.record.audience == .onlyMe }) {
            try? await refreshFromBackup()
            entries = try await decryptTermsEntries(rows)
        }
        if let familyMembers {
            try? await updateCircle(familyId: familyId, entries: entries, familyMembers: familyMembers)
        }
        try? await distributeTermsKeys(entries)
        try? await flushBackupIfNeeded()
        return entries
    }

    /// Background pass (section 9, "Audience changes"): for each family with
    /// the tracker on, re-sends or re-keys this author's entries whose
    /// audience groups gained or lost devices, and the daily re-send.
    func maintainTerms(familyIds: [String]) async {
        guard status == .ready else { return }
        for familyId in familyIds {
            guard (try? await termsTrackerEnabled(familyId: familyId)) == true else { continue }
            _ = try? await termsEntries(familyId: familyId)
        }
    }

    /// Writes a new entry, or a new version of `existing` (new ciphertext with
    /// a new key). Returns the entry id.
    @discardableResult
    func saveTermsEntry(familyId: String, replacing existing: TermsEntryRecord? = nil, draft: TermsDraft,
                        familyMembers: Set<String>) async throws -> String {
        guard status == .ready else { throw SecureError.notReady }
        let familyId = familyId.lowercased()
        let subject = draft.subject.lowercased()
        guard TermsRules.isValidSubject(subject, author: userId, familyMembers: familyMembers) else {
            throw TermsError.invalidSubject
        }
        if let existing, existing.authorId != userId { throw TermsError.notAuthor }

        let entryId = existing?.id ?? UUID().lowercasedString
        let note = String(draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(TermsEntryPayload.maxNoteLength))
        let payload = TermsEntryPayload(entryId: entryId, subjectUser: subject, status: draft.status,
                                        note: note, since: draft.since)
        let encrypted = try toolkit.encryptAttachment(try payload.encoded())

        let groupId: String?
        switch draft.audience {
        case .onlyMe:
            groupId = nil
        case .family:
            guard let group = try await server.familyGroup(familyId: familyId) else {
                throw SecureError.groupUnavailable
            }
            groupId = group.id
        case .pair:
            groupId = try await server.createPairGroup(familyId: familyId, otherUser: subject).lowercased()
        case .circle:
            groupId = try await server.createCircleGroup(familyId: familyId).lowercased()
        }

        if existing != nil {
            try await server.updateTermsEntry(id: entryId, audience: draft.audience, groupId: groupId,
                                              ciphertext: encrypted.ciphertext)
            // The author keeps only the newest key of an entry.
            try await store.deleteTermsKeys(entryId: entryId)
        } else {
            try await server.insertTermsEntry(id: entryId, familyId: familyId, audience: draft.audience,
                                              groupId: groupId, ciphertext: encrypted.ciphertext)
        }
        try await store.saveTermsKeys([TermsKey(entryId: entryId, key: encrypted.keyBytes, senderUser: userId,
                                                groupId: groupId, messageId: nil, savedAt: clock.now())])
        try await store.setBackupDirty(true)
        listener?(.termsKeysChanged)

        // Founds the audience group if needed, keeps the circle in step and
        // sends the key; "only me" keys reach the other devices by the backup.
        _ = try await termsEntries(familyId: familyId, familyMembers: familyMembers)
        return entryId
    }

    func deleteTermsEntry(_ record: TermsEntryRecord, familyMembers: Set<String>) async throws {
        guard record.authorId == userId else { throw TermsError.notAuthor }
        try await server.deleteTermsEntry(id: record.id)
        try await store.deleteTermsKeys(entryId: record.id)
        try await store.setBackupDirty(true)
        listener?(.termsKeysChanged)
        _ = try await termsEntries(familyId: record.familyId, familyMembers: familyMembers)
    }

    // MARK: - Internals

    private func decryptTermsEntries(_ rows: [TermsEntryRecord]) async throws -> [TermsEntry] {
        var result: [TermsEntry] = []
        for row in rows {
            let keys = TermsRules.usableKeys(try await store.termsKeys(entryId: row.id), for: row)
            var payload: TermsEntryPayload?
            var opener: Data?
            for key in keys {
                guard let plaintext = try? toolkit.decryptAttachment(row.ciphertext, keyBytes: key.key),
                      let decoded = TermsEntryPayload.decode(plaintext),
                      decoded.entryId == row.id else { continue }
                payload = decoded
                opener = key.key
                break
            }
            result.append(TermsEntry(record: row, payload: payload, openedWith: opener))
        }
        return result
    }

    /// Sets the author's circle to everyone whose newest entry is great or
    /// fine (while the author has a circle entry at all) and adds or removes
    /// their phones right away.
    private func updateCircle(familyId: String, entries: [TermsEntry], familyMembers: Set<String>) async throws {
        let wanted = TermsRules.wantedCircle(entries, author: userId, familyMembers: familyMembers)
        var groupId = try await server.circleGroup(familyId: familyId)?.id
        if groupId == nil {
            guard TermsRules.usesCircle(entries, author: userId) else { return }
            groupId = try await server.createCircleGroup(familyId: familyId).lowercased()
        }
        guard let groupId else { return }
        let current = Set(try await server.groupMembers(groupId: groupId).map { $0.lowercased() })
            .subtracting([userId])
        guard current != wanted else { return }
        try await server.setCircleMembers(groupId: groupId, userIds: wanted.sorted())
        _ = try? await syncGroup(id: groupId)
        try? await reconcile(groupId: groupId, triggeredByChange: true, jitter: false)
    }

    /// Section 9, "Audience changes", for each audience group of the
    /// author's entries: keys not sent yet go out; when devices joined since
    /// the last time, every current key is sent again; when devices left,
    /// every entry is re-encrypted with a new key and the new keys are sent;
    /// and once a day all current keys again if the membership changed.
    private func distributeTermsKeys(_ entries: [TermsEntry]) async throws {
        let mine = entries.filter { $0.record.authorId == userId && $0.record.audience != .onlyMe }
        let byGroup = Dictionary(grouping: mine.filter { $0.record.groupId != nil }) { $0.record.groupId! }
        for (groupId, groupEntries) in byGroup.sorted(by: { $0.key < $1.key }) {
            guard try hasActiveGroup(groupId), groupState(groupId) == .ready else { continue }
            try await locked {
                let engine = try requireEngine()
                let bytes = try groupBytes(groupId)
                let devices = Set(try engine.groupMembers(bytes).map(\.deviceId)).subtracting([engine.deviceId])
                let plan = TermsRules.keyPlan(devices: devices, keyed: try await store.keyedDevices(groupId: groupId),
                                              lastResend: try await store.keyResend(groupId: groupId),
                                              now: clock.now())
                var sentAll = true
                for entry in groupEntries {
                    do {
                        if plan.rekey {
                            try await rekeyLocked(entry, groupId: groupId)
                            continue
                        }
                        // The key that opens the current version of the row.
                        guard let opener = entry.openedWith,
                              let key = try await store.termsKeys(entryId: entry.id).first(where: { $0.key == opener })
                        else { continue }
                        guard plan.resendAll || key.messageId == nil || key.groupId != groupId else { continue }
                        try await sendTermsKeyLocked(entryId: entry.id, key: key.key, groupId: groupId,
                                                     savedAt: key.savedAt)
                    } catch {
                        sentAll = false
                    }
                }
                guard sentAll else { return }
                try await store.setKeyedDevices(devices, groupId: groupId)
                if plan.rekey || plan.resendAll {
                    try await store.setKeyResend(KeyResend(at: clock.now(), devices: devices), groupId: groupId)
                }
            }
        }
    }

    private func sendTermsKeyLocked(entryId: String, key: Data, groupId: String, savedAt: Date) async throws {
        let plaintext = try TermsKeyPayload(entryId: entryId, key: key).encoded()
        let messageId = try await sendApplicationLocked(plaintext, groupId: groupId)
        try await store.saveTermsKeys([TermsKey(entryId: entryId, key: key, senderUser: userId, groupId: groupId,
                                                messageId: messageId, savedAt: savedAt)])
    }

    /// Someone left the audience: the same contents under a new key, so they
    /// cannot read later versions.
    private func rekeyLocked(_ entry: TermsEntry, groupId: String) async throws {
        guard let payload = entry.payload else { return }
        let encrypted = try toolkit.encryptAttachment(try payload.encoded())
        try await server.updateTermsEntry(id: entry.id, audience: entry.record.audience, groupId: groupId,
                                          ciphertext: encrypted.ciphertext)
        try await store.deleteTermsKeys(entryId: entry.id)
        let now = clock.now()
        try await store.saveTermsKeys([TermsKey(entryId: entry.id, key: encrypted.keyBytes, senderUser: userId,
                                                groupId: groupId, messageId: nil, savedAt: now)])
        try await store.setBackupDirty(true)
        try await sendTermsKeyLocked(entryId: entry.id, key: encrypted.keyBytes, groupId: groupId, savedAt: now)
    }
}
