import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var vault: VaultModel
    @EnvironmentObject var engine: ReminderEngine
    @State private var anthropicKey = ""
    @State private var gmailPass = ""
    @State private var canvasToken = ""
    @State private var recovery = ""
    @State private var confirmDestroy = false
    @State private var saved = Set<Credentials.Item>()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                section("AI") {
                    Picker("", selection: $settings.provider) {
                        Text("Claude").tag("claude")
                        Text("Ollama (local, private)").tag("ollama")
                    }.pickerStyle(.segmented).labelsHidden()
                    if settings.provider == "claude" {
                        secret("Anthropic API key", $anthropicKey, .anthropicKey)
                        TextField("Model", text: $settings.claudeModel).textFieldStyle(OrbitFieldStyle())
                    } else {
                        TextField("Ollama model (e.g. llama3.2)", text: $settings.ollamaModel).textFieldStyle(OrbitFieldStyle())
                    }
                }

                section("Reminder sources") {
                    Toggle("Calendar", isOn: $settings.useCalendar)
                    Toggle("iMessage / SMS", isOn: $settings.useMessages)
                    Toggle("Other app notifications (Slack, WhatsApp…)", isOn: $settings.useNotifications)
                    if settings.useMessages || settings.useNotifications {
                        Button("Grant Full Disk Access…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }.font(.caption)
                    }
                    Toggle("Gmail", isOn: $settings.useGmail)
                    if settings.useGmail {
                        TextField("you@gmail.com", text: $settings.gmailAddress).textFieldStyle(OrbitFieldStyle())
                        secret("Google app password", $gmailPass, .gmailAppPassword)
                        Link("Create an app password", destination: URL(string: "https://myaccount.google.com/apppasswords")!).font(.caption)
                    }
                    Toggle("Canvas", isOn: $settings.useCanvas)
                    if settings.useCanvas {
                        TextField("canvas.yourschool.edu", text: $settings.canvasDomain).textFieldStyle(OrbitFieldStyle())
                        secret("Canvas access token", $canvasToken, .canvasToken)
                        Text("Canvas › Account › Settings › New Access Token").font(.caption2).foregroundStyle(Color.dim)
                    }
                }

                section("Reminders") {
                    if engine.accessGranted {
                        Picker("Save to", selection: $settings.listId) {
                            Text("Default list\(defaultListLabel)").tag("")
                            ForEach(engine.lists) { l in Text("\(l.title) · \(l.account)").tag(l.id) }
                        }
                        .onChange(of: settings.listId) { engine.refreshLists() }
                        if let t = engine.target, t.account != "iCloud" {
                            Text("“\(t.title)” is in \(t.account), so it won't appear on your iPhone. Pick an iCloud list for that.")
                                .font(.caption2).foregroundStyle(.yellow)
                        }
                    } else {
                        Button("Allow access to Reminders…") { Task { await engine.requestAccessAndRefresh() } }
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                        }.font(.caption)
                    }
                    Toggle("Check automatically", isOn: $settings.autoSync).onChange(of: settings.autoSync) { engine.reschedule() }
                    HStack {
                        Text("Every")
                        Picker("", selection: $settings.intervalMinutes) {
                            ForEach([10.0, 15, 30, 60, 120], id: \.self) { Text("\(Int($0)) min").tag($0) }
                        }.labelsHidden().frame(width: 100).onChange(of: settings.intervalMinutes) { engine.reschedule() }
                    }
                    Text("Anyone can add to your list: texts or emails to you starting with “remind:” or “#remind” always become reminders. You can also share the list from the Reminders app.")
                        .font(.caption2).foregroundStyle(Color.dim)
                }

                section("Vault") {
                    Toggle("Touch ID for every copy/reveal", isOn: .init(get: { vault.strictMode }, set: { vault.strictMode = $0 }))
                    HStack {
                        Text("Auto-lock after")
                        Picker("", selection: .init(get: { vault.autoLockSeconds }, set: { vault.autoLockSeconds = $0 })) {
                            ForEach([30.0, 60, 120, 300, 900], id: \.self) { Text($0 < 60 ? "\(Int($0))s" : "\(Int($0 / 60)) min").tag($0) }
                        }.labelsHidden().frame(width: 90)
                    }
                    if vault.state != .notSetUp {
                        Text("Backups are encrypted with a recovery passphrase so you can restore on a new Mac. Without one, losing this Mac means losing the vault.")
                            .font(.caption2).foregroundStyle(Color.dim)
                        SecureField("Recovery passphrase (16+ characters)", text: $recovery).textFieldStyle(OrbitFieldStyle())
                        HStack {
                            Button("Export backup…") { exportBackup() }.disabled(recovery.count < 16)
                            Button("Import…") { importBackup() }.disabled(recovery.count < 16)
                        }.font(.caption)
                        Button("Destroy vault…", role: .destructive) { confirmDestroy = true }.font(.caption)
                    }
                }

                section("CLI") {
                    Text("Use keys from Terminal (Touch ID each time):").font(.caption)
                    Text("sudo ln -sf /Applications/Orbit.app/Contents/MacOS/Orbit /usr/local/bin/orbit\norbit get OPENAI_API_KEY\nexport OPENAI_API_KEY=$(orbit get OPENAI_API_KEY)")
                        .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                }

                Button("Quit Orbit") { NSApp.terminate(nil) }.font(.caption)
            }
            .padding(14)
            .reportsFitHeight()
        }
        .confirmationDialog("Destroy the vault? Every key in it is gone for good unless you exported a backup.", isPresented: $confirmDestroy) {
            Button("Destroy", role: .destructive) { vault.destroy() }
        }
    }

    private var defaultListLabel: String {
        guard settings.listId.isEmpty, let t = engine.target else { return "" }
        return " (\(t.title) · \(t.account))"
    }

    private static let icons = ["AI": "sparkles", "Reminder sources": "tray.and.arrow.down", "Reminders": "checklist",
                                "Vault": "lock.shield", "CLI": "terminal"]
    private static let tints = ["AI": Tab.jobs.tint, "Reminder sources": Tab.files.tint, "Reminders": Tab.reminders.tint,
                                "Vault": Tab.vault.tint, "CLI": Color(white: 0.8)]

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: title, icon: Self.icons[title] ?? "gearshape", tint: Self.tints[title] ?? Color(white: 0.8))
                content()
            }
            .font(.system(size: 12))
        }
    }

    private func secret(_ label: String, _ binding: Binding<String>, _ item: Credentials.Item) -> some View {
        HStack {
            SecureField(Credentials.has(item) ? "\(label) (saved)" : label, text: binding).textFieldStyle(OrbitFieldStyle())
            Button(saved.contains(item) ? "Saved" : "Save") {
                Credentials.set(item, binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines))
                binding.wrappedValue = ""
                saved.insert(item)
            }.disabled(binding.wrappedValue.isEmpty)
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Orbit Vault Backup.orbitbackup"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vault.exportBackup(to: url, recovery: recovery)
        recovery = ""
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        vault.importBackup(from: url, recovery: recovery)
        recovery = ""
    }
}
