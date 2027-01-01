/// AES-128 decryption (FIPS-197), enough for the encrypted shells some subscriptions come in.
///
/// Config files are small, so a byte-oriented implementation with table lookups is plenty fast.
/// It keeps MouseCore free of platform crypto libraries and bit-identical on every OS.
enum AES128 {
    static let blockSize = 16
    static let rounds = 10

    static let sbox: [UInt8] = makeSbox()
    private static let inverseSbox: [UInt8] = invert(sbox)
    /// Multiplication tables for the InvMixColumns coefficients 9, 11, 13 and 14.
    private static let multiply9: [UInt8] = makeMultiples(of: 9)
    private static let multiply11: [UInt8] = makeMultiples(of: 11)
    private static let multiply13: [UInt8] = makeMultiples(of: 13)
    private static let multiply14: [UInt8] = makeMultiples(of: 14)

    /// Expands the first 16 bytes of `key` (zero-padded if shorter) into the round keys:
    /// `rounds + 1` keys of 16 bytes each.
    static func expandKey(_ key: [UInt8]) -> [UInt8] {
        let key16 = Array((key + Array(repeating: 0, count: blockSize)).prefix(blockSize))
        var words = key16 + Array(repeating: 0, count: rounds * 16)
        var rcon: UInt8 = 1
        var index = 16
        while index < words.count {
            var temp = Array(words[(index - 4)..<index])
            if index % 16 == 0 {
                temp = [sbox[Int(temp[1])] ^ rcon, sbox[Int(temp[2])], sbox[Int(temp[3])], sbox[Int(temp[0])]]
                rcon = double(rcon)
            }
            for offset in 0..<4 {
                words[index + offset] = words[index - 16 + offset] ^ temp[offset]
            }
            index += 4
        }
        return words
    }

    /// Decrypts a single 16-byte block.
    static func decryptBlock(_ block: [UInt8], roundKeys: [UInt8]) -> [UInt8] {
        precondition(block.count == blockSize, "AES blocks are 16 bytes")
        var state = block
        xorRoundKey(&state, roundKeys, round: rounds)
        for round in stride(from: rounds - 1, through: 0, by: -1) {
            inverseShiftRows(&state)
            for index in 0..<blockSize {
                state[index] = inverseSbox[Int(state[index])]
            }
            xorRoundKey(&state, roundKeys, round: round)
            if round > 0 { inverseMixColumns(&state) }
        }
        return state
    }

    /// CBC decryption with the PKCS#7 padding removed.
    ///
    /// `nil` when the length is not a multiple of 16 or the padding is malformed, which is the
    /// usual symptom of a wrong key. A shorter `iv` is zero-padded.
    static func decryptCBC(_ data: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8]? {
        guard !data.isEmpty, data.count.isMultiple(of: blockSize) else { return nil }
        let roundKeys = expandKey(key)
        var plain = [UInt8](repeating: 0, count: data.count)
        var previous = Array((iv + Array(repeating: 0, count: blockSize)).prefix(blockSize))
        for offset in stride(from: 0, to: data.count, by: blockSize) {
            let block = Array(data[offset..<(offset + blockSize)])
            var decrypted = decryptBlock(block, roundKeys: roundKeys)
            for index in 0..<blockSize {
                decrypted[index] ^= previous[index]
            }
            previous = block
            plain.replaceSubrange(offset..<(offset + blockSize), with: decrypted)
        }
        return removePadding(plain)
    }

    /// ECB decryption with the PKCS#7 padding removed; `nil` on a bad length or padding.
    static func decryptECB(_ data: [UInt8], key: [UInt8]) -> [UInt8]? {
        guard !data.isEmpty, data.count.isMultiple(of: blockSize) else { return nil }
        let roundKeys = expandKey(key)
        var plain = [UInt8](repeating: 0, count: data.count)
        for offset in stride(from: 0, to: data.count, by: blockSize) {
            plain.replaceSubrange(
                offset..<(offset + blockSize),
                with: decryptBlock(Array(data[offset..<(offset + blockSize)]), roundKeys: roundKeys)
            )
        }
        return removePadding(plain)
    }

