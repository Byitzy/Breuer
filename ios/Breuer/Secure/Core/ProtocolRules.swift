import Foundation

// Small pure decisions from docs/CLIENT-PROTOCOL.md, kept apart from I/O so
// they can be unit-tested.

// MARK: - Key package stock (section 1.4)

enum KeyPackagePolicy {
    /// Keep at least this many one-time packages uploaded.
    static let target = 20
    /// Top up when fewer than this many remain.
    static let refillBelow = 10

    struct Plan: Equatable, Sendable {
        var oneTimeToUpload: Int
        var uploadLastResort: Bool

        var isEmpty: Bool { oneTimeToUpload == 0 && !uploadLastResort }
    }

    static func plan(for stock: KeyPackageStock) -> Plan {
        let oneTime = stock.oneTime < refillBelow ? max(0, target - stock.oneTime) : 0
        return Plan(oneTimeToUpload: oneTime, uploadLastResort: !stock.hasLastResort)
    }
}

// MARK: - Membership reconciliation (section 3)

enum Reconciliation {
    struct Plan: Equatable, Sendable {
        /// Devices to claim key packages for and add in one commit.
        var add: [MemberRef]
        /// Devices to remove in one commit.
        var remove: [MemberRef]

        var isEmpty: Bool { add.isEmpty && remove.isEmpty }
    }

    /// - Parameters:
    ///   - members: user ids in `group_members` (the truth of who should be in).
    ///   - lists: each person's device list; nil when it could not be fetched
    ///     or read (then that person's devices are neither added nor removed,
    ///     except when the person left the group).
    ///   - activeDevices: device ids whose `devices` row exists and is not
    ///     revoked. A listed device is added only when it is also active here.
    ///   - groupMembers: the MLS group's current members.
    ///   - me: this device; it never removes itself.
    static func plan(
        members: Set<String>,
        lists: [String: DeviceListValue?],
        activeDevices: Set<String>,
        groupMembers: [MLSMember],
        me: MemberRef
    ) -> Plan {
        let members = Set(members.map { $0.lowercased() })
        let inGroup = Set(groupMembers.map(\.ref))

        var add: [MemberRef] = []
        for user in members.sorted() {
            guard let maybeList = lists[user], let list = maybeList else { continue }
            for device in list.devices.sorted(by: { $0.deviceId < $1.deviceId }) {
                let ref = MemberRef(userId: user, deviceId: device.deviceId)
                if ref == me || inGroup.contains(ref) { continue }
                if activeDevices.contains(device.deviceId) {
                    add.append(ref)
                }
            }
        }

        var remove: [MemberRef] = []
        for member in groupMembers.sorted(by: { ($0.userId, $0.deviceId) < ($1.userId, $1.deviceId) }) {
            if member.ref == me { continue }
            if !members.contains(member.userId) {
                remove.append(member.ref)
                continue
            }
            guard let maybeList = lists[member.userId], let list = maybeList else { continue }
            if !list.authorizes(deviceId: member.deviceId, signatureKey: member.signatureKey) {
                remove.append(member.ref)
            }
        }
        return Plan(add: add, remove: remove)
    }

    /// Members that their owner's device list does not authorize. `lists`
    /// holds the lists known for the members' owners; a member whose owner has
    /// no known list is unauthorized too.
    static func unauthorized(_ added: [MLSMember], lists: [String: DeviceListValue]) -> [MLSMember] {
        added.filter { member in
            guard let list = lists[member.userId] else { return true }
            return !list.authorizes(deviceId: member.deviceId, signatureKey: member.signatureKey)
        }
    }
}

// MARK: - Reconcile timing (section 3)

/// At most once a minute and after every realtime change; a random 0 to 20
/// second wait first; skip if the epoch changed meanwhile.
struct ReconcileSchedule: Sendable {
    static let minimumInterval: TimeInterval = 60
    static let maximumJitter: TimeInterval = 20

    private(set) var lastRun: Date?

    /// Whether a periodic run is due (realtime changes always run).
    func isDue(now: Date, triggeredByChange: Bool) -> Bool {
        if triggeredByChange { return true }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= Self.minimumInterval
    }

