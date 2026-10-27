import Foundation
import CryptoKit
import LocalAuthentication
import CommonCrypto
import Security

/// On-disk vault format.
///
///   master key K (random 256-bit) encrypts everything.
///   K is wrapped with ECDH(ephemeral P-256, Secure Enclave P-256) -> HKDF -> AES-GCM.
///   The Secure Enclave key never leaves the chip and requires Touch ID / your Mac
///   password for every use, so the vault file and key blob are useless if copied
///   off this Mac, and useless on this Mac without you physically approving.
///   An optional passphrase is mixed into the wrap key as a second factor.
///
///   Each secret is sealed separately (AAD = entry id) so only the one you ask
///   for is ever decrypted, and entries can't be swapped between slots.
struct VaultEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var note: String
    var created: Date
    var updated: Date
    var sealed: Data
}

struct VaultIndex: Codable {
    var entries: [VaultEntry]
}

struct VaultFile: Codable {
    var version: Int
    var ephemeralPublicKey: Data
    var wrappedKey: Data
    var passphraseSalt: Data?
    var payload: Data
}

/// Portable backup: protected only by a recovery passphrase, so it can be restored on a new Mac.
struct VaultBackup: Codable {
    var version: Int
    var salt: Data
    var iterations: UInt32
    var payload: Data
}

enum VaultError: LocalizedError {
    case unavailable, notSetUp, alreadySetUp, compromised, wrongPassphrase, passphraseRequired
    case cancelled, corrupted, notFound(String), duplicate(String), invalidName, weakPassphrase

    var errorDescription: String? {
        switch self {
        case .unavailable: return "This Mac has no Secure Enclave."
        case .notSetUp: return "Vault isn't set up yet."
        case .alreadySetUp: return "A vault already exists."
        case .compromised: return "Refusing to unlock: a debugger or injected library is attached to Orbit."
        case .wrongPassphrase: return "Wrong passphrase."
        case .passphraseRequired: return "This vault needs its passphrase."
        case .cancelled: return "Authentication cancelled."
        case .corrupted: return "Vault file failed its integrity check. It was modified or damaged."
        case .notFound(let n): return "No key named “\(n)”."
        case .duplicate(let n): return "A key named “\(n)” already exists."
        case .invalidName: return "Names can use letters, numbers, - _ . and spaces (max 64)."
        case .weakPassphrase: return "Use at least 12 characters."
        }
    }
}

