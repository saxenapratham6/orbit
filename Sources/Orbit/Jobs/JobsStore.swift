import Foundation
import CryptoKit
import OrbitAI

struct SavedAnswer: Codable, Identifiable, Hashable {
    var id = UUID()
    var question: String
    var answer: String
    var updated = Date()
}

struct JobApplication: Codable, Identifiable, Hashable {
    var id = UUID()
    var company: String
    var title: String
    var url: String
    var date = Date()
    var status = "Applied"
}

/// How an autofill went on one application page: what Orbit filled, and what it left for you.
struct FillStat: Codable, Identifiable, Hashable {
    var id = UUID()
    var url: String
    var company: String
    var title: String
    var date = Date()
    var total = 0
    var filled = 0
    var drafts = 0
    var asked = 0
    /// Answers you filled in yourself afterwards (Orbit learned them).
    var learned = 0
    var reports = 0

    var rate: Double { total > 0 ? Double(filled) / Double(total) : 0 }
}

struct JobsData: Codable {
    var profile = ResumeProfile()
    var answers: [SavedAnswer] = []
    var applications: [JobApplication] = []
    var resumeName = ""
    var resumeText = ""
    /// Free-form facts you've told Orbit ("US citizen, open to relocating, available June 2027").
    var notes = ""
    /// Longer written answers you've submitted before. Never reused verbatim; the AI adapts them.
    var essays: [SavedAnswer] = []
    /// One entry per application page Orbit filled (newest first).
    var fills: [FillStat] = []

    var hasProfile: Bool { !profile.firstName.isEmpty || !profile.email.isEmpty }

    init() {}

    // Decoded field by field so files written by older versions (without newer fields) still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decodeIfPresent(ResumeProfile.self, forKey: .profile) ?? ResumeProfile()
        answers = try c.decodeIfPresent([SavedAnswer].self, forKey: .answers) ?? []
        applications = try c.decodeIfPresent([JobApplication].self, forKey: .applications) ?? []
        resumeName = try c.decodeIfPresent(String.self, forKey: .resumeName) ?? ""
        resumeText = try c.decodeIfPresent(String.self, forKey: .resumeText) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        essays = try c.decodeIfPresent([SavedAnswer].self, forKey: .essays) ?? []
        fills = try c.decodeIfPresent([FillStat].self, forKey: .fills) ?? []
    }
}

