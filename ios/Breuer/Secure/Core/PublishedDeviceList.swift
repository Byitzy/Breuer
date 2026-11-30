import Foundation

/// How a signed device list is stored in `device_lists.signed_list`
/// (the same format as the web and Android apps):
///
/// ```text
/// "BRDL" || 0x01 || identity public key (32 bytes) || signed device list
/// ```
///
/// The server has no column for a person's identity public key, yet every
/// other device needs it to verify that person's list. A reader pins the key
/// the first time it sees the person (trust on first use) and verifies every
/// later list of that person with the pinned key; a different key later is
/// refused. A bare signed list (`0x01 || ...`) is also read, but it can only
/// be verified with a key that is already pinned.
enum PublishedDeviceList {
    private static let magic = Data("BRDL".utf8)
    static let identityKeySize = 32

    struct Decoded: Equatable, Sendable {
        let identityKey: Data?
        let signedList: Data
    }

    static func encode(identityKey: Data, signedList: Data) -> Data {
        precondition(identityKey.count == identityKeySize)
        return magic + Data([0x01]) + identityKey + signedList
    }

    static func decode(_ stored: Data) -> Decoded? {
        let bytes = Data(stored)   // zero-based indices
        let header = magic.count + 1
        if bytes.count > header + identityKeySize, bytes.prefix(magic.count) == magic {
            guard bytes[magic.count] == 0x01 else { return nil }
            return Decoded(identityKey: bytes.subdata(in: header..<(header + identityKeySize)),
                           signedList: bytes.subdata(in: (header + identityKeySize)..<bytes.count))
        }
        if bytes.first == 0x01 { return Decoded(identityKey: nil, signedList: bytes) }
        return nil
    }
}