enum VaultCore {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appendingPathComponent("Orbit", isDirectory: true)
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["ORBIT_TEST_DIR"] { url = URL(fileURLWithPath: test) }
        #endif
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
        return url
    }()

    static var keyBlobURL: URL { dir.appendingPathComponent("vault.sekey") }
    static var fileURL: URL { dir.appendingPathComponent("vault.bin") }

    static var isSetUp: Bool {
        FileManager.default.fileExists(atPath: fileURL.path) && FileManager.default.fileExists(atPath: keyBlobURL.path)
    }

    static var usesPassphrase: Bool { (try? load())?.passphraseSalt != nil }

    private static let pbkdfRounds: UInt32 = 1_000_000

    #if DEBUG
    /// Tests can't press Touch ID.
    static var presenceFlags: SecAccessControlCreateFlags = ProcessInfo.processInfo.environment["ORBIT_TEST_DIR"] != nil ? [.privateKeyUsage] : [.privateKeyUsage, .userPresence]
    #else
    static let presenceFlags: SecAccessControlCreateFlags = [.privateKeyUsage, .userPresence]
    #endif
    private static let indexAAD = Data("orbit-index-v1".utf8)

    // MARK: Setup / unlock

    static func setUp(passphrase: String?) throws -> SymmetricKey {
        guard SecureEnclave.isAvailable else { throw VaultError.unavailable }
        guard !isSetUp else { throw VaultError.alreadySetUp }
        if let p = passphrase, p.count < 12 { throw VaultError.weakPassphrase }

        var cfErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, presenceFlags, &cfErr
        ) else { throw cfErr!.takeRetainedValue() as Error }

        let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let master = SymmetricKey(size: .bits256)
        let salt = passphrase == nil ? nil : randomBytes(16)
        let eph = P256.KeyAgreement.PrivateKey()
        let ephPub = eph.publicKey.x963Representation
        let shared = try eph.sharedSecretFromKeyAgreement(with: se.publicKey)
        let wrapKey = deriveWrapKey(shared: shared, ephPub: ephPub, passphrase: passphrase, salt: salt)
        let wrapped = try master.withUnsafeBytes { raw in
            try AES.GCM.seal(Data(raw), using: wrapKey, authenticating: ephPub).combined!
        }
        let file = VaultFile(version: 1, ephemeralPublicKey: ephPub, wrappedKey: wrapped,
                             passphraseSalt: salt, payload: try sealIndex(VaultIndex(entries: []), key: master))
        try atomicWrite(se.dataRepresentation, to: keyBlobURL)
        try save(file)
        return master
    }

    /// Prompts Touch ID / Mac password via the Secure Enclave. Blocks, so call off the main thread.
    static func unlock(reason: String, passphrase: String?) throws -> SymmetricKey {
        guard isSetUp else { throw VaultError.notSetUp }
        if Hardening.environmentCompromised { throw VaultError.compromised }
        let file = try load()
        if file.passphraseSalt != nil && (passphrase ?? "").isEmpty { throw VaultError.passphraseRequired }

        let ctx = LAContext()
        ctx.localizedReason = reason
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        let blob = try Data(contentsOf: keyBlobURL)
        let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
        let ephPub = try P256.KeyAgreement.PublicKey(x963Representation: file.ephemeralPublicKey)
        let shared: SharedSecret
        do {
            shared = try se.sharedSecretFromKeyAgreement(with: ephPub)
        } catch {
            throw VaultError.cancelled
        }
        let wrapKey = deriveWrapKey(shared: shared, ephPub: file.ephemeralPublicKey,
                                    passphrase: file.passphraseSalt == nil ? nil : passphrase,
                                    salt: file.passphraseSalt)
        do {
            var raw = try AES.GCM.open(AES.GCM.SealedBox(combined: file.wrappedKey), using: wrapKey,
                                       authenticating: file.ephemeralPublicKey)
            defer { raw.resetBytes(in: 0..<raw.count) }
            return SymmetricKey(data: raw)
        } catch {
            throw file.passphraseSalt != nil ? VaultError.wrongPassphrase : VaultError.corrupted
        }
    }

    // MARK: Entries

    static func index(key: SymmetricKey) throws -> VaultIndex {
        let file = try load()
        do {
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: file.payload), using: key, authenticating: indexAAD)
            return try JSONDecoder().decode(VaultIndex.self, from: data)
        } catch {
            throw VaultError.corrupted
        }
    }

    static func write(index: VaultIndex, key: SymmetricKey) throws {
        var file = try load()
        file.payload = try sealIndex(index, key: key)
        try save(file)
    }

    static func reveal(_ entry: VaultEntry, key: SymmetricKey) throws -> String {
        do {
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: entry.sealed), using: key,
                                        authenticating: Data(entry.id.uuidString.utf8))
            return String(decoding: data, as: UTF8.self)
        } catch {
            throw VaultError.corrupted
        }
    }

    static func seal(_ secret: String, id: UUID, key: SymmetricKey) throws -> Data {
        try AES.GCM.seal(Data(secret.utf8), using: key, authenticating: Data(id.uuidString.utf8)).combined!
    }

    static func validName(_ name: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
        return !name.isEmpty && name.count <= 64 && name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: Backup

    static func exportBackup(key: SymmetricKey, recoveryPassphrase: String, to url: URL) throws {
        guard recoveryPassphrase.count >= 12 else { throw VaultError.weakPassphrase }
        let idx = try index(key: key)
        // Re-seal plaintext under a passphrase-only key so it survives losing this Mac.
        struct Plain: Codable { var name: String; var note: String; var value: String }
        let plain = try idx.entries.map { Plain(name: $0.name, note: $0.note, value: try reveal($0, key: key)) }
        var json = try JSONEncoder().encode(plain)
        defer { json.resetBytes(in: 0..<json.count) }
        let salt = randomBytes(16)
        let bk = pbkdf2(recoveryPassphrase, salt: salt, rounds: pbkdfRounds)
        let sealed = try AES.GCM.seal(json, using: bk, authenticating: Data("orbit-backup-v1".utf8)).combined!
        let backup = VaultBackup(version: 1, salt: salt, iterations: pbkdfRounds, payload: sealed)
        try atomicWrite(try JSONEncoder().encode(backup), to: url)
    }

    static func importBackup(from url: URL, recoveryPassphrase: String, key: SymmetricKey) throws -> Int {
        let backup = try JSONDecoder().decode(VaultBackup.self, from: Data(contentsOf: url))
        let bk = pbkdf2(recoveryPassphrase, salt: backup.salt, rounds: backup.iterations)
        struct Plain: Codable { var name: String; var note: String; var value: String }
        let items: [Plain]
        do {
            var data = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.payload), using: bk,
                                        authenticating: Data("orbit-backup-v1".utf8))
            defer { data.resetBytes(in: 0..<data.count) }
            items = try JSONDecoder().decode([Plain].self, from: data)
        } catch {
            throw VaultError.wrongPassphrase
        }
        var idx = try index(key: key)
        var added = 0
        for item in items where !idx.entries.contains(where: { $0.name.caseInsensitiveCompare(item.name) == .orderedSame }) {
            let id = UUID()
            idx.entries.append(VaultEntry(id: id, name: item.name, note: item.note, created: Date(), updated: Date(),
                                          sealed: try seal(item.value, id: id, key: key)))
            added += 1
        }
        try write(index: idx, key: key)
        return added
    }

    /// Permanently destroys the vault (Secure Enclave key blob + data). Irrecoverable without a backup.
    static func destroy() throws {
        for url in [fileURL, keyBlobURL] where FileManager.default.fileExists(atPath: url.path) {
            if let h = try? FileHandle(forWritingTo: url) {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                h.write(randomBytes(max(size, 1)))
                try? h.synchronize()
                try? h.close()
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Helpers

    private static func deriveWrapKey(shared: SharedSecret, ephPub: Data, passphrase: String?, salt: Data?) -> SymmetricKey {
        var ikm = shared.withUnsafeBytes { Data($0) }
        if let passphrase, let salt {
            pbkdf2(passphrase, salt: salt, rounds: pbkdfRounds).withUnsafeBytes { ikm.append(contentsOf: $0) }
        }
        defer { ikm.resetBytes(in: 0..<ikm.count) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: ephPub,
                                      info: Data("orbit-vault-wrap-v1".utf8), outputByteCount: 32)
    }

    static func pbkdf2(_ passphrase: String, salt: Data, rounds: UInt32) -> SymmetricKey {
        var out = Data(count: 32)
        let pw = Array(passphrase.utf8)
        _ = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                                     o.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        defer { out.resetBytes(in: 0..<out.count) }
        return SymmetricKey(data: out)
    }

    private static func sealIndex(_ idx: VaultIndex, key: SymmetricKey) throws -> Data {
        try AES.GCM.seal(try JSONEncoder().encode(idx), using: key, authenticating: indexAAD).combined!
    }

    static func load() throws -> VaultFile {
        guard isSetUp else { throw VaultError.notSetUp }
        do {
            return try JSONDecoder().decode(VaultFile.self, from: Data(contentsOf: fileURL))
        } catch {
            throw VaultError.corrupted
        }
    }

    private static func save(_ file: VaultFile) throws {
        try atomicWrite(try JSONEncoder().encode(file), to: fileURL)
    }

    static func atomicWrite(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let ok = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) == data.count }
        fsync(fd)
        close(fd)
        guard ok, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw POSIXError(.EIO)
        }
    }

    static func randomBytes(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }
}
