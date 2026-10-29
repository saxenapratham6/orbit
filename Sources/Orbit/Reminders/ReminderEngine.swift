import Foundation
import EventKit
import OrbitAI

struct CreatedReminder: Codable, Identifiable, Hashable {
    var id: String          // EKReminder calendarItemIdentifier
    var title: String
    var due: Date?
    var source: String
    var created: Date
}

private struct EngineState: Codable {
    var lastSync: Date?
    var seen: [String] = []
    var created: [CreatedReminder] = []
}

struct ReminderList: Identifiable, Hashable {
    let id: String
    let title: String
    let account: String
}

@MainActor
final class ReminderEngine: ObservableObject {
    /// Every writable list across your accounts, and the one new reminders go to.
    @Published private(set) var lists: [ReminderList] = []
    @Published private(set) var target: ReminderList?
    @Published private(set) var accessGranted = false
    @Published private(set) var syncing = false
    @Published private(set) var recent: [CreatedReminder] = []
    @Published private(set) var lastSync: Date?
    @Published var problems: [String] = []
    @Published var status: String?

    private let store = EKEventStore()
    private var state = EngineState()
    private var timer: Timer?
    private let settings = Settings.shared
    private let stateURL = VaultCore.dir.appendingPathComponent("reminders-state.json")

