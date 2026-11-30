import Foundation
import Supabase

/// `SecureServer` on supabase-swift 2.55.6: the tables, RPCs and bucket of
/// supabase/migrations/20261129000002_encryption.sql.
///
/// `bytea` values go over PostgREST as `\x` hex text (`Bytea`); the default
/// base64 encoding of `Data` would be stored as its ASCII bytes. Errors
/// raised by the RPCs (`epoch_conflict`, `version_rollback`, HTTP 409 with
/// SQLSTATE PT409; `no_key_package`) become `ServerFailure`.
struct SupabaseSecureServer: SecureServer {
    let client: SupabaseClient

    private var media: StorageFileApi { client.storage.from(EncryptedMediaPath.bucket) }

    // MARK: Rows

    private struct DeviceRow: Decodable {
        let id: UUID
        let userId: UUID
        let platform: String
        let label: String?
        let mlsSignatureKey: Bytea
        let createdAt: Date
        let revokedAt: Date?

        enum CodingKeys: String, CodingKey {
            case id, platform, label
            case userId = "user_id"
            case mlsSignatureKey = "mls_signature_key"
            case createdAt = "created_at"
            case revokedAt = "revoked_at"
        }

        var record: DeviceRecord {
            DeviceRecord(id: id.lowercasedString, userId: userId.lowercasedString, platform: platform, label: label,
                         signatureKey: mlsSignatureKey.data, createdAt: createdAt, revokedAt: revokedAt)
        }
    }

    private static let deviceColumns = "id, user_id, platform, label, mls_signature_key, created_at, revoked_at"

    private struct NewDevice: Encodable {
        let id: String
        let platform: String
        let label: String?
        let mlsSignatureKey: Bytea
        enum CodingKeys: String, CodingKey {
            case id, platform, label
            case mlsSignatureKey = "mls_signature_key"
        }
    }

    private struct Revocation: Encodable {
        let revokedAt: Date
        enum CodingKeys: String, CodingKey { case revokedAt = "revoked_at" }
    }

    private struct DeviceListRow: Decodable {
        let userId: UUID
        let version: Int64
        let signedList: Bytea
        enum CodingKeys: String, CodingKey {
            case version
            case userId = "user_id"
            case signedList = "signed_list"
        }
    }

    private struct PublishListParams: Encodable {
        let newVersion: Int64
        let newSignedList: Bytea
        enum CodingKeys: String, CodingKey {
            case newVersion = "new_version"
            case newSignedList = "new_signed_list"
        }
    }

    private struct BackupRow: Decodable {
        let version: Int64
        let blob: Bytea
    }

    private struct PutBackupParams: Encodable {
        let newVersion: Int64
        let newBlob: Bytea
        enum CodingKeys: String, CodingKey {
            case newVersion = "new_version"
            case newBlob = "new_blob"
        }
    }

    private struct NewKeyPackage: Encodable {
        let deviceId: String
        let keyPackage: Bytea
        let lastResort: Bool
        enum CodingKeys: String, CodingKey {
            case deviceId = "device_id"
            case keyPackage = "key_package"
            case lastResort = "last_resort"
        }
    }

    private struct ClaimParams: Encodable {
        let targetDevice: String
        let forGroup: String
        enum CodingKeys: String, CodingKey {
            case targetDevice = "target_device"
            case forGroup = "for_group"
        }
    }

    private struct GroupRow: Decodable {
        let id: UUID
        let epoch: Int64
    }

    private struct MemberRow: Decodable {
        let userId: UUID
        enum CodingKeys: String, CodingKey { case userId = "user_id" }
    }

    private struct PostParams: Encodable {
        let pGroup: String
        let pEpoch: Int64
        let pKind: String
        let pCiphertext: Bytea
        let pSenderDevice: String
        enum CodingKeys: String, CodingKey {
            case pGroup = "p_group"
            case pEpoch = "p_epoch"
            case pKind = "p_kind"
            case pCiphertext = "p_ciphertext"
            case pSenderDevice = "p_sender_device"
        }
    }

    private struct PostedRow: Decodable {
        let id: Int64
        let epoch: Int64
    }

