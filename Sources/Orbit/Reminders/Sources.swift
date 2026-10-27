import Foundation
import EventKit
import SQLite3

/// One thing that arrived somewhere and might need a reminder.
struct InboxItem: Codable, Hashable {
    var id: String
    var source: String
    var from: String
    var title: String
    var body: String
    var date: Date
    /// Someone explicitly asked for a reminder ("remind:", "#remind", "remind me"). Always gets one.
    var explicitRequest: Bool
}

/// A reminder we can create without asking the AI (Canvas assignments carry exact due dates).
struct DirectReminder {
    var key: String
    var title: String
    var due: Date?
    var notes: String
    var priority: Int
}

struct SourceError: LocalizedError {
    let source: String, message: String
    var errorDescription: String? { "\(source): \(message)" }
}

enum ExplicitTrigger {
    static func matches(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("remind:") || t.hasPrefix("#remind") || t.hasPrefix("remind me") || t.hasPrefix("[remind]")
            || t.hasPrefix("reminder:")
    }
}

// MARK: Calendar

enum CalendarSource {
    static func fetch(store: EKEventStore, days: Int = 7) async throws -> [InboxItem] {
        guard try await store.requestFullAccessToEvents() else {
            throw SourceError(source: "Calendar", message: "access denied. Allow Orbit in System Settings › Privacy › Calendars.")
        }
        let start = Date(), end = Calendar.current.date(byAdding: .day, value: days, to: start)!
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, h:mm a"
        return events.prefix(80).map { e in
            InboxItem(id: "cal:\(e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString):\(Int(e.startDate.timeIntervalSince1970))",
                      source: "Calendar", from: e.calendar.title, title: e.title ?? "(untitled)",
                      body: [e.isAllDay ? "All day \(f.string(from: e.startDate))" : "Starts \(f.string(from: e.startDate))",
                             e.location.map { "Location: \($0)" }, e.notes.map { String($0.prefix(500)) }]
                          .compactMap { $0 }.joined(separator: "\n"),
                      date: e.startDate, explicitRequest: false)
        }
    }
}

// MARK: iMessage / SMS (needs Full Disk Access)

enum MessagesSource {
    static func fetch(since: Date) throws -> [InboxItem] {
        let path = NSHomeDirectory() + "/Library/Messages/chat.db"
        let rows = try SQLiteReader.query(path, source: "Messages", sql: """
            SELECT m.ROWID, m.text, m.attributedBody, m.date, m.is_from_me, COALESCE(h.id, '')
            FROM message m LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE m.date > ? AND m.item_type = 0
            ORDER BY m.date DESC LIMIT 300
            """, bind: Int64((since.timeIntervalSinceReferenceDate) * 1_000_000_000))
        return rows.compactMap { r in
            var text = r[1] as? String ?? ""
            if text.isEmpty, let blob = r[2] as? Data { text = decodeAttributedBody(blob) ?? "" }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let fromMe = (r[4] as? Int64 ?? 0) == 1
            let date = Date(timeIntervalSinceReferenceDate: Double(r[3] as? Int64 ?? 0) / 1_000_000_000)
            // Your own messages only count when they're notes-to-self like "remind me…".
            if fromMe && !ExplicitTrigger.matches(text) && !text.lowercased().contains("remind me") { return nil }
            return InboxItem(id: "msg:\(r[0] as? Int64 ?? 0)", source: "Messages",
                             from: fromMe ? "me" : (r[5] as? String ?? "unknown"), title: "",
                             body: String(text.prefix(800)), date: date,
                             explicitRequest: ExplicitTrigger.matches(text) || text.lowercased().contains("remind me"))
        }
    }

    /// Newer macOS stores message text in an NSKeyedArchiver/typedstream blob.
    static func decodeAttributedBody(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let r = bytes.firstRange(of: Array("NSString".utf8)) else { return nil }
        var i = r.upperBound + 5
        guard i < bytes.count else { return nil }
        var len = Int(bytes[i]); i += 1
        if len == 0x81, i + 1 < bytes.count { len = Int(bytes[i]) | Int(bytes[i + 1]) << 8; i += 2 }
        else if len == 0x82, i + 3 < bytes.count {
            len = Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24; i += 4
        }
        guard len > 0, i + len <= bytes.count else { return nil }
        return String(bytes: bytes[i..<i + len], encoding: .utf8)
    }
}

// MARK: macOS Notification Center (Slack, WhatsApp, Teams… anything that posts banners). Needs Full Disk Access.

