import Foundation
import OrbitAI

/// Chrome/Brave launch this same binary as a "native messaging host" when the Orbit extension
/// connects (argv[1] is the extension's origin). It speaks length-prefixed JSON on stdin/stdout
/// and is the only way a web page's form ever touches your job profile. Only the Orbit
/// extension's ID is allowed to start it (see the host manifest), and it can only read the
/// jobs store: there is no message that reaches the vault.
enum NativeHost {
    static let hostName = "com.orbit.jobs"
    static let extensionID = "ifkbmioehjhfbjbkcipnfjijkagcfade"
    static var origin: String { "chrome-extension://\(extensionID)/" }

    // MARK: Install

    /// Tells each Chromium browser where the host lives. Rewritten on every launch so it follows the app.
    static func installManifests() {
        guard let exe = Bundle.main.executablePath else { return }
        let manifest: [String: Any] = [
            "name": hostName, "description": "Orbit job application autofill",
            "path": exe, "type": "stdio", "allowed_origins": [origin],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for browser in ["Google/Chrome", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Arc/User Data", "Chromium"] {
            let root = support.appendingPathComponent(browser)
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            let dir = root.appendingPathComponent("NativeMessagingHosts")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dir.appendingPathComponent("\(hostName).json"), options: .atomic)
        }
    }