    /// `key` and `iv` are the 16-byte AES inputs for text that is right-padded with `0` to 16
    /// bytes and truncated beyond that, the way the ecosystem's tools derive them.
    static func paddedKey(_ text: String) -> [UInt8] {
        let padded = Array(text.utf8) + Array(repeating: UInt8(ascii: "0"), count: blockSize)
        return Array(padded.prefix(blockSize))
    }

    // MARK: - Building blocks

    private static func xorRoundKey(_ state: inout [UInt8], _ roundKeys: [UInt8], round: Int) {
        let base = round * blockSize
        for index in 0..<blockSize {
            state[index] ^= roundKeys[base + index]
        }
    }

    /// The state is column-major (`state[row + 4 * column]`); row `r` rotates right by `r`.
    private static func inverseShiftRows(_ state: inout [UInt8]) {
        for row in 1..<4 {
            let values = (0..<4).map { state[row + 4 * $0] }
            for column in 0..<4 {
                state[row + 4 * ((column + row) % 4)] = values[column]
            }
        }
    }

    private static func inverseMixColumns(_ state: inout [UInt8]) {
        for column in 0..<4 {
            let base = column * 4
            let a0 = Int(state[base])
            let a1 = Int(state[base + 1])
            let a2 = Int(state[base + 2])
            let a3 = Int(state[base + 3])
            state[base] = multiply14[a0] ^ multiply11[a1] ^ multiply13[a2] ^ multiply9[a3]
            state[base + 1] = multiply9[a0] ^ multiply14[a1] ^ multiply11[a2] ^ multiply13[a3]
            state[base + 2] = multiply13[a0] ^ multiply9[a1] ^ multiply14[a2] ^ multiply11[a3]
            state[base + 3] = multiply11[a0] ^ multiply13[a1] ^ multiply9[a2] ^ multiply14[a3]
        }
    }

    private static func removePadding(_ plain: [UInt8]) -> [UInt8]? {
        guard let pad = plain.last, (1...blockSize).contains(Int(pad)) else { return nil }
        let start = plain.count - Int(pad)
        guard start >= 0, plain[start...].allSatisfy({ $0 == pad }) else { return nil }
        return Array(plain[..<start])
    }

    /// Multiplication by `x` in GF(2^8) with the AES polynomial.
    private static func double(_ value: UInt8) -> UInt8 {
        let shifted = value &<< 1
        return (value & 0x80) != 0 ? shifted ^ 0x1b : shifted
    }

    /// The S-box, generated from its GF(2^8) definition rather than copied, so it cannot be mistyped.
    private static func makeSbox() -> [UInt8] {
        var sbox = [UInt8](repeating: 0, count: 256)
        var p: UInt8 = 1
        var q: UInt8 = 1
        repeat {
            p = p ^ double(p)
            q ^= q &<< 1
            q ^= q &<< 2
            q ^= q &<< 4
            if q & 0x80 != 0 { q ^= 0x09 }
            let x = q ^ rotate(q, 1) ^ rotate(q, 2) ^ rotate(q, 3) ^ rotate(q, 4)
            sbox[Int(p)] = x ^ 0x63
        } while p != 1
        sbox[0] = 0x63
        return sbox
    }

    private static func rotate(_ value: UInt8, _ bits: UInt8) -> UInt8 {
        (value << bits) | (value >> (8 - bits))
    }

    private static func invert(_ sbox: [UInt8]) -> [UInt8] {
        var inverse = [UInt8](repeating: 0, count: 256)
        for index in 0..<256 {
            inverse[Int(sbox[index])] = UInt8(index)
        }
        return inverse
    }

    private static func makeMultiples(of factor: UInt8) -> [UInt8] {
        (0..<256).map { value in
            var result: UInt8 = 0
            var a = UInt8(value)
            var b = factor
            while b != 0 {
                if b & 1 != 0 { result ^= a }
                a = double(a)
                b >>= 1
            }
            return result
        }
    }
}