    private struct MessageRow: Decodable {
        let id: Int64
        let groupId: UUID
        let epoch: Int64
        let kind: String
        let senderUser: UUID?
        let senderDevice: UUID?
        let ciphertext: Bytea
        let createdAt: Date
        enum CodingKeys: String, CodingKey {
            case id, epoch, kind, ciphertext
            case groupId = "group_id"
            case senderUser = "sender_user"
            case senderDevice = "sender_device"
            case createdAt = "created_at"
        }
    }

    private struct IdRow: Decodable { let id: Int64 }

    private struct WelcomeRow: Decodable {
        let id: UUID
        let groupId: UUID
        let welcome: Bytea
        enum CodingKeys: String, CodingKey {
            case id, welcome
            case groupId = "group_id"
        }
    }

    private struct NewWelcome: Encodable {
        let recipientDevice: String
        let groupId: String
        let welcome: Bytea
        enum CodingKeys: String, CodingKey {
            case welcome
            case recipientDevice = "recipient_device"
            case groupId = "group_id"
        }
    }

    private struct LinkRow: Decodable {
        let id: UUID
        let newDevicePublicKey: Bytea
        let response: Bytea?
        let expiresAt: Date
        enum CodingKeys: String, CodingKey {
            case id, response
            case newDevicePublicKey = "new_device_public_key"
            case expiresAt = "expires_at"
        }
        var record: LinkRequestRecord {
            LinkRequestRecord(id: id.lowercasedString, request: newDevicePublicKey.data, response: response?.data,
                              expiresAt: expiresAt)
        }
    }

    private struct NewLink: Encodable {
        let newDevicePublicKey: Bytea
        enum CodingKeys: String, CodingKey { case newDevicePublicKey = "new_device_public_key" }
    }

    private struct LinkResponse: Encodable {
        let response: Bytea
    }

    private struct UUIDRow: Decodable { let id: UUID }

    // MARK: Devices and lists

    func registerDevice(id: String, platform: DevicePlatform, label: String?, signatureKey: Data) async throws {
        try await mapErrors {
            try await client.from("devices")
                .insert(NewDevice(id: id, platform: platform.rawValue, label: label.map { String($0.prefix(80)) },
                                  mlsSignatureKey: Bytea(signatureKey)),
                        returning: .minimal)
                .execute()
        }
    }

    func device(id: String) async throws -> DeviceRecord? {
        try await mapErrors {
            let rows: [DeviceRow] = try await client.from("devices")
                .select(Self.deviceColumns)
                .eq("id", value: id)
                .limit(1)
                .execute()
                .value
            return rows.first?.record
        }
    }

    func devices(userIds: [String]) async throws -> [DeviceRecord] {
        guard !userIds.isEmpty else { return [] }
        return try await mapErrors {
            let rows: [DeviceRow] = try await client.from("devices")
                .select(Self.deviceColumns)
                .in("user_id", values: userIds)
                .execute()
                .value
            return rows.map(\.record)
        }
    }

    func revokeDevice(id: String) async throws {
        try await mapErrors {
            try await client.from("devices")
                .update(Revocation(revokedAt: Date()), returning: .minimal)
                .eq("id", value: id)
                .is("revoked_at", value: nil)
                .execute()
        }
    }

    func deviceLists(userIds: [String]) async throws -> [SignedListRecord] {
        guard !userIds.isEmpty else { return [] }
        return try await mapErrors {
            let rows: [DeviceListRow] = try await client.from("device_lists")
                .select("user_id, version, signed_list")
                .in("user_id", values: userIds)
                .execute()
                .value
            return rows.map {
                SignedListRecord(userId: $0.userId.lowercasedString, version: UInt64(max(0, $0.version)),
                                 signedList: $0.signedList.data)
            }
        }
    }

    func publishDeviceList(version: UInt64, signed: Data) async throws {
        try await mapErrors {
            try await client
                .rpc("publish_device_list", params: PublishListParams(newVersion: Int64(version),
                                                                       newSignedList: Bytea(signed)))
                .execute()
        }
    }

    // MARK: Backups

