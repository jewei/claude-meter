import CryptoKit
import Foundation

public enum Digest {
    private static let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

    /// The lowercase hexadecimal SHA-256 of `text` as UTF-8.
    public static func sha256(_ text: String) -> String {
        sha256(Data(text.utf8))
    }

    public static func sha256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexAlphabet[Int(byte >> 4)])
            bytes.append(hexAlphabet[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A digest of several parts that cannot collide by moving text between parts.
    public static func sha256(parts: [String]) -> String {
        sha256(parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|"))
    }
}
