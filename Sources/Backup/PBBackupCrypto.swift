import Foundation
import CryptoKit
import CommonCrypto
import Security

/// 云备份档案的端到端加密。
///
/// v1 磁盘布局（所有多字节整数均为 big-endian）：
/// ```
/// prefix(14) | metadataDigest(32) | passwordVerifier(16) | salt(16) | nonce(12) | ciphertext | tag(16)
/// ```
/// prefix：
/// ```
/// magic "PBBC"(4) | version UInt16 | kdfID UInt8 | cipherID UInt8 | iterations UInt32 | saltLength UInt8 | nonceLength UInt8
/// ```
/// `metadataDigest` 覆盖 prefix、passwordVerifier、salt 和 nonce；它用于在派生密钥前
/// 识别普通元数据损坏。`passwordVerifier` 是独立校验密钥对固定上下文的 HMAC-SHA256
/// 前 16 字节。AES-GCM 的 AAD 是完整的 prefix + digest + verifier + salt + nonce。
///
/// 密码只以方法参数和派生期间的临时 Data 存在；本类型不读取或写入 UserDefaults、
/// Keychain 或磁盘。调用方仍需负责清理自己持有的密码字符串。
public enum PBBackupCrypto {
    public static let formatVersion: UInt16 = 1
    public static let productionIterations = 600_000
    public static let saltLength = 16
    public static let nonceLength = 12
    public static let tagLength = 16
    public static let keyLength = 32

    private static let magic = Array("PBBC".utf8)
    private static let kdfID: UInt8 = 1 // PBKDF2-HMAC-SHA256
    private static let cipherID: UInt8 = 1 // AES-256-GCM
    private static let prefixLength = 14
    private static let digestLength = 32
    private static let verifierLength = 16
    private static let digestOffset = prefixLength
    private static let verifierOffset = digestOffset + digestLength
    private static let fixedHeaderLength = verifierOffset + verifierLength
    private static let passwordContext = Data("PinBar/PBBackupCrypto/password-check/v1".utf8)

    public static func encrypt(_ plaintext: Data, password: String) throws -> Data {
        try encrypt(plaintext, password: password, iterations: productionIterations)
    }

    /// 仅供单元测试使用。正式调用必须使用默认的 600,000 次迭代入口。
    public static func encryptForTesting(
        _ plaintext: Data,
        password: String,
        iterations: Int
    ) throws -> Data {
        try encrypt(plaintext, password: password, iterations: iterations)
    }

    public static func decrypt(_ archive: Data, password: String) throws -> Data {
        try decrypt(archive, password: password, allowTestingIterations: false)
    }

    /// 仅供单元测试读取低迭代夹具；生产解密会拒绝低于 600,000 次的 v1 档案。
    public static func decryptForTesting(_ archive: Data, password: String) throws -> Data {
        try decrypt(archive, password: password, allowTestingIterations: true)
    }

    /// 返回档案头部记录的 KDF 迭代次数，不验证密码或密文。
    public static func iterationCount(in archive: Data) throws -> Int {
        try parseHeader(Data(archive)).iterations
    }