    func backup() async throws -> BackupRecord? {
        try await mapErrors {
            // RLS returns only the caller's row.
            let rows: [BackupRow] = try await client.from("backups")
                .select("version, blob")
                .limit(1)
                .execute()
                .value
            return rows.first.map { BackupRecord(version: UInt64(max(0, $0.version)), blob: $0.blob.data) }
        }
    }

    func putBackup(version: UInt64, blob: Data) async throws {
        try await mapErrors {
            try await client
                .rpc("put_backup", params: PutBackupParams(newVersion: Int64(version), newBlob: Bytea(blob)))
                .execute()
        }
    }

    // MARK: Key packages

    func keyPackageStock(deviceId: String) async throws -> KeyPackageStock {
        try await mapErrors {
            async let oneTime = client.from("key_packages")
                .select("id", head: true, count: .exact)
                .eq("device_id", value: deviceId)
                .eq("last_resort", value: false)
                .execute()
            async let lastResort = client.from("key_packages")
                .select("id", head: true, count: .exact)
                .eq("device_id", value: deviceId)
                .eq("last_resort", value: true)
                .execute()
            let (a, b) = try await (oneTime, lastResort)
            return KeyPackageStock(oneTime: a.count ?? 0, hasLastResort: (b.count ?? 0) > 0)
        }
    }

    func uploadKeyPackages(deviceId: String, packages: [Data], lastResort: Bool) async throws {
        guard !packages.isEmpty else { return }
        try await mapErrors {
            try await client.from("key_packages")
                .insert(packages.map { NewKeyPackage(deviceId: deviceId, keyPackage: Bytea($0), lastResort: lastResort) },
                        returning: .minimal)
                .execute()
        }
    }

    func claimKeyPackage(deviceId: String, groupId: String) async throws -> Data {
        try await mapErrors {
            let package: Bytea = try await client
                .rpc("claim_key_package", params: ClaimParams(targetDevice: deviceId, forGroup: groupId))
                .execute()
                .value
            return package.data
        }
    }

    // MARK: Groups and messages

    func familyGroup(familyId: String) async throws -> GroupRecord? {
        try await mapErrors {
            let rows: [GroupRow] = try await client.from("mls_groups")
                .select("id, epoch")
                .eq("family_id", value: familyId)
                .eq("kind", value: "family")
                .limit(1)
                .execute()
                .value
            return rows.first.map { GroupRecord(id: $0.id.lowercasedString, epoch: UInt64(max(0, $0.epoch))) }
        }
    }

    func group(id: String) async throws -> GroupRecord? {
        try await mapErrors {
            let rows: [GroupRow] = try await client.from("mls_groups")
                .select("id, epoch")
                .eq("id", value: id)
                .limit(1)
                .execute()
                .value
            return rows.first.map { GroupRecord(id: $0.id.lowercasedString, epoch: UInt64(max(0, $0.epoch))) }
        }
    }

    func groupMembers(groupId: String) async throws -> [String] {
        try await mapErrors {
            let rows: [MemberRow] = try await client.from("group_members")
                .select("user_id")
                .eq("group_id", value: groupId)
                .execute()
                .value
            return rows.map(\.userId.lowercasedString)
        }
    }

