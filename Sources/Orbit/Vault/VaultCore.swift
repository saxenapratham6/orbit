import Foundation
import CryptoKit
import LocalAuthentication
import CommonCrypto
import Security

/// On-disk vault format (v2).
///
///   master key K (random 256-bit) encrypts everything with AES-256-GCM.
///   K is wrapped by a key derived from THREE independent secrets, all required:
///     1. ECDH between an ephemeral P-256 key and a Secure Enclave P-256 key   (classical)
///     2. ML-KEM-768 decapsulation by a Secure Enclave ML-KEM key            (post-quantum)
///     3. optional passphrase, PBKDF2-HMAC-SHA512 at 2,000,000 rounds
///   combined with HKDF-SHA512. Breaking one primitive (including by a future quantum
///   computer) is not enough; an attacker would need to break both key exchanges.
///   Both Secure Enclave keys are created with a user-presence (or biometry-only) ACL,
///   never leave the chip, and are useless off this Mac.
///
///   Each secret is sealed separately (AAD = entry id) so only the one you ask
///   for is ever decrypted, and entries can't be swapped between slots.
///   v1 vaults (P-256 only) are upgraded to v2 the first time they're unlocked.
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
    /// v2: ML-KEM-768 ciphertext encapsulated to the Secure Enclave ML-KEM key.
    var pqCiphertext: Data?
    /// v2: Touch ID only, no Mac-password fallback.
    var biometryOnly: Bool?
}

/// Portable backup: protected only by a recovery passphrase, so it can be restored on a new Mac.
struct VaultBackup: Codable {
    var version: Int
    var salt: Data
    var iterations: UInt32
    var payload: Data
    /// "sha512" for v2 backups; nil means the original PBKDF2-SHA256.
    var prf: String?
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
        case .weakPassphrase: return "Use at least 12 characters (16 for backups)."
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
    static var pqKeyURL: URL { dir.appendingPathComponent("vault.pqkey") }

    static var isSetUp: Bool {
        FileManager.default.fileExists(atPath: fileURL.path) && FileManager.default.fileExists(atPath: keyBlobURL.path)
    }

    static var usesPassphrase: Bool { (try? load())?.passphraseSalt != nil }
    static var isPostQuantum: Bool { (try? load())?.pqCiphertext != nil }
    static var isBiometryOnly: Bool { (try? load())?.biometryOnly == true }

    private static let v1Rounds: UInt32 = 1_000_000
    private static let v2Rounds: UInt32 = 2_000_000

    #if DEBUG
    /// Tests can't press Touch ID.
    static let testMode = ProcessInfo.processInfo.environment["ORBIT_TEST_DIR"] != nil
    #else
    static let testMode = false
    #endif