    init() {
        if let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(EngineState.self, from: d) { state = s }
        recent = state.created
        lastSync = state.lastSync
        reschedule()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshLists() }
        }
        Task { await requestAccessAndRefresh() }
    }

    func requestAccessAndRefresh() async {
        accessGranted = (try? await store.requestFullAccessToReminders()) ?? false
        refreshLists()
    }

    func refreshLists() {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            lists = []; target = nil; accessGranted = false
            return
        }
        accessGranted = true
        lists = store.calendars(for: .reminder)
            .filter(\.allowsContentModifications)
            .map { ReminderList(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title) }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
        target = (try? list()).map { ReminderList(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title) }
    }

    func reschedule() {
        timer?.invalidate()
        guard settings.autoSync else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(5, settings.intervalMinutes) * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.sync() }
        }
    }

    var nextUp: CreatedReminder? {
        recent.filter { ($0.due ?? .distantFuture) > Date() }.min { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    // MARK: Sync

    func sync() async {
        guard !syncing else { return }
        syncing = true
        problems = []
        status = "Checking sources…"
        defer { syncing = false }

        do {
            guard try await store.requestFullAccessToReminders() else {
                problems = ["Reminders access denied. Allow Orbit in System Settings › Privacy › Reminders."]
                status = nil
                return
            }
        } catch {
            problems = [error.localizedDescription]
            return
        }

        // Always look back at least a day: `seen` dedupes, and a failed source still gets a second chance.
        let dayAgo = Date().addingTimeInterval(-86400)
        let since = state.lastSync.map { min($0.addingTimeInterval(-15 * 60), dayAgo) } ?? dayAgo.addingTimeInterval(-86400)
        let seen = Set(state.seen)
        var items: [InboxItem] = []
        var direct: [DirectReminder] = []

        if settings.useCalendar {
            do { items += try await CalendarSource.fetch(store: store) } catch { problems.append(error.localizedDescription) }
        }
        let s = settings
        await withTaskGroup(of: Result<[InboxItem], Error>.self) { group in
            if s.useMessages { group.addTask { Result { try MessagesSource.fetch(since: since) } } }
            if s.useNotifications { group.addTask { Result { try NotificationCenterSource.fetch(since: since) } } }
            if s.useGmail {
                let addr = s.gmailAddress, pass = Credentials.get(.gmailAppPassword) ?? ""
                group.addTask {
                    guard !addr.isEmpty, !pass.isEmpty else {
                        return .failure(SourceError(source: "Gmail", message: "add your address and app password in Settings."))
                    }
                    return Result { try GmailSource.fetch(address: addr, appPassword: pass, since: since) }
                }
            }
            for await r in group {
                switch r {
                case .success(let v): items += v
                case .failure(let e): problems.append(e.localizedDescription)
                }
            }
        }
        if settings.useCanvas {
            if let token = Credentials.get(.canvasToken), !token.isEmpty {
                do { direct += try await CanvasSource.fetch(domain: settings.canvasDomain, token: token) }
                catch { problems.append(error.localizedDescription) }
            } else {
                problems.append("Canvas: add your access token in Settings.")
            }
        }

        items = items.filter { !seen.contains($0.id) }
        direct = direct.filter { !seen.contains($0.key) }
        var newSeen = items.map(\.id) + direct.map(\.key)

        let existing = await openReminderTitles()
        var created: [CreatedReminder] = []

        for d in direct where !isDuplicate(d.title, existing) {
            if let r = try? add(title: d.title, due: d.due, allDay: false, notes: d.notes, priority: d.priority) {
                created.append(CreatedReminder(id: r, title: d.title, due: d.due, source: "Canvas", created: Date()))
            }
        }

        if !items.isEmpty {
            status = "Reading \(items.count) new items…"
            let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for batch in stride(from: 0, to: items.count, by: 60).map({ Array(items[$0..<min($0 + 60, items.count)]) }) {
                do {
                    let proposed = try await AIExtractor.extract(items: batch, existing: existing + created.map(\.title), config: aiConfig())
                    for p in proposed where !isDuplicate(p.title, existing + created.map(\.title)) {
                        let due = AIExtractor.parseDue(p.due)
                        let src = p.source_ids.compactMap { byId[$0]?.source }.first ?? "AI"
                        let prio = ["high": 1, "medium": 5, "low": 9][p.priority] ?? 0
                        if let id = try? add(title: p.title, due: due, allDay: p.all_day, notes: p.notes + "\nvia \(src)", priority: prio) {
                            created.append(CreatedReminder(id: id, title: p.title, due: due, source: src, created: Date()))
                        }
                    }
                } catch {
                    problems.append(error.localizedDescription)
                    // Don't mark this batch as seen, so it's retried next time.
                    newSeen.removeAll { id in batch.contains { $0.id == id } }
                }
            }
        }

        state.seen = Array((state.seen + newSeen).suffix(8000))
        state.lastSync = Date()
        state.created = Array((created + state.created).prefix(60))
        save()
        recent = state.created
        lastSync = state.lastSync
        status = created.isEmpty ? "Nothing new to remind you about." : "Added \(created.count) reminder\(created.count == 1 ? "" : "s")."
    }

    /// Quick add: free text from you ("dentist thursday 3pm") or something someone told you.
    func quickAdd(_ text: String, from person: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        syncing = true
        defer { syncing = false }
        do {
            guard try await store.requestFullAccessToReminders() else { problems = ["Reminders access denied."]; return }
        } catch { problems = [error.localizedDescription]; return }

        let item = InboxItem(id: "manual:\(UUID().uuidString)", source: person.isEmpty ? "You" : "Added by \(person)",
                             from: person.isEmpty ? "me" : person, title: "", body: t, date: Date(), explicitRequest: true)
        var proposed: [ProposedReminder] = []
        do {
            proposed = try await AIExtractor.extract(items: [item], existing: [], config: aiConfig())
        } catch {
            // No AI available: still save it, just without a parsed date.
            problems = [error.localizedDescription + " Saved without a date."]
        }
        if proposed.isEmpty {
            proposed = [ProposedReminder(title: String(t.prefix(80)), due: "", all_day: false, priority: "none", notes: "", source_ids: [])]
        }
        for p in proposed {
            let due = AIExtractor.parseDue(p.due)
            let notes = [p.notes, person.isEmpty ? nil : "From \(person)"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            if let id = try? add(title: p.title, due: due, allDay: p.all_day, notes: notes, priority: ["high": 1, "medium": 5, "low": 9][p.priority] ?? 0) {
                state.created.insert(CreatedReminder(id: id, title: p.title, due: due, source: item.source, created: Date()), at: 0)
            }
        }
        save()
        recent = state.created
        status = "Added “\(proposed.first?.title ?? t)”"
    }

    func undo(_ r: CreatedReminder) {
        if let item = store.calendarItem(withIdentifier: r.id) as? EKReminder {
            try? store.remove(item, commit: true)
        }
        state.created.removeAll { $0.id == r.id }
        save()
        recent = state.created
    }

    func complete(_ r: CreatedReminder) {
        if let item = store.calendarItem(withIdentifier: r.id) as? EKReminder {
            item.isCompleted = true
            try? store.save(item, commit: true)
        }
        state.created.removeAll { $0.id == r.id }
        save()
        recent = state.created
    }

    /// The only thing the AI module is ever given: provider, model and (for Claude) the API key.
    private func aiConfig() -> AIConfig {
        settings.provider == "ollama"
            ? AIConfig(provider: .ollama(model: settings.ollamaModel))
            : AIConfig(provider: .claude(apiKey: Credentials.get(.anthropicKey) ?? "", model: settings.claudeModel))
    }

    // MARK: EventKit

    /// The list you picked in Settings; otherwise your default Reminders list (the one Siri and your
    /// iPhone use), so reminders show up where you already look and sync through iCloud.
    private func list() throws -> EKCalendar {
        if !settings.listId.isEmpty, let c = store.calendar(withIdentifier: settings.listId), c.allowsContentModifications {
            return c
        }
        if let c = store.defaultCalendarForNewReminders() { return c }
        // No default list at all (fresh account): make one, preferring iCloud so it reaches your phone.
        let cal = EKCalendar(for: .reminder, eventStore: store)
        cal.title = "Orbit"
        cal.source = store.sources.first { $0.sourceType == .calDAV && $0.title == "iCloud" }
            ?? store.sources.first { $0.sourceType == .calDAV } ?? store.sources.first { $0.sourceType == .local }
        try store.saveCalendar(cal, commit: true)
        return cal
    }

    private func add(title: String, due: Date?, allDay: Bool, notes: String, priority: Int) throws -> String {
        let r = EKReminder(eventStore: store)
        r.title = title
        r.notes = notes.isEmpty ? nil : notes
        r.priority = priority
        r.calendar = try list()
        if let due {
            let comps: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            r.dueDateComponents = Calendar.current.dateComponents(comps, from: due)
            if !allDay { r.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        try store.save(r, commit: true)
        return r.calendarItemIdentifier
    }

    private func openReminderTitles() async -> [String] {
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: pred) { rs in
                cont.resume(returning: (rs ?? []).compactMap(\.title))
            }
        }
    }

    private func isDuplicate(_ title: String, _ existing: [String]) -> Bool {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let t = norm(title)
        return existing.contains { norm($0) == t }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(state) { try? VaultCore.atomicWrite(d, to: stateURL) }
    }
}