enum NotificationCenterSource {
    static func fetch(since: Date) throws -> [InboxItem] {
        let candidates = [
            NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/db2/db",
            NSHomeDirectory() + "/Library/Group Containers/group.com.apple.UserNotifications/db2/db",
        ]
        guard let path = candidates.first(where: { FileManager.default.isReadableFile(atPath: $0) }) ?? candidates.first else { return [] }
        let rows = try SQLiteReader.query(path, source: "Notifications", sql: """
            SELECT r.rec_id, COALESCE(a.identifier, ''), r.data, r.delivered_date
            FROM record r LEFT JOIN app a ON r.app_id = a.app_id
            WHERE r.delivered_date > ? ORDER BY r.delivered_date DESC LIMIT 300
            """, bind: since.timeIntervalSinceReferenceDate)
        // Sources we already read directly, plus noise.
        let skip = ["com.apple.MobileSMS", "com.apple.iCal", "com.apple.reminders", "com.google.Chrome",
                    "com.apple.ScreenTimeAgent", "com.apple.controlcenter"]
        return rows.compactMap { r in
            let app = r[1] as? String ?? ""
            guard !skip.contains(app), let blob = r[2] as? Data,
                  let plist = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
                  let req = plist["req"] as? [String: Any] else { return nil }
            let title = [req["titl"], req["subt"]].compactMap { $0 as? String }.joined(separator: " — ")
            let body = req["body"] as? String ?? ""
            guard !(title + body).isEmpty else { return nil }
            let delivered = (r[3] as? Double) ?? Double(r[3] as? Int64 ?? 0)
            return InboxItem(id: "nc:\(r[0] as? Int64 ?? 0)", source: "Notification", from: app.components(separatedBy: ".").last ?? app,
                             title: title, body: String(body.prefix(600)), date: Date(timeIntervalSinceReferenceDate: delivered),
                             explicitRequest: ExplicitTrigger.matches(body) || ExplicitTrigger.matches(title))
        }
    }
}

enum SQLiteReader {
    static func query(_ path: String, source: String, sql: String, bind: Any) throws -> [[Any?]] {
        var db: OpaquePointer?
        // immutable=1: read without taking locks or touching the WAL owner's state.
        let uri = "file:\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SourceError(source: source, message: "can't open its database. Give Orbit Full Disk Access in System Settings › Privacy & Security.")
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            if msg.contains("authorization") || msg.contains("unable to open") || msg.contains("not a database") {
                throw SourceError(source: source, message: "blocked. Give Orbit Full Disk Access in System Settings › Privacy & Security.")
            }
            throw SourceError(source: source, message: msg)
        }
        defer { sqlite3_finalize(stmt) }
        if let i = bind as? Int64 { sqlite3_bind_int64(stmt, 1, i) } else if let d = bind as? Double { sqlite3_bind_double(stmt, 1, d) }
        var rows: [[Any?]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [Any?] = []
            for c in 0..<sqlite3_column_count(stmt) {
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(stmt, c))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(stmt, c)))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, c))
                    row.append(n > 0 ? Data(bytes: sqlite3_column_blob(stmt, c), count: n) : Data())
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }
}

// MARK: Gmail over IMAP (app password). Uses BODY.PEEK so nothing gets marked as read.