    private static func encrypt(
        _ plaintext: Data,
        password: String,
        iterations: Int
    ) throws -> Data {
        guard !password.isEmpty else { throw PBBackupCryptoError.emptyPassword }
        guard iterations > 0, iterations <= Int(UInt32.max) else {
            throw PBBackupCryptoError.invalidIterations
        }

        let salt = try randomBytes(count: saltLength)
        let nonceData = try randomBytes(count: nonceLength)
        let keys = try deriveKeys(password: password, salt: salt, iterations: iterations)
        let nonce = try AES.GCM.Nonce(data: nonceData)

        var prefix = Data()
        prefix.append(contentsOf: magic)
        append(formatVersion, to: &prefix)
        prefix.append(kdfID)
        prefix.append(cipherID)
        append(UInt32(iterations), to: &prefix)
        prefix.append(UInt8(saltLength))
        prefix.append(UInt8(nonceLength))

        let passwordVerifier = try makePasswordVerifier(using: keys.verificationKey)
        var digestInput = prefix
        digestInput.append(passwordVerifier)
        digestInput.append(salt)
        digestInput.append(nonceData)
        let metadataDigest = Data(SHA256.hash(data: digestInput))

        var metadata = prefix
        metadata.append(metadataDigest)
        metadata.append(passwordVerifier)
        metadata.append(salt)
        metadata.append(nonceData)

        do {
            let sealed = try AES.GCM.seal(
                plaintext,
                using: keys.encryptionKey,
                nonce: nonce,
                authenticating: metadata
            )
            var archive = metadata
            archive.append(sealed.ciphertext)
            archive.append(sealed.tag)
            return archive
        } catch let error as PBBackupCryptoError {
            throw error
        } catch {
            throw PBBackupCryptoError.encryptionFailed
        }
    }

    private static func decrypt(
        _ archive: Data,
        password: String,
        allowTestingIterations: Bool
    ) throws -> Data {
        guard !password.isEmpty else { throw PBBackupCryptoError.emptyPassword }
        let input = Data(archive)
        let header = try parseHeader(input)

        if !allowTestingIterations && header.iterations < productionIterations {
            throw PBBackupCryptoError.weakKDFIterations(header.iterations)
        }

        let keys = try deriveKeys(
            password: password,
            salt: header.salt,
            iterations: header.iterations
        )
        let expectedVerifier = try makePasswordVerifier(using: keys.verificationKey)
        guard constantTimeEqual(expectedVerifier, header.passwordVerifier) else {
            throw PBBackupCryptoError.wrongPassword
        }

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: header.nonce),
                ciphertext: input.subdata(in: header.ciphertextRange),
                tag: input.subdata(in: header.tagRange)
            )
        } catch {
            throw PBBackupCryptoError.invalidArchive
        }

        do {
            return try AES.GCM.open(
                sealedBox,
                using: keys.encryptionKey,
                authenticating: header.authenticatedMetadata
            )
        } catch CryptoKitError.authenticationFailure {
            throw PBBackupCryptoError.payloadTampered
        } catch {
            throw PBBackupCryptoError.payloadTampered
        }
    }

    private static func parseHeader(_ input: Data) throws -> Header {
        guard input.count >= fixedHeaderLength + saltLength + nonceLength + tagLength else {
            throw PBBackupCryptoError.truncatedArchive
        }
        guard Array(input.prefix(magic.count)) == magic else {
            throw PBBackupCryptoError.invalidArchive
        }

        let version = readUInt16(input, offset: 4)
        guard version == formatVersion else {
            throw PBBackupCryptoError.unsupportedVersion(version)
        }
        guard input[6] == kdfID, input[7] == cipherID else {
            throw PBBackupCryptoError.unsupportedAlgorithm
        }

        let iterations = Int(readUInt32(input, offset: 8))
        guard iterations > 0 else { throw PBBackupCryptoError.invalidIterations }
        let storedSaltLength = Int(input[12])
        let storedNonceLength = Int(input[13])
        guard storedSaltLength == saltLength, storedNonceLength == nonceLength else {
            throw PBBackupCryptoError.unsupportedAlgorithm
        }

        let saltRange = fixedHeaderLength..<(fixedHeaderLength + storedSaltLength)
        let nonceStart = saltRange.upperBound
        let nonceRange = nonceStart..<(nonceStart + storedNonceLength)
        let metadataEnd = nonceRange.upperBound
        guard input.count >= metadataEnd + tagLength else {
            throw PBBackupCryptoError.truncatedArchive
        }

        let storedDigest = input.subdata(in: digestOffset..<verifierOffset)
        let storedVerifier = input.subdata(in: verifierOffset..<fixedHeaderLength)
        let salt = input.subdata(in: saltRange)
        let nonce = input.subdata(in: nonceRange)

        var digestInput = input.subdata(in: 0..<prefixLength)
        digestInput.append(storedVerifier)
        digestInput.append(salt)
        digestInput.append(nonce)
        let calculatedDigest = Data(SHA256.hash(data: digestInput))
        guard constantTimeEqual(calculatedDigest, storedDigest) else {
            throw PBBackupCryptoError.metadataTampered
        }

        let ciphertextRange = metadataEnd..<(input.count - tagLength)
        let tagRange = (input.count - tagLength)..<input.count
        return Header(
            version: version,
            iterations: iterations,
            salt: salt,
            nonce: nonce,
            passwordVerifier: storedVerifier,
            authenticatedMetadata: input.subdata(in: 0..<metadataEnd),
            ciphertextRange: ciphertextRange,
            tagRange: tagRange
        )
    }

    private static func deriveKeys(
        password: String,
        salt: Data,
        iterations: Int
    ) throws -> (encryptionKey: SymmetricKey, verificationKey: SymmetricKey) {
        let passwordData = Data(password.utf8)
        guard !passwordData.isEmpty else { throw PBBackupCryptoError.emptyPassword }
        guard iterations > 0, iterations <= Int(UInt32.max) else {
            throw PBBackupCryptoError.invalidIterations
        }

        var derived = [UInt8](repeating: 0, count: keyLength * 2)
        let status: Int32 = passwordData.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordData.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw PBBackupCryptoError.keyDerivationFailed(status)
        }

        let encryptionData = Data(derived[0..<keyLength])
        let verificationData = Data(derived[keyLength..<(keyLength * 2)])
        _ = derived.withUnsafeMutableBytes { bytes in
            memset_s(bytes.baseAddress, bytes.count, 0, bytes.count)
        }
        return (
            SymmetricKey(data: encryptionData),
            SymmetricKey(data: verificationData)
        )
    }

    private static func makePasswordVerifier(using key: SymmetricKey) throws -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: passwordContext, using: key)
        return Data(code.prefix(verifierLength))
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw PBBackupCryptoError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private static func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24
            | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) {
            difference |= left ^ right
        }
        return difference == 0
    }

    private struct Header {
        let version: UInt16
        let iterations: Int
        let salt: Data
        let nonce: Data
        let passwordVerifier: Data
        let authenticatedMetadata: Data
        let ciphertextRange: Range<Int>
        let tagRange: Range<Int>
    }
}

