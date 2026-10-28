import AppKit
import CryptoKit
import Carbon

@MainActor
final class VaultModel: ObservableObject {
    enum State { case notSetUp, locked, unlocked }

    @Published private(set) var state: State = VaultCore.isSetUp ? .locked : .notSetUp
    @Published private(set) var entries: [VaultEntry] = []
    @Published var error: String?
    @Published var busy = false
    @Published var toast: String?

    /// Held only in "quick" mode. In strict mode every copy/reveal goes back to the Secure Enclave.
    private var key: SymmetricKey?
    private var passphrase: String?
    private var lastActivity = Date()
    private var timer: Timer?
    private var secureInputOn = false

    var strictMode: Bool {
        get { UserDefaults.standard.object(forKey: "vault.strict") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "vault.strict"); if newValue { key = nil }; objectWillChange.send() }
    }
    var autoLockSeconds: Double {
        get { UserDefaults.standard.object(forKey: "vault.autolock") as? Double ?? 120 }
        set { UserDefaults.standard.set(newValue, forKey: "vault.autolock"); objectWillChange.send() }
    }
    var needsPassphrase: Bool { VaultCore.usesPassphrase }

    init() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.lock() }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.lock() } }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .unlocked else { return }
                if Date().timeIntervalSince(self.lastActivity) > self.autoLockSeconds { self.lock() }
            }
        }
    }

    func touch() { lastActivity = Date() }

    // MARK: Lifecycle

    func setUp(passphrase: String?, biometryOnly: Bool = false) {
        run("Create vault") {
            let k = try VaultCore.setUp(passphrase: passphrase, biometryOnly: biometryOnly)
            return (k, try VaultCore.index(key: k))
        } done: { [self] (k: SymmetricKey, idx: VaultIndex) in
            self.passphrase = strictMode ? passphrase : nil
            unlocked(key: k, index: idx)
        }
    }

    func unlock(passphrase: String?) {
        let reason = "unlock your Orbit vault"
        run(reason) {
            let k = try VaultCore.unlock(reason: reason, passphrase: passphrase)
            return (k, try VaultCore.index(key: k))
        } done: { [self] (k: SymmetricKey, idx: VaultIndex) in
            // Strict mode re-prompts per secret, so the passphrase must stay for this session only.
            self.passphrase = passphrase
            unlocked(key: k, index: idx)
        }
    }

    private func unlocked(key k: SymmetricKey, index: VaultIndex) {
        key = strictMode ? nil : k
        entries = index.entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        state = .unlocked
        error = nil
        touch()
    }

    func lock() {
        guard state == .unlocked else { return }
        key = nil
        passphrase = nil
        entries = []
        state = VaultCore.isSetUp ? .locked : .notSetUp
        setSecureInput(false)
    }

    /// While the vault is on screen, block keyloggers that use event taps.
    func setSecureInput(_ on: Bool) {
        guard on != secureInputOn else { return }
        secureInputOn = on
        if on { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }

    // MARK: Entries

    func copy(_ entry: VaultEntry) {
        withKey("copy “\(entry.name)”") { k in try VaultCore.reveal(entry, key: k) } done: { [self] value in
            SecureClipboard.copy(value)
            toast = "Copied \(entry.name) · clears in 30s"
        }
    }

    func reveal(_ entry: VaultEntry, _ handler: @escaping (String) -> Void) {
        withKey("reveal “\(entry.name)”") { k in try VaultCore.reveal(entry, key: k) } done: { handler($0) }
    }

    func add(name rawName: String, value: String, note: String) {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        guard VaultCore.validName(name) else { error = VaultError.invalidName.localizedDescription; return }
        guard !value.isEmpty else { error = "Secret is empty."; return }
        withKey("save “\(name)”") { k -> VaultIndex in
            var idx = try VaultCore.index(key: k)
            if idx.entries.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                throw VaultError.duplicate(name)
            }
            let id = UUID()
            idx.entries.append(VaultEntry(id: id, name: name, note: note, created: Date(), updated: Date(),
                                          sealed: try VaultCore.seal(value, id: id, key: k)))
            try VaultCore.write(index: idx, key: k)
            return idx
        } done: { [self] idx in
            entries = idx.entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            toast = "Saved \(name)"
        }
    }

    func delete(_ entry: VaultEntry) {
        withKey("delete “\(entry.name)”") { k -> VaultIndex in
            var idx = try VaultCore.index(key: k)
            idx.entries.removeAll { $0.id == entry.id }
            try VaultCore.write(index: idx, key: k)
            return idx
        } done: { [self] idx in
            entries = idx.entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    func exportBackup(to url: URL, recovery: String) {
        withKey("export an encrypted backup") { k in try VaultCore.exportBackup(key: k, recoveryPassphrase: recovery, to: url) }
            done: { [self] _ in toast = "Backup saved" }
    }

    func importBackup(from url: URL, recovery: String) {
        withKey("import a backup") { k -> (Int, VaultIndex) in
            let n = try VaultCore.importBackup(from: url, recoveryPassphrase: recovery, key: k)
            return (n, try VaultCore.index(key: k))
        } done: { [self] (n, idx) in
            entries = idx.entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            toast = "Imported \(n) keys"
        }
    }

    func destroy() {
        do { try VaultCore.destroy() } catch { self.error = error.localizedDescription }
        lock()
        state = .notSetUp
    }

    // MARK: Plumbing

    private func withKey<T>(_ reason: String, _ work: @escaping (SymmetricKey) throws -> T, done: @escaping (T) -> Void) {
        touch()
        if let k = key {
            do { done(try work(k)) } catch { self.error = error.localizedDescription }
            return
        }
        let pass = passphrase
        run(reason) { try work(try VaultCore.unlock(reason: reason, passphrase: pass)) } done: { done($0) }
    }

    private func run<T>(_ label: String, _ work: @escaping () throws -> T, done: @escaping (T) -> Void) {
        busy = true
        error = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { try work() }
            await MainActor.run {
                self.busy = false
                switch result {
                case .success(let v): done(v)
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }
}

enum SecureClipboard {
    /// Copies with the nspasteboard.org "concealed"/"transient" markers so clipboard managers skip it,
    /// keeps it off Universal Clipboard, and wipes it after `seconds` if nothing else was copied.
    static func copy(_ value: String, clearAfter seconds: TimeInterval = 30) {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        item.setString("", forType: .init("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let stamp = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if pb.changeCount == stamp { pb.clearContents() }
        }
    }
}
