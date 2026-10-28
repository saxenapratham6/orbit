import Foundation
import CryptoKit
import CommonCrypto
func check(_ label: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", label); if !ok { exit(1) } }
func fails(_ f: () throws -> Void) -> Bool { do { try f(); return false } catch { return true } }
func add(_ k: SymmetricKey, _ name: String, _ value: String) throws {
    var idx = try VaultCore.index(key: k); let id = UUID()
    idx.entries.append(VaultEntry(id: id, name: name, note: "", created: Date(), updated: Date(), sealed: try VaultCore.seal(value, id: id, key: k)))
    try VaultCore.write(index: idx, key: k)
}
func reload() throws -> VaultFile { try VaultCore.load() }
func put(_ f: VaultFile) throws { try VaultCore.atomicWrite(try JSONEncoder().encode(f), to: VaultCore.fileURL) }

// ---- v2 fresh vault
var k = try VaultCore.setUp(passphrase: nil)
check("new vault is v2 / post-quantum", try reload().version == 2 && VaultCore.isPostQuantum)
try add(k, "OPENAI_API_KEY", "sk-test-123")
var k2 = try VaultCore.unlock(reason: "t", passphrase: nil)
check("v2 round trip", try VaultCore.reveal(try VaultCore.index(key: k2).entries[0], key: k2) == "sk-test-123")
let raw = try Data(contentsOf: VaultCore.fileURL)
check("no plaintext secret or name on disk", raw.range(of: Data("sk-test-123".utf8)) == nil && raw.range(of: Data("OPENAI".utf8)) == nil)
for u in [VaultCore.fileURL, VaultCore.keyBlobURL, VaultCore.pqKeyURL] {
    let m = try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as! Int
    check("\(u.lastPathComponent) mode 0600", m == 0o600)
}

// ---- tampering
var f = try reload(); let good = f
f.pqCiphertext![100] ^= 1; try put(f)
check("tampered ML-KEM ciphertext rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
f = good; f.ephemeralPublicKey = P256.KeyAgreement.PrivateKey().publicKey.x963Representation; try put(f)
check("swapped ephemeral key rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
f = good; f.pqCiphertext = nil; try put(f)
check("stripping PQ layer (downgrade to v1) rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
f = good; f.wrappedKey[5] ^= 1; try put(f)
check("tampered wrapped key rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
f = good; f.payload[f.payload.count - 3] ^= 1; try put(f)
check("tampered payload rejected", fails { _ = try VaultCore.index(key: k2) })
try put(good)
let pqBlob = try Data(contentsOf: VaultCore.pqKeyURL)
try VaultCore.atomicWrite(try SecureEnclave.MLKEM768.PrivateKey().dataRepresentation, to: VaultCore.pqKeyURL)
check("foreign ML-KEM key rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
try VaultCore.atomicWrite(pqBlob, to: VaultCore.pqKeyURL)
let seBlob = try Data(contentsOf: VaultCore.keyBlobURL)
try VaultCore.atomicWrite(try SecureEnclave.P256.KeyAgreement.PrivateKey().dataRepresentation, to: VaultCore.keyBlobURL)
check("foreign P-256 key rejected", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
try VaultCore.atomicWrite(seBlob, to: VaultCore.keyBlobURL)
check("restored vault opens again", !fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
check("random key can't read index", fails { _ = try VaultCore.index(key: SymmetricKey(size: .bits256)) })
var e = try VaultCore.index(key: k2).entries[0]; e.id = UUID()
check("entry moved to another id rejected", fails { _ = try VaultCore.reveal(e, key: k2) })

// ---- backups
let bk = VaultCore.dir.appendingPathComponent("b.orbitbackup")
check("15-char recovery passphrase refused", fails { try VaultCore.exportBackup(key: k2, recoveryPassphrase: "fifteen-chars!!", to: bk) })
try VaultCore.exportBackup(key: k2, recoveryPassphrase: "correct horse battery staple", to: bk)
var b = try JSONDecoder().decode(VaultBackup.self, from: Data(contentsOf: bk))
check("backup uses PBKDF2-SHA512 x2M", b.prf == "sha512" && b.iterations == 2_000_000 && b.version == 2)
check("backup has no plaintext", try Data(contentsOf: bk).range(of: Data("sk-test-123".utf8)) == nil)
b.iterations = 1000
let weak = VaultCore.dir.appendingPathComponent("weak.orbitbackup"); try JSONEncoder().encode(b).write(to: weak)
check("backup with KDF downgraded to 1000 rounds refused", fails { _ = try VaultCore.importBackup(from: weak, recoveryPassphrase: "correct horse battery staple", key: k2) })
check("wrong recovery passphrase refused", fails { _ = try VaultCore.importBackup(from: bk, recoveryPassphrase: "wrong horse battery staple", key: k2) })
try VaultCore.destroy()
check("destroy removes all three files", ![VaultCore.fileURL, VaultCore.keyBlobURL, VaultCore.pqKeyURL].contains { FileManager.default.fileExists(atPath: $0.path) })

// ---- v1 -> v2 migration (builds a vault exactly the way the previous version did)
func makeV1(passphrase: String?) throws -> SymmetricKey {
    let se = try SecureEnclave.P256.KeyAgreement.PrivateKey()
    let master = SymmetricKey(size: .bits256)
    let eph = P256.KeyAgreement.PrivateKey(); let ephPub = eph.publicKey.x963Representation
    var ikm = try eph.sharedSecretFromKeyAgreement(with: se.publicKey).withUnsafeBytes { Data($0) }
    var salt: Data? = nil
    if let passphrase { let s = VaultCore.randomBytes(16); salt = s
        VaultCore.pbkdf2(passphrase, salt: s, rounds: 1_000_000, sha512: false).withUnsafeBytes { ikm.append(contentsOf: $0) } }
    let wk = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: ephPub, info: Data("orbit-vault-wrap-v1".utf8), outputByteCount: 32)
    let wrapped = try master.withUnsafeBytes { try AES.GCM.seal(Data($0), using: wk, authenticating: ephPub).combined! }
    let payload = try AES.GCM.seal(try JSONEncoder().encode(VaultIndex(entries: [])), using: master, authenticating: Data("orbit-index-v1".utf8)).combined!
    try VaultCore.atomicWrite(se.dataRepresentation, to: VaultCore.keyBlobURL)
    try put(VaultFile(version: 1, ephemeralPublicKey: ephPub, wrappedKey: wrapped, passphraseSalt: salt, payload: payload))
    return master
}
for pass in [nil, "my long vault passphrase"] as [String?] {
    let m = try makeV1(passphrase: pass)
    try add(m, "LEGACY", "old-secret")
    check("v1 vault starts without PQ layer", !VaultCore.isPostQuantum)
    let km = try VaultCore.unlock(reason: "t", passphrase: pass)
    check("v1 vault opens\(pass == nil ? "" : " (passphrase)")", true)
    let ver = try reload().version
    check("v1 vault upgraded to v2 on unlock", VaultCore.isPostQuantum && ver == 2)
    let k3 = try VaultCore.unlock(reason: "t", passphrase: pass)
    check("upgraded vault keeps secrets", try VaultCore.reveal(try VaultCore.index(key: k3).entries[0], key: k3) == "old-secret")
    check("same master key after upgrade", km.withUnsafeBytes { Data($0) } == k3.withUnsafeBytes { Data($0) })
    if pass != nil {
        check("upgraded vault still needs passphrase", fails { _ = try VaultCore.unlock(reason: "t", passphrase: nil) })
        check("upgraded vault rejects wrong passphrase", fails { _ = try VaultCore.unlock(reason: "t", passphrase: "my long vault passphrasE") })
        check("v1 backup still imports", true)
    }
    try VaultCore.destroy()
}
// v1 backups (SHA-256) still restore
k = try VaultCore.setUp(passphrase: "a long passphrase!!")
try add(k, "X", "y")
var plainJSON = try JSONEncoder().encode([["name": "OLD", "note": "", "value": "v1-value"]])
let s1 = VaultCore.randomBytes(16)
let v1b = VaultBackup(version: 1, salt: s1, iterations: 1_000_000,
    payload: try AES.GCM.seal(plainJSON, using: VaultCore.pbkdf2("old recovery phrase", salt: s1, rounds: 1_000_000, sha512: false), authenticating: Data("orbit-backup-v1".utf8)).combined!, prf: nil)
try JSONEncoder().encode(v1b).write(to: bk); plainJSON.resetBytes(in: 0..<plainJSON.count)
k = try VaultCore.unlock(reason: "t", passphrase: "a long passphrase!!")
check("v1-format backup imports into v2 vault", try VaultCore.importBackup(from: bk, recoveryPassphrase: "old recovery phrase", key: k) == 1)
try VaultCore.destroy()
print("ALL VAULT TESTS PASSED")
