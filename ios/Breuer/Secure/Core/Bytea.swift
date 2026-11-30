import Foundation

/// PostgreSQL `bytea` over PostgREST and Realtime JSON.
///
/// PostgREST returns `bytea` columns as the hex text form `\x0a1b...`, and
/// accepts the same text for `bytea` parameters and columns. A plain JSON
/// string without the `\x` prefix would be stored as its ASCII bytes, so
/// `Data` must never go through the default base64 encoding.
enum ByteaHex {
    private static let digits = Array("0123456789abcdef".utf8)

    /// `\x` followed by lowercase hex.
    static func encode(_ data: Data) -> String {
        var out = [UInt8]()
        out.reserveCapacity(2 + data.count * 2)
        out.append(UInt8(ascii: "\\"))
        out.append(UInt8(ascii: "x"))
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Parses `\x...` hex (either case). Returns nil for anything else.
    static func decode(_ text: String) -> Data? {
        var utf8 = Array(text.utf8)
        guard utf8.count >= 2, utf8[0] == UInt8(ascii: "\\"), utf8[1] == UInt8(ascii: "x") else {
            return nil
        }
        utf8.removeFirst(2)
        guard utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: utf8.count / 2)
        var index = 0
        while index < utf8.count {
            guard let high = nibble(utf8[index]), let low = nibble(utf8[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}

/// Codable wrapper that reads and writes `bytea` as `\x` hex text.
struct Bytea: Codable, Hashable, Sendable {
    let data: Data

    init(_ data: Data) { self.data = data }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let data = ByteaHex.decode(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "bytea is not \\x hex")
        }
        self.data = data
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(ByteaHex.encode(data))
    }
}

/// MLS group ids are the `mls_groups` row UUID as its 16 bytes.
enum GroupIdCodec {
    static func bytes(for groupId: String) -> Data? {
        guard let uuid = UUID(uuidString: groupId) else { return nil }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    static func groupId(from bytes: Data) -> String? {
        guard bytes.count == 16 else { return nil }
        let b = [UInt8](bytes)
        let uuid = UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                               b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
        return uuid.uuidString.lowercased()
    }
}

extension UUID {
    /// The lowercase text form used in credentials, device lists and paths.
    var lowercasedString: String { uuidString.lowercased() }
}