    mutating func markRun(at date: Date) { lastRun = date }

    static func jitter(using generator: inout some RandomNumberGenerator) -> TimeInterval {
        Double.random(in: 0...maximumJitter, using: &generator)
    }

    /// After waiting: go ahead only if the epoch did not move.
    static func shouldProceed(epochBefore: UInt64, epochNow: UInt64) -> Bool {
        epochBefore == epochNow
    }
}

// MARK: - Server errors

enum ServerErrorClassifier {
    /// Maps a PostgREST error (SQLSTATE code and message) to the failures the
    /// protocol handles. `epoch_conflict` and `version_rollback` come back as
    /// HTTP 409 with code PT409; `no_key_package` as P0002.
    static func classify(code: String?, message: String) -> ServerFailure? {
        let text = message.lowercased()
        if text.contains("epoch_conflict") { return .epochConflict }
        if text.contains("version_rollback") { return .versionRollback }
        if text.contains("no_key_package") { return .noKeyPackage }
        if code == "P0002", text.contains("revoked") { return .deviceRevoked }
        if code == "PT409" { return text.contains("version") ? .versionRollback : .epochConflict }
        return nil
    }
}

// MARK: - Recovery code input

enum RecoveryCodeInput {
    static let wordCount = 24

    /// Lowercased words, split on any whitespace or punctuation; numbering
    /// such as "1." that people copy from the screen is dropped.
    static func words(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
    }

    static func normalized(_ text: String) -> String {
        words(in: text).joined(separator: " ")
    }

    static func isComplete(_ text: String) -> Bool {
        words(in: text).count == wordCount
    }

    /// For showing a code: numbered rows of words.
    static func numbered(_ code: String) -> [(number: Int, word: String)] {
        words(in: code).enumerated().map { ($0.offset + 1, $0.element) }
    }
}

// MARK: - Linking QR code

/// The text of the QR code a new device shows (same format as the web and
/// Android apps):
///
/// ```text
/// BRLINK1.<link_requests row id>.<base64url LinkRequest bytes>
/// ```
///
/// The QR code carries the new device's key (the crypto `LinkRequest`), so
/// the approving device gets it by proximity, not from the server; the same
/// bytes are in the row's `new_device_public_key` and must match. Plain
/// base64 of the LinkRequest bytes is also accepted when scanning; the row is
/// then found by those bytes.
enum LinkQRCode {
    static let prefix = "BRLINK1."

    struct Decoded: Equatable, Sendable {
        let requestId: String?
        let request: Data
    }

    static func text(requestId: String, request: Data) -> String {
        prefix + requestId.lowercased() + "." + Base64URL.encode(request)
    }

    static func decode(_ text: String) -> Decoded? {
        let compact = text.filter { !$0.isWhitespace }
        if compact.hasPrefix(prefix) {
            let parts = compact.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                  let request = Base64URL.decode(String(parts[1])), isRequest(request) else { return nil }
            return Decoded(requestId: id.lowercasedString, request: request)
        }
        guard let request = Data(base64Encoded: compact), isRequest(request) else { return nil }
        return Decoded(requestId: nil, request: request)
    }

    private static func isRequest(_ data: Data) -> Bool {
        data.count >= 2 && data.count <= 1024 && data.first == 0x01
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

// MARK: - Device list changes

enum DeviceListChange {
    /// The next list with `device` added (replacing an entry with the same id).
    static func adding(_ device: TrustedDevice, to list: DeviceListValue?, userId: String) -> DeviceListValue {
        var devices = list?.devices.filter { $0.deviceId != device.deviceId } ?? []
        devices.append(device)
        return DeviceListValue(userId: userId, version: (list?.version ?? 0) + 1, devices: devices)
    }

    static func removing(deviceId: String, from list: DeviceListValue) -> DeviceListValue {
        DeviceListValue(
            userId: list.userId,
            version: list.version + 1,
            devices: list.devices.filter { $0.deviceId != deviceId.lowercased() }
        )
    }
}