    func postMessage(groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) async throws -> (id: Int64, epoch: UInt64) {
        try await mapErrors {
            let rows: [PostedRow] = try await client
                .rpc("post_mls_message", params: PostParams(pGroup: groupId, pEpoch: Int64(epoch), pKind: kind,
                                                            pCiphertext: Bytea(ciphertext),
                                                            pSenderDevice: senderDevice))
                .execute()
                .value
            guard let row = rows.first else { throw URLError(.badServerResponse) }
            return (row.id, UInt64(max(0, row.epoch)))
        }
    }

    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) async throws -> [MessageRecord] {
        try await mapErrors {
            var query = client.from("mls_messages")
                .select("id, group_id, epoch, kind, sender_user, sender_device, ciphertext, created_at")
                .eq("group_id", value: groupId)
                .gt("id", value: Int(afterId))
            if let minEpoch {
                query = query.gte("epoch", value: Int(minEpoch))
            }
            let rows: [MessageRow] = try await query
                .order("id", ascending: true)
                .limit(limit)
                .execute()
                .value
            return rows.map {
                MessageRecord(id: $0.id, groupId: $0.groupId.lowercasedString, epoch: UInt64(max(0, $0.epoch)),
                              kind: $0.kind, senderUser: $0.senderUser?.lowercasedString,
                              senderDevice: $0.senderDevice?.lowercasedString, ciphertext: $0.ciphertext.data,
                              createdAt: $0.createdAt)
            }
        }
    }

    func existingMessageIds(groupId: String, among ids: [Int64]) async throws -> Set<Int64> {
        guard !ids.isEmpty else { return [] }
        return try await mapErrors {
            let rows: [IdRow] = try await client.from("mls_messages")
                .select("id")
                .eq("group_id", value: groupId)
                .in("id", values: ids.map { Int($0) })
                .execute()
                .value
            return Set(rows.map(\.id))
        }
    }

    func deleteMessage(id: Int64) async throws {
        try await mapErrors {
            try await client.from("mls_messages")
                .delete(returning: .minimal)
                .eq("id", value: Int(id))
                .execute()
        }
    }

    // MARK: Welcomes

    func welcomes(deviceId: String) async throws -> [WelcomeRecord] {
        try await mapErrors {
            let rows: [WelcomeRow] = try await client.from("mls_welcomes")
                .select("id, group_id, welcome")
                .eq("recipient_device", value: deviceId)
                .order("created_at", ascending: true)
                .execute()
                .value
            return rows.map {
                WelcomeRecord(id: $0.id.lowercasedString, groupId: $0.groupId.lowercasedString, welcome: $0.welcome.data)
            }
        }
    }

    func sendWelcome(recipientDevice: String, groupId: String, welcome: Data) async throws {
        try await mapErrors {
            try await client.from("mls_welcomes")
                .insert(NewWelcome(recipientDevice: recipientDevice, groupId: groupId, welcome: Bytea(welcome)),
                        returning: .minimal)
                .execute()
        }
    }

    func deleteWelcome(id: String) async throws {
        try await mapErrors {
            try await client.from("mls_welcomes")
                .delete(returning: .minimal)
                .eq("id", value: id)
                .execute()
        }
    }

    // MARK: Linking

    func createLinkRequest(request: Data) async throws -> String {
        try await mapErrors {
            let row: UUIDRow = try await client.from("link_requests")
                .insert(NewLink(newDevicePublicKey: Bytea(request)), returning: .representation)
                .select("id")
                .single()
                .execute()
                .value
            return row.id.lowercasedString
        }
    }

    func linkRequests() async throws -> [LinkRequestRecord] {
        try await mapErrors {
            let rows: [LinkRow] = try await client.from("link_requests")
                .select("id, new_device_public_key, response, expires_at")
                .order("created_at", ascending: false)
                .execute()
                .value
            return rows.map(\.record)
        }
    }

    func linkRequest(id: String) async throws -> LinkRequestRecord? {
        try await mapErrors {
            let rows: [LinkRow] = try await client.from("link_requests")
                .select("id, new_device_public_key, response, expires_at")
                .eq("id", value: id)
                .limit(1)
                .execute()
                .value
            return rows.first?.record
        }
    }

    func respondToLinkRequest(id: String, response: Data) async throws {
        try await mapErrors {
            try await client.from("link_requests")
                .update(LinkResponse(response: Bytea(response)), returning: .minimal)
                .eq("id", value: id)
                .execute()
        }
    }

    func deleteLinkRequest(id: String) async throws {
        try await mapErrors {
            try await client.from("link_requests")
                .delete(returning: .minimal)
                .eq("id", value: id)
                .execute()
        }
    }

    // MARK: Encrypted media

    func uploadMedia(path: String, data: Data) async throws {
        _ = try await media.upload(path, data: data,
                                   options: FileOptions(contentType: "application/octet-stream", upsert: false))
    }

    func downloadMedia(path: String) async throws -> Data {
        try await media.download(path: path)
    }

    func removeMedia(paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await media.remove(paths: paths)
    }

    // MARK: Errors

    @discardableResult
    private func mapErrors<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as PostgrestError {
            if let failure = ServerErrorClassifier.classify(code: error.code, message: error.message) {
                throw failure
            }
            throw error
        }
    }
}
