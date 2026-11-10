import SwiftUI
import AppKit

struct RemindersView: View {
    @EnvironmentObject var engine: ReminderEngine
    @EnvironmentObject var settings: Settings
    @State private var quick = ""
    @State private var person = ""
    @State private var forSomeone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField(forSomeone ? "What did they ask you to remember?" : "Add a reminder… “dentist thu 3pm”", text: $quick)
                            .textFieldStyle(.plain).font(.system(size: 13))
                            .onSubmit(add)
                        Button(action: add) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 20)) }
                            .buttonStyle(.plain).foregroundStyle(Tab.reminders.tint).disabled(quick.isEmpty)
                    }
                    HStack {
                        Toggle("From someone", isOn: $forSomeone).toggleStyle(.checkbox).font(.caption)
                        if forSomeone { TextField("Name", text: $person).textFieldStyle(.roundedBorder).controlSize(.small) }
                    }
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("From your notifications").font(.system(size: 12, weight: .semibold))
                    Text(sourcesLine).font(.caption2).foregroundStyle(Color.dim).lineLimit(1)
                }
                Spacer()
                Button { Task { await engine.sync() } } label: {
                    if engine.syncing { ProgressView().controlSize(.small) } else { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                }
                .buttonStyle(.bordered).controlSize(.small).disabled(engine.syncing)
            }

            destination
            if let s = engine.status { Text(s).font(.caption).foregroundStyle(Color.dim) }
            if !accessProblems.isEmpty { accessCard }
            ForEach(engine.problems.filter { !$0.contains("Full Disk Access") }, id: \.self) { p in
                Label(p, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.yellow)
            }

            MaybeScroll(engine.recent.count > 5) {
                VStack(spacing: 6) {
                    if engine.recent.isEmpty {
                        Text("Reminders Orbit creates show up here and in \(engine.target.map { "your “\($0.title)” list" } ?? "Reminders").")
                            .font(.caption).foregroundStyle(Color.dim).multilineTextAlignment(.center).padding(.top, 20)
                    }
                    ForEach(engine.recent) { r in
                        HStack(spacing: 10) {
                            Button { engine.complete(r) } label: { Image(systemName: "circle") }.buttonStyle(.plain)
                                .foregroundStyle(Tab.reminders.tint).help("Mark done")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                Text([r.due.map { $0.formatted(date: .abbreviated, time: .shortened) }, r.source].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(Color.dim)
                            }
                            Spacer()
                            Button { engine.undo(r) } label: { Image(systemName: "trash") }.buttonStyle(.plain)
                                .foregroundStyle(Color.dim).help("Remove from Reminders")
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.09)))
                    }
                }
            }
            if let last = engine.lastSync {
                Text("Last checked \(last.formatted(.relative(presentation: .named)))").font(.caption2).foregroundStyle(Color.dim)
            }
        }
        .padding(14)
        .reportsFitHeight(engine.recent.count <= 5)
    }

    /// Where reminders land, so it's obvious which list to look at on the Mac and the phone.
    @ViewBuilder private var destination: some View {
        HStack(spacing: 6) {
            if let t = engine.target {
                Image(systemName: t.account == "iCloud" ? "icloud" : "externaldrive").foregroundStyle(Tab.reminders.tint)
                Text("Saving to **\(t.title)** · \(t.account)\(t.account == "iCloud" ? " · on your iPhone too" : "")")
                    .font(.caption2).foregroundStyle(Color.dim).lineLimit(1)
            } else {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow)
                Text("No access to Reminders yet").font(.caption2).foregroundStyle(.yellow)
                Button("Allow") { Task { await engine.requestAccessAndRefresh() } }.font(.caption2)
            }
            Spacer()
            Button("Open Reminders") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app")) }
                .buttonStyle(.plain).font(.caption2.weight(.semibold)).foregroundStyle(Tab.reminders.tint)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
    }

    /// Sources blocked by macOS until Orbit has Full Disk Access ("Messages", "Notifications").
    private var accessProblems: [String] {
        engine.problems.filter { $0.contains("Full Disk Access") }.compactMap { $0.split(separator: ":").first.map(String.init) }.sorted()
    }

    private var accessCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield").foregroundStyle(Tab.reminders.tint)
                Text("Allow Orbit to read \(accessProblems.joined(separator: " and "))")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            Text("macOS keeps these private until you turn on Full Disk Access for Orbit. Open the setting, switch Orbit on (or drag Orbit in from Finder if it isn't listed), then press Sync. Everything else keeps working without it.")
                .font(.system(size: 11)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) } label: {
                    Label("Open the setting", systemImage: "gearshape")
                }.buttonStyle(ChipButtonStyle(tint: Tab.reminders.tint))
                Button { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) } label: {
                    Label("Show Orbit in Finder", systemImage: "folder")
                }.buttonStyle(ChipButtonStyle())
                Button("Don't use these") {
                    if accessProblems.contains("Messages") { settings.useMessages = false }
                    if accessProblems.contains("Notifications") { settings.useNotifications = false }
                    engine.problems.removeAll { $0.contains("Full Disk Access") }
                }.buttonStyle(ChipButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Tab.reminders.tint.opacity(0.12))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tab.reminders.tint.opacity(0.3))))
    }

    private var sourcesLine: String {
        var s: [String] = []
        if settings.useGmail { s.append("Gmail") }
        if settings.useMessages { s.append("Messages") }
        if settings.useCalendar { s.append("Calendar") }
        if settings.useCanvas { s.append("Canvas") }
        if settings.useNotifications { s.append("Notifications") }
        return s.isEmpty ? "No sources on. Turn some on in Settings." : s.joined(separator: " · ")
    }

    private func add() {
        let text = quick, who = forSomeone ? person : ""
        quick = ""
        Task { await engine.quickAdd(text, from: who) }
    }
}
