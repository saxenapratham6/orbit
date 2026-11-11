import AppKit
import PDFKit
import OrbitAI

@MainActor
final class JobsModel: ObservableObject {
    @Published private(set) var data = JobsData()
    @Published var busy: String?
    @Published var error: String?
    @Published var toast: String?
    private(set) var extensionFolder: URL?
    private var lastModified: Date?
    private var timer: Timer?
    /// The application open in your browser, as the extension last reported it.
    @Published private(set) var page: JobPage?
    @Published private(set) var quietSites: [String] = JobPageLink.quietSites
    private var dismissed: Set<String> = []
    private var pageModified: Date?
    private var pageTimer: Timer?

    init() {
        NativeHost.installManifests()
        extensionFolder = NativeHost.installExtensionFolder()
        reload()
        // The browser bridge is another process; pick up what it saved (answers, applications).
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let m = try? FileManager.default.attributesOfItem(atPath: JobsStore.fileURL.path)[.modificationDate] as? Date
                if m != self.lastModified { self.reload() }
            }
        }
        pageTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkPage() }
        }
    }

    // MARK: Job page in the browser

    /// An application waiting to be filled: open in the browser right now, recent, not filled,
    /// not one you dismissed, and not on a site you silenced.
    var prompt: JobPage? {
        guard let p = page, p.state == "ready", data.hasProfile, Date().timeIntervalSince(p.time) < 45 * 60,
              !dismissed.contains(p.url), !JobPageLink.isQuiet(p.host) else { return nil }
        return p
    }

    private func checkPage() {
        let m = try? FileManager.default.attributesOfItem(atPath: JobPageLink.pageURL.path)[.modificationDate] as? Date
        guard m != pageModified else { return }
        pageModified = m
        let p = JobPageLink.readPage()
        if p != page { page = p }
        quietSites = JobPageLink.quietSites   // the page can silence a site too
    }

    /// Ask the page to fill itself, and bring its browser tab to the front.
    func autofillPage() {
        guard let p = prompt ?? page else { return }
        JobPageLink.requestAutofill(for: p)
        dismissed.insert(p.url)
        objectWillChange.send()
        if let b = p.browser, let app = NSRunningApplication.runningApplications(withBundleIdentifier: b).first {
            app.activate()
        }
    }

    func dismissPage() {
        guard let p = page else { return }
        dismissed.insert(p.url)
        objectWillChange.send()
    }

    func silenceSite() {
        guard let p = page else { return }
        JobPageLink.setQuiet(p.host, true)
        quietSites = JobPageLink.quietSites
        dismissPage()
        toast = "Orbit won't offer autofill on \(p.host). Turn it back on in the Jobs tab."
    }

    func unsilence(_ host: String) {
        JobPageLink.setQuiet(host, false)
        quietSites = JobPageLink.quietSites
    }

    /// Miss reports saved from the browser ("Report a miss").
    @Published private(set) var reports: [URL] = []

    func reload() {
        reports = ((try? FileManager.default.contentsOfDirectory(at: JobsStore.reportsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        do {
            data = try JobsStore.load()
            lastModified = try? FileManager.default.attributesOfItem(atPath: JobsStore.fileURL.path)[.modificationDate] as? Date
        } catch { self.error = error.localizedDescription }
    }

    func update(_ change: @escaping (inout JobsData) -> Void) {
        do { data = try JobsStore.mutate(change); error = nil } catch { self.error = error.localizedDescription }
        lastModified = try? FileManager.default.attributesOfItem(atPath: JobsStore.fileURL.path)[.modificationDate] as? Date
    }

    // MARK: Resume

    func pickResume() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .plainText, .rtf, .init(filenameExtension: "docx")!, .init(filenameExtension: "doc")!]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importResume(url) }
    }

    func importResume(_ url: URL) async {
        error = nil
        guard let bytes = try? Data(contentsOf: url) else { error = "Couldn't read that file."; return }
        let text = Self.text(of: url)
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count > 80 else {
            error = "Couldn't find text in that file. If it's a scanned PDF, export a text-based one."
            return
        }
        let settings = Settings.shared
        let config: AIConfig
        if settings.provider == "ollama" {
            config = AIConfig(provider: .ollama(model: settings.ollamaModel))
        } else if let key = Credentials.get(.anthropicKey), !key.isEmpty {
            config = AIConfig(provider: .claude(apiKey: key, model: settings.claudeModel))
        } else {
            error = "Add your Anthropic API key in Settings first (or switch to Ollama). Orbit uses it to read your resume."
            return
        }
        busy = "Reading your resume…"
        defer { busy = nil }
        do {
            let profile = try await JobsAI.parseResume(text: text, config: config)
            try JobsStore.saveResumeFile(bytes)
            let name = url.lastPathComponent
            update { $0.profile = profile; $0.resumeName = name; $0.resumeText = text }
            toast = "Profile built from \(name)"
        } catch { self.error = error.localizedDescription }
    }

    private static func text(of url: URL) -> String {
        if url.pathExtension.lowercased() == "pdf" { return PDFDocument(url: url)?.string ?? "" }
        if let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string { return s }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    // MARK: Answers / applications

    func saveNotes(_ text: String) {
        let t = String(text.prefix(4000))
        update { $0.notes = t }
        toast = "Saved. Orbit will use this on every application."
    }

    func deleteEssay(_ e: SavedAnswer) { update { $0.essays.removeAll { $0.id == e.id } } }

    func saveAnswer(question: String, answer: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines), a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !a.isEmpty else { return }
        update { JobsStore.remember([(q, a)], in: &$0) }
    }

    func deleteAnswer(_ a: SavedAnswer) { update { $0.answers.removeAll { $0.id == a.id } } }
    func setStatus(_ app: JobApplication, _ status: String) {
        update { d in if let i = d.applications.firstIndex(where: { $0.id == app.id }) { d.applications[i].status = status } }
    }
    func deleteApplication(_ app: JobApplication) { update { $0.applications.removeAll { $0.id == app.id } } }

    /// How autofill went on an application you logged (matched by address).
    func fillStat(for app: JobApplication) -> FillStat? {
        let key = { (u: String) in u.split(separator: "?").first.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? u }
        let a = key(app.url)
        return data.fills.first { key($0.url) == a || key($0.url).hasPrefix(a) || a.hasPrefix(key($0.url)) }
    }

    func revealReports() {
        if let r = reports.first { NSWorkspace.shared.activateFileViewerSelecting([r]) }
        else { NSWorkspace.shared.open(JobsStore.reportsDir) }
    }

    func deleteReports() {
        try? FileManager.default.removeItem(at: JobsStore.reportsDir)
        reports = []
    }

    func eraseAll() {
        JobsStore.eraseAll()
        data = JobsData()
        toast = "Job profile erased"
    }

    // MARK: Browser

    static let browsers: [(name: String, bundle: String)] = [("Chrome", "com.google.Chrome"), ("Brave", "com.brave.Browser"),
                                                              ("Edge", "com.microsoft.edgemac"), ("Arc", "company.thebrowser.Browser")]

    var installedBrowsers: [(name: String, bundle: String)] {
        Self.browsers.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundle) != nil }
    }

    func revealExtension() {
        if extensionFolder == nil { extensionFolder = NativeHost.installExtensionFolder() }
        if let f = extensionFolder { NSWorkspace.shared.activateFileViewerSelecting([f]) }
    }

    func openExtensionsPage(bundle: String) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        // chrome:// URLs can't go through NSWorkspace.open(url); hand it to the browser as an argument.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", app.path, "chrome://extensions"]
        try? p.run()
    }
}