enum GmailSource {
    static func fetch(address: String, appPassword: String, since: Date, limit: Int = 40) throws -> [InboxItem] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd-MMM-yyyy"
        let search = try imap(address, appPassword, "UID SEARCH SINCE \(f.string(from: since)) X-GM-RAW \"-category:promotions -category:social\"")
        let uids = search.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("* SEARCH") }?
            .split(separator: " ").dropFirst(2).compactMap { Int($0) } ?? []
        guard !uids.isEmpty else { return [] }
        let pick = uids.suffix(limit)
        let raw = try imap(address, appPassword,
                           "UID FETCH \(pick.map(String.init).joined(separator: ",")) (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)] BODY.PEEK[TEXT]<0.1800>)")
        return parse(raw)
    }

    private static func parse(_ raw: String) -> [InboxItem] {
        let chunks = raw.components(separatedBy: "\r\n* ").map { $0.hasPrefix("* ") ? String($0.dropFirst(2)) : $0 }
        return chunks.compactMap { chunk in
            guard chunk.contains("FETCH"),
                  let uidRange = chunk.range(of: #"UID (\d+)"#, options: .regularExpression) else { return nil }
            let uid = chunk[uidRange].split(separator: " ")[1]
            func header(_ name: String) -> String {
                guard let r = chunk.range(of: "(?im)^\(name): (.*)$", options: .regularExpression) else { return "" }
                return decodeMIMEWords(String(chunk[r].dropFirst(name.count + 2)).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            var body = ""
            if let r = chunk.range(of: "BODY[TEXT]<0>") {
                body = String(chunk[r.upperBound...]).replacingOccurrences(of: #"\{\d+\}\r\n"#, with: "", options: .regularExpression)
                body = cleanBody(body)
            }
            let subject = header("Subject")
            return InboxItem(id: "gmail:\(uid)", source: "Gmail", from: header("From"), title: subject,
                             body: String(body.prefix(1200)), date: Date(),
                             explicitRequest: ExplicitTrigger.matches(subject))
        }
    }

    private static func cleanBody(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "=\r\n", with: "")
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"=([0-9A-F]{2})"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n\s*\n+"#, with: "\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// =?UTF-8?B?...?= / =?UTF-8?Q?...?= subject decoding.
    private static func decodeMIMEWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        var out = s
        let re = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#)
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            let enc = String(s[Range(m.range(at: 2), in: s)!]).uppercased()
            let text = String(s[Range(m.range(at: 3), in: s)!])
            var decoded: String?
            if enc == "B", let d = Data(base64Encoded: text) { decoded = String(data: d, encoding: .utf8) }
            if enc == "Q" {
                decoded = text.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "=", with: "%").removingPercentEncoding
            }
            if let decoded, let r = Range(m.range, in: out) { out.replaceSubrange(r, with: decoded) }
        }
        return out
    }

    /// curl reads the credentials from stdin (-K -) so the password never appears in `ps`.
    private static func imap(_ user: String, _ pass: String, _ command: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-sS", "--max-time", "40", "--ssl-reqd", "-K", "-", "-X", command, "imaps://imap.gmail.com:993/INBOX"]
        let input = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = input
        p.standardOutput = out
        p.standardError = err
        try p.run()
        func q(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        input.fileHandleForWriting.write(Data("user = \"\(q(user)):\(q(pass))\"\n".utf8))
        try input.fileHandleForWriting.close()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SourceError(source: "Gmail", message: msg.contains("Login denied") || msg.contains("67")
                              ? "login failed. Use a Google app password (myaccount.google.com/apppasswords), not your normal password."
                              : msg)
        }
        return String(decoding: o, as: UTF8.self)
    }
}

// MARK: Canvas LMS

enum CanvasSource {
    static func fetch(domain: String, token: String) async throws -> [DirectReminder] {
        var host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        host = host.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        host = host.split(separator: "/").first.map(String.init) ?? host
        guard !host.isEmpty, host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil else {
            throw SourceError(source: "Canvas", message: "set your school's Canvas domain (e.g. canvas.myschool.edu).")
        }
        var out: [String: DirectReminder] = [:]
        let iso = ISO8601DateFormatter()

        // Upcoming assignments + events
        for path in ["/api/v1/users/self/upcoming_events?per_page=50", "/api/v1/users/self/todo?per_page=50",
                     "/api/v1/users/self/missing_submissions?per_page=50&include[]=course"] {
            let items = try await get(host, path, token)
            for obj in items {
                let a = (obj["assignment"] as? [String: Any]) ?? obj
                guard let id = a["id"] else { continue }
                let name = (a["name"] as? String) ?? (a["title"] as? String) ?? "Canvas item"
                let course = (obj["context_name"] as? String) ?? ((obj["course"] as? [String: Any])?["name"] as? String) ?? ""
                let dueString = (a["due_at"] as? String) ?? (a["start_at"] as? String)
                let due = dueString.flatMap { iso.date(from: $0) }
                let missing = path.contains("missing")
                let key = "canvas:\(id)"
                out[key] = DirectReminder(
                    key: key,
                    title: (missing ? "Overdue: " : "") + name + (course.isEmpty ? "" : " (\(course))"),
                    due: due,
                    notes: [a["html_url"] as? String, "From Canvas"].compactMap { $0 }.joined(separator: "\n"),
                    priority: missing ? 1 : 5)
            }
        }
        return Array(out.values)
    }

    private static func get(_ host: String, _ path: String, _ token: String) async throws -> [[String: Any]] {
        var req = URLRequest(url: URL(string: "https://\(host)\(path)")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw SourceError(source: "Canvas", message: code == 401 ? "token rejected. Make a new one in Canvas › Account › Settings." : "HTTP \(code)")
        }
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }
}
