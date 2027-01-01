@testable import MouseConfig
@testable import MouseModels
import Testing

@Suite("AES-128")
struct AES128Tests {
    private static let fipsKey = "000102030405060708090a0b0c0d0e0f"
    private static let nistKey = "2b7e151628aed2a6abf7158809cf4f3c"

    @Test("FIPS-197 C.1 block decrypts")
    func fipsBlock() {
        let key = TestAES.bytes(Self.fipsKey)
        let plain = TestAES.bytes("00112233445566778899aabbccddeeff")
        let cipher = TestAES.bytes("69c4e0d86a7b0430d8cdb78070b4c55a")
        let roundKeys = AES128.expandKey(key)
        #expect(AES128.decryptBlock(cipher, roundKeys: roundKeys) == plain)
        #expect(TestAES.encryptBlock(plain, roundKeys: roundKeys) == cipher)
    }

    @Test("FIPS-197 Appendix B key schedule and block")
    func fipsAppendixB() {
        let key = TestAES.bytes(Self.nistKey)
        let plain = TestAES.bytes("3243f6a8885a308d313198a2e0370734")
        let cipher = TestAES.bytes("3925841d02dc09fbdc118597196a0b32")
        let roundKeys = AES128.expandKey(key)
        #expect(Array(roundKeys[16..<20]) == TestAES.bytes("a0fafe17"), "w[4] of the key schedule")
        #expect(AES128.decryptBlock(cipher, roundKeys: roundKeys) == plain)
        #expect(TestAES.encryptBlock(plain, roundKeys: roundKeys) == cipher)
    }

    @Test("NIST SP 800-38A ECB vector")
    func nistECB() {
        let key = TestAES.bytes(Self.nistKey)
        let cipher = TestAES.bytes("3ad77bb40d7a3660a89ecaf32466ef97")
        #expect(
            AES128.decryptBlock(cipher, roundKeys: AES128.expandKey(key))
                == TestAES.bytes("6bc1bee22e409f96e93d7e117393172a"))
    }

    @Test("CBC round-trips multi-block text and rejects bad padding")
    func cbc() {
        let key = Array("0123456789abcdef".utf8)
        let iv = Array("fedcba9876543210".utf8)
        let plain = Array(#"{"sites":[{"key":"a","name":"示例站点"}],"spider":"./x.jar"}"#.utf8)
        #expect(plain.count > 48)
        let cipher = TestAES.encryptCBC(plain, key: key, iv: iv)
        #expect(cipher.count == (plain.count / 16 + 1) * 16, "always one padding block")
        #expect(AES128.decryptCBC(cipher, key: key, iv: iv) == plain)

        var corrupted = cipher
        corrupted[corrupted.count - 1] ^= 0x5a
        #expect(AES128.decryptCBC(corrupted, key: key, iv: iv) == nil, "a wrong last byte breaks the padding")
        #expect(AES128.decryptCBC(Array(cipher.dropLast(5)), key: key, iv: iv) == nil, "not a multiple of 16")
        #expect(AES128.decryptCBC([], key: key, iv: iv) == nil)

        let ecb = TestAES.encryptECB(plain, key: key)
        #expect(AES128.decryptECB(ecb, key: key) == plain)
    }

    @Test("Text keys are right-padded with zeros to 16 bytes")
    func paddedKeys() {
        #expect(AES128.paddedKey("k") == Array("k000000000000000".utf8))
        #expect(
            AES128.paddedKey("0123456789abcdefghij") == Array("0123456789abcdef".utf8), "overlong keys are truncated")
        let key = AES128.paddedKey("secret")
        let plain = Array("0123456789abcdef".utf8)
        #expect(AES128.decryptECB(TestAES.encryptECB(plain, key: key), key: key) == plain)
    }
}

@Suite("Base64")
struct Base64Tests {
    @Test(arguments: [
        ("", ""),
        ("f", "Zg=="),
        ("fo", "Zm8="),
        ("foo", "Zm9v"),
        ("foob", "Zm9vYg=="),
        ("fooba", "Zm9vYmE="),
        ("foobar", "Zm9vYmFy"),
    ])
    func rfc4648(plain: String, encoded: String) {
        #expect(Base64.encode(Array(plain.utf8)) == encoded)
        #expect(Base64.decode(encoded) == Array(plain.utf8))
    }

    @Test("Decoding tolerates whitespace, missing padding and the URL-safe alphabet")
    func lenientDecoding() {
        #expect(Base64.decode("Zm9v\n YmFy\r\n") == Array("foobar".utf8))
        #expect(Base64.decode("Zm8") == Array("fo".utf8))
        #expect(Base64.decode("Zm9vYg") == Array("foob".utf8))
        #expect(Base64.decode("-_8") == [0xfb, 0xff], "URL-safe -_ for +/")
        #expect(Base64.decode("+/8") == [0xfb, 0xff])
    }

    @Test("Decoding rejects impossible input")
    func invalid() {
        #expect(Base64.decode("Z") == nil, "a single symbol cannot form a byte")
        #expect(Base64.decode("Zm9v!") == nil, "character outside the alphabet")
        #expect(Base64.decode("Zm=9v") == nil, "data after padding")
        #expect(Base64.decode("Z\u{00e9}9v") == nil, "non-ASCII bytes")
    }

    @Test("Round-trips arbitrary byte lengths")
    func roundTrip() {
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
        for length in 1...70 {
            var bytes: [UInt8] = []
            for _ in 0..<length {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                bytes.append(UInt8(truncatingIfNeeded: seed >> 33))
            }
            let decoded = Base64.decode(Base64.encode(bytes))
            #expect(decoded == bytes)
        }
    }
}