/// Your job profile, saved answers, applications and resume file, encrypted at rest with
/// AES-256-GCM. The key is random and lives in your login Keychain (this Mac only), so the
/// browser bridge can fill forms without a Touch ID prompt per field. It is separate from the
/// vault: nothing here can open the vault, and the vault's keys are never used here.
///
/// The app and the browser bridge are separate processes, so every change is
/// read-modify-write under a file lock.
enum JobsStore {
    static var dir: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["ORBIT_JOBS_DIR"] { return URL(fileURLWithPath: test) }
        #endif
        return VaultCore.dir
    }
    static var fileURL: URL { dir.appendingPathComponent("jobs.bin") }
    static var resumeURL: URL { dir.appendingPathComponent("resume.bin") }
    private static var lockURL: URL { dir.appendingPathComponent(".jobs.lock") }
    private static let aad = Data("orbit-jobs-v1".utf8)

    private static func key() throws -> SymmetricKey {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ORBIT_JOBS_DIR"] != nil {
            return SymmetricKey(data: SHA256.hash(data: Data("orbit-jobs-test-key".utf8)))
        }
        #endif
        if let b64 = Credentials.get(.jobsDataKey), let d = Data(base64Encoded: b64), d.count == 32 {
            return SymmetricKey(data: d)
        }
        // Never silently replace a key while encrypted data exists: that would orphan it.
        guard !FileManager.default.fileExists(atPath: fileURL.path) else {
            throw JobsError("Can't read the job-profile key from your Keychain. Allow Orbit when macOS asks, then try again.")
        }
        let fresh = VaultCore.randomBytes(32)
        Credentials.set(.jobsDataKey, fresh.base64EncodedString())
        guard Credentials.get(.jobsDataKey) != nil else { throw JobsError("Couldn't save the job-profile key to your Keychain.") }
        return SymmetricKey(data: fresh)
    }

    static func load() throws -> JobsData {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return JobsData() }
        let sealed = try Data(contentsOf: fileURL)
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: try key(), authenticating: aad)
            return try JSONDecoder().decode(JobsData.self, from: plain)
        } catch let e as JobsError {
            throw e
        } catch {
            throw JobsError("Job profile failed its integrity check. It was modified or damaged.")
        }
    }

    @discardableResult
    static func mutate(_ change: (inout JobsData) -> Void) throws -> JobsData {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw JobsError("Couldn't lock the job profile.") }
        defer { flock(fd, LOCK_UN); close(fd) }
        flock(fd, LOCK_EX)
        var data = try load()
        change(&data)
        let sealed = try AES.GCM.seal(try JSONEncoder().encode(data), using: try key(), authenticating: aad).combined!
        try VaultCore.atomicWrite(sealed, to: fileURL)
        return data
    }

    static func saveResumeFile(_ bytes: Data) throws {
        let sealed = try AES.GCM.seal(bytes, using: try key(), authenticating: Data("orbit-resume-v1".utf8)).combined!
        try VaultCore.atomicWrite(sealed, to: resumeURL)
    }

    static func resumeFile() -> Data? {
        guard let sealed = try? Data(contentsOf: resumeURL), let k = try? key() else { return nil }
        return try? AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: k, authenticating: Data("orbit-resume-v1".utf8))
    }

    /// Remember an answer, replacing an earlier answer to the same question.
    static func remember(_ items: [(question: String, answer: String)], in data: inout JobsData) {
        for item in items {
            let n = FormMatcher.normalize(item.question)
            guard !n.isEmpty else { continue }
            if let i = data.answers.firstIndex(where: { FormMatcher.normalize($0.question) == n }) {
                data.answers[i].answer = item.answer
                data.answers[i].updated = Date()
            } else {
                data.answers.insert(SavedAnswer(question: item.question, answer: item.answer), at: 0)
            }
        }
    }

    /// Keep a longer written answer as material for future drafts (newest first, same question replaced).
    static func rememberEssays(_ items: [(question: String, answer: String)], in data: inout JobsData) {
        for item in items {
            let n = FormMatcher.normalize(item.question)
            data.essays.removeAll { FormMatcher.normalize($0.question) == n }
            data.essays.insert(SavedAnswer(question: item.question, answer: item.answer), at: 0)
        }
        data.essays = Array(data.essays.prefix(40))
    }

    /// Record (or update) how autofill went on a page. Same page = same entry.
    static func recordFill(_ s: FillStat, in data: inout JobsData) {
        if let i = data.fills.firstIndex(where: { $0.url == s.url }) {
            var cur = data.fills[i]
            cur.date = s.date; cur.total = max(cur.total, s.total)
            cur.filled = max(cur.filled, s.filled); cur.drafts = max(cur.drafts, s.drafts)
            cur.asked = s.asked; cur.learned = max(cur.learned, s.learned); cur.reports = max(cur.reports, s.reports)
            if !s.company.isEmpty { cur.company = s.company }
            if !s.title.isEmpty { cur.title = s.title }
            data.fills.remove(at: i)
            data.fills.insert(cur, at: 0)
        } else {
            data.fills.insert(s, at: 0)
        }
        data.fills = Array(data.fills.prefix(200))
    }

    static var reportsDir: URL { dir.appendingPathComponent("Miss Reports", isDirectory: true) }

    static func eraseAll() {
        try? FileManager.default.removeItem(at: reportsDir)
        for u in [fileURL, resumeURL] { try? FileManager.default.removeItem(at: u) }
        Credentials.set(.jobsDataKey, nil)
    }
}

struct JobsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
