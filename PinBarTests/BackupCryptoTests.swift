import XCTest
@testable import PinBar

final class BackupCryptoTests: XCTestCase {
    private let testIterations = 1_000
    private let password = "correct horse battery staple"

    func testProductionKDFPolicyIsAtLeast600000() {
        XCTAssertGreaterThanOrEqual(PBBackupCrypto.productionIterations, 600_000)
        XCTAssertEqual(PBBackupCrypto.formatVersion, 1)
    }

    func testProductionEncryptDecryptRoundTripAndHeaderIterations() throws {
        let plaintext = Data("""
        {"format":"PinBarBackup","secretLikeFixture":"not-a-real-secret"}
        """.utf8)

        let encrypted = try PBBackupCrypto.encrypt(plaintext, password: password)
        XCTAssertEqual(try PBBackupCrypto.iterationCount(in: encrypted), 600_000)
        let decrypted = try PBBackupCrypto.decrypt(encrypted, password: password)
        XCTAssertEqual(decrypted, plaintext)
    }

    func testRoundTripEmptyAndBinaryPayloadsWithTestKDF() throws {
        let payloads = [
            Data(),
            Data([0x00, 0x01, 0xFE, 0xFF, 0x00, 0x42]),
            Data(repeating: 0x7B, count: 8_192)
        ]

        for plaintext in payloads {
            let encrypted = try PBBackupCrypto.encryptForTesting(
                plaintext,
                password: password,
                iterations: testIterations
            )
            XCTAssertEqual(try PBBackupCrypto.iterationCount(in: encrypted), testIterations)
            let decrypted = try PBBackupCrypto.decryptForTesting(encrypted, password: password)
            XCTAssertEqual(decrypted, plaintext)
        }
    }

    func testRandomSaltAndNonceProduceDifferentArchives() throws {
        let plaintext = Data("same plaintext for nonce uniqueness".utf8)
        let first = try PBBackupCrypto.encryptForTesting(
            plaintext, password: password, iterations: testIterations
        )
        let second = try PBBackupCrypto.encryptForTesting(
            plaintext, password: password, iterations: testIterations
        )

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.count, second.count)
        // prefix 固定；salt/nonce 从 prefix 后开始，必须不同。
        let prefixLength = 14
        XCTAssertEqual(first.prefix(prefixLength), second.prefix(prefixLength))
        XCTAssertNotEqual(
            first.subdata(in: prefixLength..<90),
            second.subdata(in: prefixLength..<90)
        )
        XCTAssertNotEqual(
            first.suffix(plaintext.count + PBBackupCrypto.tagLength),
            second.suffix(plaintext.count + PBBackupCrypto.tagLength)
        )
    }

    func testWrongPasswordIsReportedSeparately() throws {
        let archive = try makeArchive()
        XCTAssertThrowsError(try PBBackupCrypto.decryptForTesting(archive, password: "wrong password")) {
            XCTAssertEqual($0 as? PBBackupCryptoError, .wrongPassword)
        }
    }

    func testMetadataCiphertextTagVersionAndTruncationFailuresAreExplicit() throws {
        let plaintext = Data(repeating: 0x41, count: 256)
        let archive = try makeArchive(plaintext: plaintext)

        var corruptedMetadata = archive
        corruptedMetadata[14] ^= 0x01
        assertCryptoError(.metadataTampered, try decrypt(corruptedMetadata))

        var corruptedSalt = archive
        corruptedSalt[62] ^= 0x01
        assertCryptoError(.metadataTampered, try decrypt(corruptedSalt))

        var corruptedCiphertext = archive
        let ciphertextOffset = 90
        corruptedCiphertext[ciphertextOffset] ^= 0x01
        assertCryptoError(.payloadTampered, try decrypt(corruptedCiphertext))

        var corruptedTag = archive
        corruptedTag[corruptedTag.count - 1] ^= 0x01
        assertCryptoError(.payloadTampered, try decrypt(corruptedTag))

        var unsupportedVersion = archive
        unsupportedVersion[4] = 0
        unsupportedVersion[5] = 2
        assertCryptoError(.unsupportedVersion(2), try decrypt(unsupportedVersion))

        let truncated = archive.prefix(20)
        assertCryptoError(.truncatedArchive, try decrypt(Data(truncated)))

        var badMagic = archive
        badMagic[0] ^= 0xFF
        assertCryptoError(.invalidArchive, try decrypt(badMagic))
    }

    func testProductionDecryptRejectsWeakTestKDF() throws {
        let archive = try makeArchive()
        XCTAssertThrowsError(try PBBackupCrypto.decrypt(archive, password: password)) { error in
            XCTAssertEqual(error as? PBBackupCryptoError, .weakKDFIterations(testIterations))
        }
    }

    func testEmptyPasswordAndInvalidIterationsAreRejected() {
        XCTAssertThrowsError(try PBBackupCrypto.encrypt(Data("x".utf8), password: "")) {
            XCTAssertEqual($0 as? PBBackupCryptoError, .emptyPassword)
        }
        XCTAssertThrowsError(
            try PBBackupCrypto.encryptForTesting(Data("x".utf8), password: password, iterations: 0)
        ) {
            XCTAssertEqual($0 as? PBBackupCryptoError, .invalidIterations)
        }
    }

    func testCiphertextDoesNotContainPlaintextOrPasswordBytes() throws {
        let secretLikePlaintext = Data("""
        PINBAR_BACKUP_SENSITIVE_MARKER_9f8e7d6c
        bookmarks and scripts must never appear verbatim
        """.utf8)
        let archive = try makeArchive(plaintext: secretLikePlaintext)

        XCTAssertNil(archive.range(of: secretLikePlaintext))
        XCTAssertNil(archive.range(of: Data(password.utf8)))
        XCTAssertFalse(String(decoding: archive, as: UTF8.self).contains("PINBAR_BACKUP_SENSITIVE_MARKER"))
    }

    // MARK: Helpers

    private func makeArchive(plaintext: Data = Data("encrypted backup payload".utf8)) throws -> Data {
        try PBBackupCrypto.encryptForTesting(
            plaintext,
            password: password,
            iterations: testIterations
        )
    }

    private func decrypt(_ archive: Data) throws -> Data {
        try PBBackupCrypto.decryptForTesting(archive, password: password)
    }

    private func assertCryptoError(
        _ expected: PBBackupCryptoError,
        _ expression: @autoclosure () throws -> Data,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual(error as? PBBackupCryptoError, expected, file: file, line: line)
        }
    }
}