    /// Copies the bundled extension somewhere you can drag into chrome://extensions.
    @discardableResult
    static func installExtensionFolder() -> URL? {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("extension"),
              FileManager.default.fileExists(atPath: src.path) else { return nil }
        let dest = VaultCore.dir.appendingPathComponent("Orbit Browser Extension", isDirectory: true)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: src, to: dest) } catch { return nil }
        return dest
    }

    /// Version of the extension folder the browser loads from. The extension compares this with the
    /// version it is actually running and reloads itself if the browser is still on an older copy.
    static let extensionVersionOnDisk: String? = {
        let manifest = VaultCore.dir.appendingPathComponent("Orbit Browser Extension/manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["version"] as? String
    }()

    // MARK: Run

    static func run(callerOrigin: String) -> Int32 {
        guard callerOrigin == origin else { return 1 }
        let input = FileHandle.standardInput
        while true {
            let header = input.readData(ofLength: 4)
            guard header.count == 4 else { return 0 }
            let length = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
            guard length > 0, length < 8_000_000 else { return 1 }
            var body = Data()
            while body.count < length {
                let chunk = input.readData(ofLength: length - body.count)
                if chunk.isEmpty { return 0 }
                body.append(chunk)
            }
            let msg = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            var reply: [String: Any]
            do { reply = try handle(msg) } catch { reply = ["error": error.localizedDescription] }
            if let id = msg["rid"] { reply["rid"] = id }
            if let v = extensionVersionOnDisk { reply["ext"] = v }
            send(reply)
        }
    }

    private static let outLock = NSLock()
    private static var listening = false

    private static func send(_ obj: [String: Any]) {
        outLock.lock(); defer { outLock.unlock() }
        var data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        // Chrome drops host messages over 1 MB.
        if data.count > 1_000_000 { data = Data(#"{"error":"Reply too large (is your resume file over ~700 KB?)."}"#.utf8) }
        var len = UInt32(data.count)
        FileHandle.standardOutput.write(Data(bytes: &len, count: 4))
        FileHandle.standardOutput.write(data)
    }

    // MARK: Messages

    static func handle(_ msg: [String: Any]) throws -> [String: Any] {
        switch msg["type"] as? String {
        case "status":
            let d = try JobsStore.load()
            return ["ok": true, "hasProfile": d.hasProfile, "name": d.profile.firstName,
                    "hasResume": !d.resumeName.isEmpty, "answers": d.answers.count]
        case "fill":
            return ["answers": try fill(msg)]
        case "page":
            return try page(msg)
        case "stats":
            let url = String((msg["url"] as? String ?? "").prefix(2000))
            guard url.hasPrefix("http") else { throw JobsError("Not a web page.") }
            let n = { (k: String) in max(0, min(msg[k] as? Int ?? 0, 2000)) }
            let stat = FillStat(url: url, company: String((msg["company"] as? String ?? "").prefix(120)),
                                title: String((msg["title"] as? String ?? "").prefix(200)),
                                total: n("total"), filled: n("filled"), drafts: n("drafts"), asked: n("asked"), learned: n("learned"), reports: n("reports"))
            try JobsStore.mutate { JobsStore.recordFill(stat, in: &$0) }
            return ["ok": true]
        case "report":
            return try saveReport(msg)
        case "quiet":
            JobPageLink.setQuiet(msg["site"] as? String ?? "", msg["on"] as? Bool ?? true)
            return ["ok": true]
        case "listen":
            // The extension keeps one connection open so the widget can say "autofill that page".
            startListening()
            return ["ok": true]
        case "save":
            return try save(msg["items"] as? [[String: Any]] ?? [])
        case "forget":
            return try forget(msg["items"] as? [[String: Any]] ?? [])
        case "match":
            // Search-as-you-type dropdowns only show their choices after typing; map your answer onto them.
            let value = msg["value"] as? String ?? ""
            let options = (msg["options"] as? [String] ?? []).prefix(300).map { String($0.prefix(200)) }
            let pick = (msg["multi"] as? Bool ?? false) ? FormMatcher.bestOptions(value, options: options) : FormMatcher.bestOption(value, options: options)
            return pick.map { ["option": $0] } ?? [:]
        case "applied":
            let job = msg["job"] as? [String: Any] ?? [:]
            let url = job["url"] as? String ?? ""
            try JobsStore.mutate { d in
                guard !url.isEmpty, !d.applications.contains(where: { $0.url == url }) else { return }
                d.applications.insert(JobApplication(company: String((job["company"] as? String ?? "").prefix(120)),
                                                     title: String((job["title"] as? String ?? "").prefix(200)), url: url), at: 0)
            }
            return ["ok": true]
        case "resume":
            let d = try JobsStore.load()
            guard let bytes = JobsStore.resumeFile(), !d.resumeName.isEmpty else { throw JobsError("No resume file saved in Orbit yet.") }
            return ["name": d.resumeName, "base64": bytes.base64EncodedString()]
        #if DEBUG
        case "_seed":   // tests only: load a profile without going through the UI
            let profile = try JSONDecoder().decode(ResumeProfile.self, from: JSONSerialization.data(withJSONObject: msg["profile"] ?? [:]))
            try JobsStore.mutate { $0.profile = profile; $0.resumeName = "resume.pdf" }
            try JobsStore.saveResumeFile(Data("%PDF-test".utf8))
            return ["ok": true]
        #endif
        default:
            throw JobsError("Unknown request.")
        }
    }

    /// The extension reports the application page you're on; the widget uses it to offer autofill.
    /// Replies whether the page itself should ask (you haven't silenced this site and have a profile).
    private static func page(_ msg: [String: Any]) throws -> [String: Any] {
        let url = String((msg["url"] as? String ?? "").prefix(2000))
        guard let host = URL(string: url)?.host, url.hasPrefix("http") else { throw JobsError("Not a web page.") }
        let tabId = msg["tabId"] as? Int ?? -1, frameId = msg["frameId"] as? Int ?? 0
        let state = ["ready", "filled", "gone"].contains(msg["state"] as? String ?? "") ? msg["state"] as! String : "ready"
        if state == "gone" {
            // Only clear it if it's still the page that went away.
            if let cur = JobPageLink.readPage(), cur.tabId == tabId, cur.url == url {
                var gone = cur; gone.state = "gone"; gone.time = Date(); JobPageLink.writePage(gone)
            }
            return ["ok": true]
        }
        let d = try JobsStore.load()
        JobPageLink.writePage(JobPage(url: url, company: String((msg["company"] as? String ?? "").prefix(120)),
                                      title: String((msg["title"] as? String ?? "").prefix(200)), fields: msg["fields"] as? Int ?? 0,
                                      state: state, tabId: tabId, frameId: frameId, browser: JobPageLink.parentBrowser()))
        return ["ok": true, "ask": d.hasProfile && !JobPageLink.isQuiet(host), "hasProfile": d.hasProfile]
    }

    /// "Report a miss": the form's layout (questions, field types, choices and page structure, with
    /// your answers stripped) saved as a file you can look at and share to get the miss fixed.
    private static func saveReport(_ msg: [String: Any]) throws -> [String: Any] {
        let url = msg["url"] as? String ?? ""
        guard let host = URL(string: url)?.host, url.hasPrefix("http") else { throw JobsError("Not a web page.") }
        var report = msg
        report.removeValue(forKey: "type"); report.removeValue(forKey: "rid")
        report["orbitVersion"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        report["savedAt"] = ISO8601DateFormatter().string(from: Date())
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        guard data.count < 3_000_000 else { throw JobsError("That page is too big to report.") }
        let dir = JobsStore.reportsDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safeHost = host.replacingOccurrences(of: "[^A-Za-z0-9.-]", with: "", options: .regularExpression)
        let file = dir.appendingPathComponent("\(safeHost) \(f.string(from: Date())).json")
        try VaultCore.atomicWrite(data, to: file)
        try JobsStore.mutate { d in
            if let i = d.fills.firstIndex(where: { $0.url == url }) { d.fills[i].reports += 1 }
        }
        return ["ok": true, "file": file.lastPathComponent]
    }

    private static func startListening() {
        guard !listening else { return }
        listening = true
        try? FileManager.default.removeItem(at: JobPageLink.requestURL) // never act on a stale request
        Thread.detachNewThread {
            while true {
                if let r = JobPageLink.takeRequest() {
                    send(["type": "autofill", "tabId": r.tabId, "frameId": r.frameId, "url": r.url])
                }
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
    }

    /// Remember answers from the page. Returns what was learned so the page can offer Undo.
    /// `corrected` items are edits you made yourself after Orbit filled the form; those may also
    /// correct a single profile field (a new phone number), which a plain "remember the page" never does.
    private static func save(_ items: [[String: Any]]) throws -> [String: Any] {
        var learned: [[String: Any]] = []
        try JobsStore.mutate { d in
            var short: [(question: String, answer: String)] = []
            var long: [(question: String, answer: String)] = []
            for i in items {
                guard let q = i["question"] as? String, let a = i["answer"] as? String else { continue }
                let type = i["type"] as? String ?? "text"
                guard FormMatcher.worthSaving(label: q, answer: a, type: type) else { continue }
                let item = (question: String(q.prefix(400)), answer: String(a.prefix(6000)).trimmingCharacters(in: .whitespacesAndNewlines))
                let section = i["section"] as? String
                // Entries of a repeated education/work block are resume data, not reusable answers.
                if section == "education" || section == "experience" { continue }
                if FormMatcher.profileValue(label: q, profile: d.profile) != nil || FormMatcher.profileKey(label: q) != nil {
                    // Profile basics live in the profile; only a deliberate correction changes them.
                    guard i["corrected"] as? Bool == true, type != "textarea", item.answer.count <= 300,
                          let key = FormMatcher.profileKey(label: q), let name = FormMatcher.keyName(key),
                          d.profile[keyPath: key] != item.answer else { continue }
                    learned.append(["kind": "profile", "key": name, "question": item.question, "previous": d.profile[keyPath: key]])
                    d.profile[keyPath: key] = item.answer
                    continue
                }
                // Long free-text is specific to one application: keep it as writing material, not as a reusable answer.
                if type == "textarea" || item.answer.count > 300 {
                    long.append(item)
                    learned.append(["kind": "essay", "question": item.question])
                } else {
                    let n = FormMatcher.normalize(item.question)
                    let prev = d.answers.first { FormMatcher.normalize($0.question) == n }
                    if prev?.answer == item.answer { continue }
                    short.append(item)
                    var l: [String: Any] = ["kind": "answer", "question": item.question]
                    if let prev { l["previous"] = prev.answer }
                    learned.append(l)
                }
            }
            JobsStore.remember(short, in: &d)
            JobsStore.rememberEssays(long, in: &d)
        }
        return ["ok": true, "saved": learned.count, "learned": learned]
    }

    /// Undo a save: restore the previous answer or profile value, or drop what was added.
    private static func forget(_ items: [[String: Any]]) throws -> [String: Any] {
        try JobsStore.mutate { d in
            for i in items {
                let q = FormMatcher.normalize(i["question"] as? String ?? "")
                let previous = i["previous"] as? String
                switch i["kind"] as? String {
                case "answer":
                    guard !q.isEmpty else { continue }
                    if let previous, let idx = d.answers.firstIndex(where: { FormMatcher.normalize($0.question) == q }) {
                        d.answers[idx].answer = previous
                    } else {
                        d.answers.removeAll { FormMatcher.normalize($0.question) == q }
                    }
                case "essay":
                    guard !q.isEmpty else { continue }
                    d.essays.removeAll { FormMatcher.normalize($0.question) == q }
                case "profile":
                    if let name = i["key"] as? String, let key = FormMatcher.profileKeyNames[name], let previous {
                        d.profile[keyPath: key] = previous
                    }
                default: continue
                }
            }
        }
        return ["ok": true]
    }

    private static func fill(_ msg: [String: Any]) throws -> [[String: Any]] {
        let data = try JobsStore.load()
        guard data.hasProfile else { throw JobsError("Import your resume in Orbit's Jobs tab first.") }
        let job = msg["job"] as? [String: Any] ?? [:]
        let fields = (msg["fields"] as? [[String: Any]] ?? []).prefix(200).compactMap { f -> FieldQuery? in
            guard let id = f["id"] as? String else { return nil }
            return FieldQuery(id: id, label: String((f["label"] as? String ?? "").prefix(500)), type: f["type"] as? String ?? "text",
                              options: (f["options"] as? [String] ?? []).prefix(300).map { String($0.prefix(200)) },
                              required: f["required"] as? Bool ?? false, maxLength: f["maxLength"] as? Int)
        }
        let places = Dictionary((msg["fields"] as? [[String: Any]] ?? []).compactMap { f -> (String, (String?, Int))? in
            guard let id = f["id"] as? String else { return nil }
            let sec = f["section"] as? String
            return (id, (sec == "education" || sec == "experience" ? sec : nil, f["index"] as? Int ?? 0))
        }, uniquingKeysWith: { a, _ in a })
        let placeholders = Dictionary((msg["fields"] as? [[String: Any]] ?? []).compactMap { f -> (String, String)? in
            guard let id = f["id"] as? String, let ph = f["placeholder"] as? String, !ph.isEmpty else { return nil }
            return (id, String(ph.prefix(200)))
        }, uniquingKeysWith: { a, _ in a })
        let saved = data.answers.map { (question: $0.question, answer: $0.answer) }
        var out: [[String: Any]] = []
        var forAI: [FieldQuery] = []

        func resolved(_ f: FieldQuery, _ value: String, _ source: String) -> Bool {
            if f.options.isEmpty {
                out.append(["id": f.id, "action": "fill", "value": value, "source": source])
                return true
            }
            // Your answer in the form's own wording ("Male" -> "Man"); several for "mark all that apply".
            let mapped = f.type == "checkbox" ? FormMatcher.bestOptions(value, options: f.options)
                                              : FormMatcher.bestOption(value, options: f.options)
            guard let opt = mapped else { return false }
            out.append(["id": f.id, "action": "fill", "value": opt, "source": source])
            return true
        }

        for f in fields {
            let n = FormMatcher.normalize(f.label)
            if f.type == "file" {
                let wantsResume = n.isEmpty || n.range(of: "resume|cv|curriculum", options: .regularExpression) != nil
                out.append(["id": f.id, "action": wantsResume && !data.resumeName.isEmpty ? "file" : "skip"])
                continue
            }
            if n.isEmpty { out.append(["id": f.id, "action": "skip"]); continue }
            var known: String?
            let place = places[f.id] ?? (nil, 0)
            if let v = FormMatcher.profileValue(label: f.label, profile: data.profile, section: place.0, index: place.1) {
                if resolved(f, v, "profile") { continue }
                known = v
            }
            // Inside a repeated education/work block the answer is that entry's, never a saved one-off or a guess
            // (a third "School" block when your resume lists two, or the end date of a job you still have).
            if place.0 != nil,
               f.label.range(of: #"(?i)school|university|degree|major|discipline|field of study|gpa|company|employer|title|month|year|date"#, options: .regularExpression) != nil {
                out.append(["id": f.id, "action": "skip"]); continue
            }
            if place.0 == nil, let v = FormMatcher.savedAnswer(label: f.label, saved: saved) {
                if resolved(f, v, "saved") { continue }
                known = known ?? v
            }
            // A lone checkbox ("I agree to…") is yours to tick.
            if f.type == "checkbox" && f.options.isEmpty { out.append(["id": f.id, "action": "skip"]); continue }
            // You've answered this, but no option matched by rule: let the AI pick the option that means the same.
            var q = f
            q.hint = known
            q.placeholder = placeholders[f.id]
            forAI.append(q)
        }

        // First step of a fill: answer from rules only and tell the page which fields still need the AI,
        // so everything Orbit already knows appears instantly.
        if msg["stage"] as? String == "rules" {
            for f in forAI { out.append(["id": f.id, "action": "pending"]) }
            return out
        }
        if !forAI.isEmpty {
            var answers: [FieldAnswer] = []
            var aiError: String?
            if let config = aiConfig() {
                let context = JobsAI.Context(profile: data.profile, resumeText: data.resumeText, notes: data.notes, saved: saved,
                                             essays: data.essays.map { (question: $0.question, answer: $0.answer) })
                let ctx = JobContext(url: job["url"] as? String ?? "", title: job["title"] as? String ?? "",
                                     company: job["company"] as? String ?? "", text: job["text"] as? String ?? "")
                let done = DispatchSemaphore(value: 0)
                let pending = forAI
                Task.detached {
                    do { answers = try await JobsAI.answer(fields: pending, context: context, job: ctx, config: config) }
                    catch { aiError = error.localizedDescription }
                    done.signal()
                }
                done.wait()
            } else {
                aiError = "No AI set up in Orbit Settings, so Orbit will ask you instead."
            }
            let byId = Dictionary(answers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for f in forAI {
                if let a = byId[f.id], a.action != "ask" {
                    out.append(["id": f.id, "action": a.action, "value": a.value, "draft": a.draft, "source": "ai"])
                } else {
                    var ask: [String: Any] = ["id": f.id, "action": "ask", "ask": byId[f.id]?.ask.isEmpty == false ? byId[f.id]!.ask : f.label]
                    if let aiError { ask["note"] = aiError }
                    out.append(ask)
                }
            }
        }
        return out
    }

    private static func aiConfig() -> AIConfig? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ORBIT_JOBS_DIR"] != nil { return nil }
        #endif
        let s = Settings.shared
        if s.provider == "ollama" { return AIConfig(provider: .ollama(model: s.ollamaModel)) }
        guard let key = Credentials.get(.anthropicKey), !key.isEmpty else { return nil }
        return AIConfig(provider: .claude(apiKey: key, model: s.claudeModel))
    }
}