public enum PBBackupCryptoError: Error, Equatable, LocalizedError {
    case emptyPassword
    case invalidIterations
    case weakKDFIterations(Int)
    case invalidArchive
    case truncatedArchive
    case unsupportedVersion(UInt16)
    case unsupportedAlgorithm
    case metadataTampered
    case wrongPassword
    case payloadTampered
    case keyDerivationFailed(Int32)
    case randomGenerationFailed(Int32)
    case encryptionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "The backup password must not be empty."
        case .invalidIterations:
            return "The backup KDF iteration count is invalid."
        case .weakKDFIterations(let count):
            return "The backup uses only \(count) KDF iterations; a test archive is required."
        case .invalidArchive:
            return "The backup is not a supported encrypted archive."
        case .truncatedArchive:
            return "The encrypted backup is truncated."
        case .unsupportedVersion(let version):
            return "Encrypted backup version \(version) is not supported."
        case .unsupportedAlgorithm:
            return "The encrypted backup uses an unsupported KDF or cipher."
        case .metadataTampered:
            return "The backup header or metadata was changed or damaged."
        case .wrongPassword:
            return "The backup password is incorrect."
        case .payloadTampered:
            return "The encrypted backup payload failed authentication and may be damaged or modified."
        case .keyDerivationFailed(let status):
            return "Backup key derivation failed with status \(status)."
        case .randomGenerationFailed(let status):
            return "Secure random generation failed with status \(status)."
        case .encryptionFailed:
            return "The backup could not be encrypted."
        }
    }
}
