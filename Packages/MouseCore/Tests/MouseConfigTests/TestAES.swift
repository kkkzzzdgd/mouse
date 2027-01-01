@testable import MouseConfig
@testable import MouseModels
import Testing

/// A forward AES-128 cipher used only to build ciphertexts for the decryption tests.
///
/// It shares the S-box and key schedule with the implementation under test, and is itself checked
/// against the FIPS-197 vectors in ``AES128Tests`` before its output is relied upon.
enum TestAES {
    static func encryptBlock(_ block: [UInt8], roundKeys: [UInt8]) -> [UInt8] {
        var state = block
        xorRoundKey(&state, roundKeys, 0)
        for round in 1...10 {
            shiftRows(&state)
            for index in 0..<16 { state[index] = AES128.sbox[Int(state[index])] }
            if round != 10 { mixColumns(&state) }
            xorRoundKey(&state, roundKeys, round)
        }
        return state
    }

    /// CBC encryption with PKCS#7 padding added.
    static func encryptCBC(_ plain: [UInt8], key: [UInt8], iv: [UInt8]) -> [UInt8] {
        let roundKeys = AES128.expandKey(key)
        let pad = 16 - plain.count % 16
        let padded = plain + Array(repeating: UInt8(pad), count: pad)
        var output: [UInt8] = []
        var previous = iv
        for offset in stride(from: 0, to: padded.count, by: 16) {
            var block = Array(padded[offset..<(offset + 16)])
            for index in 0..<16 { block[index] ^= previous[index] }
            previous = encryptBlock(block, roundKeys: roundKeys)
            output += previous
        }
        return output
    }

    /// ECB encryption with PKCS#7 padding added.
    static func encryptECB(_ plain: [UInt8], key: [UInt8]) -> [UInt8] {
        let roundKeys = AES128.expandKey(key)
        let pad = 16 - plain.count % 16
        let padded = plain + Array(repeating: UInt8(pad), count: pad)
        var output: [UInt8] = []
        for offset in stride(from: 0, to: padded.count, by: 16) {
            output += encryptBlock(Array(padded[offset..<(offset + 16)]), roundKeys: roundKeys)
        }
        return output
    }

    private static func xorRoundKey(_ state: inout [UInt8], _ roundKeys: [UInt8], _ round: Int) {
        for index in 0..<16 { state[index] ^= roundKeys[round * 16 + index] }
    }

    private static func shiftRows(_ state: inout [UInt8]) {
        for row in 1..<4 {
            let values = (0..<4).map { state[row + 4 * $0] }
            for column in 0..<4 { state[row + 4 * column] = values[(column + row) % 4] }
        }
    }

    private static func mixColumns(_ state: inout [UInt8]) {
        func xtime(_ value: UInt8) -> UInt8 { value &<< 1 ^ (value & 0x80 != 0 ? 0x1b : 0) }
        for column in 0..<4 {
            let base = column * 4
            let a0 = state[base]
            let a1 = state[base + 1]
            let a2 = state[base + 2]
            let a3 = state[base + 3]
            state[base] = xtime(a0) ^ a1 ^ xtime(a1) ^ a2 ^ a3
            state[base + 1] = a0 ^ xtime(a1) ^ a2 ^ xtime(a2) ^ a3
            state[base + 2] = a0 ^ a1 ^ xtime(a2) ^ a3 ^ xtime(a3)
            state[base + 3] = xtime(a0) ^ a0 ^ a1 ^ a2 ^ xtime(a3)
        }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }

    static func bytes(_ hex: String) -> [UInt8] {
        ConfigShell.hexToBytes(hex)!
    }
}