    private static func accessControl(biometryOnly: Bool) throws -> SecAccessControl {
        let flags: SecAccessControlCreateFlags = testMode ? [.privateKeyUsage]
            : biometryOnly ? [.privateKeyUsage, .biometryCurrentSet] : [.privateKeyUsage, .userPresence]
        var cfErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &cfErr) else {
            throw cfErr!.takeRetainedValue() as Error
        }
        return access
    }
    private static let indexAAD = Data("orbit-index-v1".utf8)

    // MARK: Setup / unlock

    static func setUp(passphrase: String?, biometryOnly: Bool = false) throws -> SymmetricKey {
        guard SecureEnclave.isAvailable else { throw VaultError.unavailable }
        guard !isSetUp else { throw VaultError.alreadySetUp }
        if let p = passphrase, p.count < 12 { throw VaultError.weakPassphrase }

        let access = try accessControl(biometryOnly: biometryOnly)
        let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let pq = try SecureEnclave.MLKEM768.PrivateKey(accessControl: access)
        let master = SymmetricKey(size: .bits256)
        let eph = P256.KeyAgreement.PrivateKey()
        let ecdh = try eph.sharedSecretFromKeyAgreement(with: se.publicKey)
        let file = try wrapV2(master: master, ecdh: ecdh, ephPub: eph.publicKey.x963Representation,
                              pqPublic: pq.publicKey, passphrase: passphrase, biometryOnly: biometryOnly,
                              payload: try sealIndex(VaultIndex(entries: []), key: master))
        try atomicWrite(se.dataRepresentation, to: keyBlobURL)
        try atomicWrite(pq.dataRepresentation, to: pqKeyURL)
        try save(file)
        return master
    }

    /// Prompts Touch ID / Mac password once, then uses both Secure Enclave keys. Blocks: call off the main thread.
    static func unlock(reason: String, passphrase: String?) throws -> SymmetricKey {
        guard isSetUp else { throw VaultError.notSetUp }
        if Hardening.environmentCompromised { throw VaultError.compromised }
        let file = try load()
        if file.passphraseSalt != nil && (passphrase ?? "").isEmpty { throw VaultError.passphraseRequired }

        // One authentication, reused for both Secure Enclave operations below, then invalidated.
        let ctx = LAContext()
        ctx.localizedReason = reason
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        defer { ctx.invalidate() }
        if !testMode {
            let policy: LAPolicy = file.biometryOnly == true ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
            let done = DispatchSemaphore(value: 0)
            var ok = false
            ctx.evaluatePolicy(policy, localizedReason: reason) { success, _ in ok = success; done.signal() }
            done.wait()
            guard ok else { throw VaultError.cancelled }
        }

        let se = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: try Data(contentsOf: keyBlobURL),
                                                                authenticationContext: ctx)
        let ecdh: SharedSecret
        do {
            ecdh = try se.sharedSecretFromKeyAgreement(with: try P256.KeyAgreement.PublicKey(x963Representation: file.ephemeralPublicKey))
        } catch {
            throw VaultError.cancelled
        }

        guard let pqCiphertext = file.pqCiphertext else {
            // v1 vault: open the old way, then upgrade it in place to the hybrid format.
            let master = try openV1(file, ecdh: ecdh, passphrase: passphrase)
            try? upgradeToV2(file, master: master, ecdh: ecdh, passphrase: passphrase)
            return master
        }

        let pq = try SecureEnclave.MLKEM768.PrivateKey(dataRepresentation: try Data(contentsOf: pqKeyURL), authenticationContext: ctx)
        let pqShared: SymmetricKey
        do {
            pqShared = try pq.decapsulate(pqCiphertext)
        } catch {
            throw VaultError.corrupted
        }
        let wrapKey = deriveWrapKeyV2(ecdh: ecdh, pqShared: pqShared, ephPub: file.ephemeralPublicKey,
                                      pqCiphertext: pqCiphertext, passphrase: passphrase, salt: file.passphraseSalt)
        do {
            var raw = try AES.GCM.open(AES.GCM.SealedBox(combined: file.wrappedKey), using: wrapKey,
                                       authenticating: wrapAAD(file.ephemeralPublicKey, pqCiphertext))
            defer { raw.resetBytes(in: 0..<raw.count) }
            return SymmetricKey(data: raw)
        } catch {
            throw file.passphraseSalt != nil ? VaultError.wrongPassphrase : VaultError.corrupted
        }
    }

    private static func openV1(_ file: VaultFile, ecdh: SharedSecret, passphrase: String?) throws -> SymmetricKey {
        var ikm = ecdh.withUnsafeBytes { Data($0) }
        if let salt = file.passphraseSalt, let passphrase {
            pbkdf2(passphrase, salt: salt, rounds: v1Rounds, sha512: false).withUnsafeBytes { ikm.append(contentsOf: $0) }
        }
        defer { ikm.resetBytes(in: 0..<ikm.count) }
        let wrapKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: file.ephemeralPublicKey,
                                             info: Data("orbit-vault-wrap-v1".utf8), outputByteCount: 32)
        do {
            var raw = try AES.GCM.open(AES.GCM.SealedBox(combined: file.wrappedKey), using: wrapKey,
                                       authenticating: file.ephemeralPublicKey)
            defer { raw.resetBytes(in: 0..<raw.count) }
            return SymmetricKey(data: raw)
        } catch {
            throw file.passphraseSalt != nil ? VaultError.wrongPassphrase : VaultError.corrupted
        }
    }

    /// Adds the post-quantum layer to a v1 vault. Same master key and entries; only the wrap changes.
    /// Writes the new ML-KEM key first, so a crash leaves the v1 file intact and still openable.
    static func upgradeToV2(_ file: VaultFile, master: SymmetricKey, ecdh: SharedSecret, passphrase: String?) throws {
        let pq = try SecureEnclave.MLKEM768.PrivateKey(accessControl: try accessControl(biometryOnly: false))
        let upgraded = try wrapV2(master: master, ecdh: ecdh, ephPub: file.ephemeralPublicKey, pqPublic: pq.publicKey,
                                  passphrase: file.passphraseSalt == nil ? nil : passphrase, biometryOnly: false,
                                  payload: file.payload)
        try atomicWrite(pq.dataRepresentation, to: pqKeyURL)
        try save(upgraded)
    }

    private static func wrapV2(master: SymmetricKey, ecdh: SharedSecret, ephPub: Data, pqPublic: MLKEM768.PublicKey,
                               passphrase: String?, biometryOnly: Bool, payload: Data) throws -> VaultFile {
        let enc = try pqPublic.encapsulate()
        let salt = passphrase == nil ? nil : randomBytes(32)
        let wrapKey = deriveWrapKeyV2(ecdh: ecdh, pqShared: enc.sharedSecret, ephPub: ephPub,
                                      pqCiphertext: enc.encapsulated, passphrase: passphrase, salt: salt)
        let wrapped = try master.withUnsafeBytes { raw in
            try AES.GCM.seal(Data(raw), using: wrapKey, authenticating: wrapAAD(ephPub, enc.encapsulated)).combined!
        }
        return VaultFile(version: 2, ephemeralPublicKey: ephPub, wrappedKey: wrapped, passphraseSalt: salt,
                         payload: payload, pqCiphertext: enc.encapsulated, biometryOnly: biometryOnly)
    }

    private static func deriveWrapKeyV2(ecdh: SharedSecret, pqShared: SymmetricKey, ephPub: Data, pqCiphertext: Data,
                                        passphrase: String?, salt: Data?) -> SymmetricKey {
        var ikm = ecdh.withUnsafeBytes { Data($0) }
        pqShared.withUnsafeBytes { ikm.append(contentsOf: $0) }
        if let passphrase, let salt {
            pbkdf2(passphrase, salt: salt, rounds: v2Rounds, sha512: true).withUnsafeBytes { ikm.append(contentsOf: $0) }
        }
        defer { ikm.resetBytes(in: 0..<ikm.count) }
        return HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: ephPub + pqCiphertext,
                                      info: Data("orbit-vault-wrap-v2".utf8), outputByteCount: 32)
    }

    private static func wrapAAD(_ ephPub: Data, _ pqCiphertext: Data) -> Data {
        Data("orbit-v2".utf8) + ephPub + pqCiphertext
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
        guard recoveryPassphrase.count >= 16 else { throw VaultError.weakPassphrase }
        let idx = try index(key: key)
        // Re-seal plaintext under a passphrase-only key so it survives losing this Mac.
        struct Plain: Codable { var name: String; var note: String; var value: String }
        let plain = try idx.entries.map { Plain(name: $0.name, note: $0.note, value: try reveal($0, key: key)) }
        var json = try JSONEncoder().encode(plain)
        defer { json.resetBytes(in: 0..<json.count) }
        let salt = randomBytes(32)
        let bk = pbkdf2(recoveryPassphrase, salt: salt, rounds: v2Rounds, sha512: true)
        let sealed = try AES.GCM.seal(json, using: bk, authenticating: Data("orbit-backup-v2".utf8)).combined!
        let backup = VaultBackup(version: 2, salt: salt, iterations: v2Rounds, payload: sealed, prf: "sha512")
        try atomicWrite(try JSONEncoder().encode(backup), to: url)
    }

    static func importBackup(from url: URL, recoveryPassphrase: String, key: SymmetricKey) throws -> Int {
        let backup = try JSONDecoder().decode(VaultBackup.self, from: Data(contentsOf: url))
        // Refuse backups whose KDF was tampered down to something cheap.
        guard backup.iterations >= v1Rounds else { throw VaultError.corrupted }
        let v2 = backup.prf == "sha512"
        let bk = pbkdf2(recoveryPassphrase, salt: backup.salt, rounds: backup.iterations, sha512: v2)
        struct Plain: Codable { var name: String; var note: String; var value: String }
        let items: [Plain]
        do {
            var data = try AES.GCM.open(AES.GCM.SealedBox(combined: backup.payload), using: bk,
                                        authenticating: Data(v2 ? "orbit-backup-v2".utf8 : "orbit-backup-v1".utf8))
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
        for url in [fileURL, keyBlobURL, pqKeyURL] where FileManager.default.fileExists(atPath: url.path) {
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

    static func pbkdf2(_ passphrase: String, salt: Data, rounds: UInt32, sha512: Bool) -> SymmetricKey {
        var out = Data(count: 32)
        let pw = Array(passphrase.utf8)
        _ = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(sha512 ? kCCPRFHmacAlgSHA512 : kCCPRFHmacAlgSHA256), rounds,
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
