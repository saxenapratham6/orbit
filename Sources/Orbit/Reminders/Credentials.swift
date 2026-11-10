import Foundation
import Security

/// Tokens the background sync needs without you present (Claude key, Gmail app password,
/// Canvas token). Stored in your login Keychain, readable only by Orbit's code signature,
/// this device only. Your personal vault secrets live in the Secure Enclave vault instead.
enum Credentials {
    enum Item: String, CaseIterable {
        case anthropicKey = "anthropic-api-key"
        case gmailAppPassword = "gmail-app-password"
        case canvasToken = "canvas-token"
        /// Random key that encrypts your job profile, saved answers and resume at rest.
        case jobsDataKey = "jobs-data-key"
    }

    private static let service = "com.orbit.integrations"

    static func get(_ item: Item) -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: item.rawValue, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func has(_ item: Item) -> Bool { !(get(item) ?? "").isEmpty }

    static func set(_ item: Item, _ value: String?) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: item.rawValue]
        SecItemDelete(q as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(value.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrLabel] = "Orbit – \(item.rawValue)"
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Non-secret settings.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var useCalendar: Bool { didSet { d.set(useCalendar, forKey: "src.calendar") } }
    @Published var useMessages: Bool { didSet { d.set(useMessages, forKey: "src.messages") } }
    @Published var useGmail: Bool { didSet { d.set(useGmail, forKey: "src.gmail") } }
    @Published var useCanvas: Bool { didSet { d.set(useCanvas, forKey: "src.canvas") } }
    @Published var useNotifications: Bool { didSet { d.set(useNotifications, forKey: "src.notifications") } }
    @Published var gmailAddress: String { didSet { d.set(gmailAddress, forKey: "gmail.address") } }
    @Published var canvasDomain: String { didSet { d.set(canvasDomain, forKey: "canvas.domain") } }
    @Published var provider: String { didSet { d.set(provider, forKey: "ai.provider") } }
    @Published var claudeModel: String { didSet { d.set(claudeModel, forKey: "ai.model") } }
    @Published var ollamaModel: String { didSet { d.set(ollamaModel, forKey: "ai.ollamaModel") } }
    @Published var listName: String { didSet { d.set(listName, forKey: "rem.list") } }
    /// EventKit identifier of the list to save into; empty means your default Reminders list.
    @Published var listId: String { didSet { d.set(listId, forKey: "rem.listId") } }
    @Published var intervalMinutes: Double { didSet { d.set(intervalMinutes, forKey: "rem.interval") } }
    @Published var autoSync: Bool { didSet { d.set(autoSync, forKey: "rem.auto") } }

    private init() {
        useCalendar = d.object(forKey: "src.calendar") as? Bool ?? true
        useMessages = d.object(forKey: "src.messages") as? Bool ?? true
        useGmail = d.object(forKey: "src.gmail") as? Bool ?? false
        useCanvas = d.object(forKey: "src.canvas") as? Bool ?? false
        useNotifications = d.object(forKey: "src.notifications") as? Bool ?? true
        gmailAddress = d.string(forKey: "gmail.address") ?? ""
        canvasDomain = d.string(forKey: "canvas.domain") ?? ""
        provider = d.string(forKey: "ai.provider") ?? "claude"
        claudeModel = d.string(forKey: "ai.model") ?? "claude-opus-5-5"
        ollamaModel = d.string(forKey: "ai.ollamaModel") ?? "llama3.2"
        listName = d.string(forKey: "rem.list") ?? "Orbit"
        listId = d.string(forKey: "rem.listId") ?? ""
        intervalMinutes = d.object(forKey: "rem.interval") as? Double ?? 30
        autoSync = d.object(forKey: "rem.auto") as? Bool ?? true
    }
}
