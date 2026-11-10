import SwiftUI
import AppKit

struct VaultView: View {
    @EnvironmentObject var vault: VaultModel
    @State private var passphrase = ""
    @State private var usePassphrase = false
    @State private var biometryOnly = false
    @State private var search = ""
    @State private var adding = false
    @State private var newName = ""
    @State private var newValue = ""
    @State private var newNote = ""
    @State private var revealed: [UUID: String] = [:]
    @State private var confirmDelete: VaultEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch vault.state {
            case .notSetUp: setup
            case .locked: locked
            case .unlocked: unlocked
            }
            if let e = vault.error { Text(e).font(.caption).foregroundStyle(.red) }
            if let t = vault.toast {
                Text(t).font(.caption).foregroundStyle(Tab.vault.tint)
                    .task(id: t) { try? await Task.sleep(for: .seconds(3)); vault.toast = nil }
            }
        }
        .padding(14)
        .reportsFitHeight(vault.state != .unlocked || filtered.count <= 5)
        .onHover { _ in vault.touch() }
        .onChange(of: vault.state) { _, s in if s != .unlocked { revealed = [:]; adding = false; newValue = "" } }
    }

    private var setup: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Create your vault", systemImage: "lock.shield").font(.headline).foregroundStyle(Tab.vault.tint)
                Text("Keys are encrypted with AES-256, under a key protected by two Secure Enclave keys: classical P-256 and post-quantum ML-KEM-768. Every unlock needs you, and the vault file is useless on any other Mac.")
                    .font(.caption).foregroundStyle(Color.dim)
                Toggle("Touch ID only (no Mac-password fallback)", isOn: $biometryOnly).font(.caption)
                Toggle("Also require a passphrase (second factor)", isOn: $usePassphrase).font(.caption)
                if usePassphrase {
                    SecureField("Passphrase, 12+ characters", text: $passphrase).textFieldStyle(OrbitFieldStyle())
                }
                Button("Create Vault") {
                    vault.setUp(passphrase: usePassphrase ? passphrase : nil, biometryOnly: biometryOnly)
                    passphrase = ""
                }
                .buttonStyle(ChipButtonStyle(tint: Tab.vault.tint))
                .disabled(vault.busy || (usePassphrase && passphrase.count < 12))
            }
        }
    }

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(Tab.vault.tint).padding(.top, 30)
            Text("Vault locked").font(.headline)
            if vault.needsPassphrase {
                SecureField("Passphrase", text: $passphrase).textFieldStyle(OrbitFieldStyle()).frame(width: 220)
                    .onSubmit(unlock)
            }
            Button(action: unlock) {
                Label(vault.busy ? "Waiting for Touch ID…" : "Unlock with Touch ID", systemImage: "touchid")
            }
            .buttonStyle(ChipButtonStyle(tint: Tab.vault.tint)).disabled(vault.busy)
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
    }

    private func unlock() {
        vault.unlock(passphrase: passphrase.isEmpty ? nil : passphrase)
        passphrase = ""
    }

    private var filtered: [VaultEntry] {
        search.isEmpty ? vault.entries : vault.entries.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.note.localizedCaseInsensitiveContains(search)
        }
    }

    private var unlocked: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                TextField("Find a key", text: $search).textFieldStyle(.plain)
                    .onSubmit { if let first = filtered.first { vault.copy(first) } }
                Button { adding.toggle() } label: { Image(systemName: adding ? "xmark" : "plus") }.buttonStyle(.plain)
                Button { vault.lock() } label: { Image(systemName: "lock") }.buttonStyle(.plain).help("Lock now")
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.10)))

            if adding {
                Card {
                    VStack(spacing: 8) {
                        TextField("Name (e.g. OPENAI_API_KEY)", text: $newName).textFieldStyle(OrbitFieldStyle())
                        SecureField("Secret", text: $newValue).textFieldStyle(OrbitFieldStyle())
                        TextField("Note (optional)", text: $newNote).textFieldStyle(OrbitFieldStyle())
                        HStack {
                            Button("Paste secret") {
                                newValue = NSPasteboard.general.string(forType: .string) ?? ""
                                NSPasteboard.general.clearContents()
                            }.font(.caption)
                            Spacer()
                            Button("Save") {
                                vault.add(name: newName, value: newValue, note: newNote)
                                newName = ""; newValue = ""; newNote = ""; adding = false
                            }
                            .buttonStyle(ChipButtonStyle(tint: Tab.vault.tint)).disabled(newName.isEmpty || newValue.isEmpty)
                        }
                    }
                }
            }

            MaybeScroll(filtered.count > 5) {
                VStack(spacing: 6) {
                    if filtered.isEmpty {
                        Text(vault.entries.isEmpty ? "No keys yet. Tap + to add one." : "No match.")
                            .font(.caption).foregroundStyle(Color.dim).padding(.top, 20)
                    }
                    ForEach(filtered) { e in row(e) }
                }
            }
            Text("Enter copies the top match · clipboard clears in 30s · Terminal: orbit get NAME")
                .font(.caption2).foregroundStyle(Color.dim)
        }
        .confirmationDialog("Delete \(confirmDelete?.name ?? "")?", isPresented: .init(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let e = confirmDelete { vault.delete(e) }; confirmDelete = nil }
        }
    }

    private func row(_ e: VaultEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill").foregroundStyle(Tab.vault.tint).font(.system(size: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1)
                if let v = revealed[e.id] {
                    Text(v).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                } else if !e.note.isEmpty {
                    Text(e.note).font(.caption2).foregroundStyle(Color.dim).lineLimit(1)
                }
            }
            Spacer()
            Button {
                if revealed[e.id] != nil { revealed[e.id] = nil } else {
                    vault.reveal(e) { v in
                        revealed[e.id] = v
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { revealed[e.id] = nil }
                    }
                }
            } label: { Image(systemName: revealed[e.id] == nil ? "eye" : "eye.slash") }.buttonStyle(.plain)
            Button { vault.copy(e) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain)
            Menu {
                Button("Delete…", role: .destructive) { confirmDelete = e }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.09)))
    }
}
