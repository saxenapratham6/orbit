import Foundation
import AppKit

/// The job application open in your browser right now, as the extension reported it.
/// The browser bridge writes it; the widget reads it to ask "Autofill this application?".
/// Only the page's address, company and title are kept here (no form contents), and the file is private to you.
struct JobPage: Codable, Equatable {
    var url: String
    var company: String
    var title: String
    var fields: Int
    /// "ready" (form found, not filled yet), "filled", or "gone" (tab closed or navigated away).
    var state: String
    var tabId: Int
    var frameId: Int
    /// The browser it's open in, so the widget can bring that browser forward.
    var browser: String?
    var time = Date()

    var host: String { URL(string: url)?.host?.lowercased() ?? "" }
}

/// The hand-off between the widget and the bridge: the page file, the "please autofill" request,
/// and the sites you asked Orbit not to prompt on.
enum JobPageLink {
    static var dir: URL { JobsStore.dir }
    static var pageURL: URL { dir.appendingPathComponent("jobpage.json") }
    static var requestURL: URL { dir.appendingPathComponent("autofill-request.json") }

    static func readPage() -> JobPage? {
        guard let d = try? Data(contentsOf: pageURL) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(JobPage.self, from: d)
    }

    static func writePage(_ p: JobPage) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(p) else { return }
        try? VaultCore.atomicWrite(d, to: pageURL)
    }

    struct Request: Codable { var tabId: Int; var frameId: Int; var url: String; var time: Date }

    static func requestAutofill(for p: JobPage) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(Request(tabId: p.tabId, frameId: p.frameId, url: p.url, time: Date())) else { return }
        try? VaultCore.atomicWrite(d, to: requestURL)
    }

    /// Takes a pending request (at most once, and only if it's recent).
    static func takeRequest() -> Request? {
        guard let d = try? Data(contentsOf: requestURL) else { return nil }
        try? FileManager.default.removeItem(at: requestURL)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        guard let r = try? dec.decode(Request.self, from: d), Date().timeIntervalSince(r.time) < 20 else { return nil }
        return r
    }

    // MARK: Sites not to prompt on

    private static let quietKey = "jobs.quietSites"
    static var quietSites: [String] {
        get { UserDefaults.standard.stringArray(forKey: quietKey) ?? [] }
        set { UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: quietKey) }
    }
    static func isQuiet(_ host: String) -> Bool {
        let h = host.lowercased()
        return quietSites.contains { h == $0 || h.hasSuffix("." + $0) }
    }
    /// Silences one site (the exact host you were on) or turns it back on.
    static func setQuiet(_ host: String, _ on: Bool) {
        let h = host.lowercased()
        guard !h.isEmpty else { return }
        if on { quietSites = quietSites + [h] } else { quietSites = quietSites.filter { $0 != h } }
    }

    /// The browser that launched this bridge process (Chrome, Brave, …).
    static func parentBrowser() -> String? {
        NSRunningApplication(processIdentifier: getppid())?.bundleIdentifier
    }
}
