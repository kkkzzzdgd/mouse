import MouseModels

/// The `2423` hex shell around AES-128-CBC encrypted text.
///
/// Layout: `hex("$#" + key + "#$") + hex(ciphertext) + hex(iv)`. `2423` is simply the hex of `$#`.
/// The key and the 13-byte iv are right-padded with `0` to 16 bytes before decryption.
public enum ConfigShell {
    public static let prefix = "2423"
    private static let keyEnd = "2324"
    private static let ivHexLength = 26

    /// Whether the text starts like a shell; whether it is a well-formed one is for ``decrypt(_:)``.
    public static func looksEncrypted(_ text: String) -> Bool {
        text.hasPrefix(prefix)
    }

    /// Removes the shell.
    ///
    /// `nil` when the text is not a well-formed shell or the padding check fails (a wrong key).
    /// The key is tried as written and, if that fails, lower-cased, because the two reference
    /// implementations disagree on this point.
    public static func decrypt(_ text: String) -> String? {
        let compact = text.filter { !$0.isConfigWhitespace }
        guard looksEncrypted(compact), compact.allSatisfy(\.isHexDigit) else { return nil }
        let searchStart = compact.index(compact.startIndex, offsetBy: prefix.count)
        guard compact.endIndex >= searchStart, let keyEnd = compact.range(of: keyEnd, atOrAfter: searchStart) else {
            return nil
        }
        let dataStart = keyEnd.upperBound
        guard compact.distance(from: dataStart, to: compact.endIndex) > ivHexLength,
            let cipher = hexToBytes(compact[dataStart..<compact.index(compact.endIndex, offsetBy: -ivHexLength)]),
            cipher.count.isMultiple(of: AES128.blockSize),
            let header = hexToBytes(compact[..<dataStart]),
            let iv = hexToBytes(compact[compact.index(compact.endIndex, offsetBy: -ivHexLength)...])
        else { return nil }

        let keyText = String(
            decoding: removing([0x24, 0x23], from: removing([0x23, 0x24], from: header)), as: UTF8.self)
        let ivText = String(decoding: iv, as: UTF8.self)
        if let plain = AES128.decryptCBC(cipher, key: AES128.paddedKey(keyText), iv: AES128.paddedKey(ivText)) {
            return String(decoding: plain, as: UTF8.self)
        }
        let lowered = keyText.lowercased()
        guard lowered != keyText,
            let plain = AES128.decryptCBC(
                cipher, key: AES128.paddedKey(lowered), iv: AES128.paddedKey(ivText.lowercased()))
        else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    /// Hex text to bytes; `nil` for odd length or a non-hex character.
    static func hexToBytes<S: StringProtocol>(_ hex: S) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var high: UInt8?
        for character in hex {
            guard character.isASCII, let digit = character.hexDigitValue, digit < 16 else { return nil }
            if let previous = high {
                bytes.append(previous << 4 | UInt8(digit))
                high = nil
            } else {
                high = UInt8(digit)
            }
        }
        return high == nil ? bytes : nil
    }

    /// The shell's tools derive the key by deleting every `$#` and `#$`; mirror that on bytes.
    private static func removing(_ pattern: [UInt8], from bytes: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if index + pattern.count <= bytes.count, Array(bytes[index..<(index + pattern.count)]) == pattern {
                index += pattern.count
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        return output
    }
}

extension Character {
    /// Space, tab, CR, LF — the whitespace the carriers tolerate inside their payloads.
    var isConfigWhitespace: Bool {
        self == " " || self == "\t" || self == "\n" || self == "\r"
    }

    var isASCIIAlphanumeric: Bool {
        ("a"..."z").contains(self) || ("A"..."Z").contains(self) || ("0"..."9").contains(self)
    }
}
