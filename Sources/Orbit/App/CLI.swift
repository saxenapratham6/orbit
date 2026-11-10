import Foundation

/// `orbit get NAME` prints one secret (Touch ID each time); `orbit list` prints names.
/// Passphrase-protected vaults read the passphrase from the terminal with echo off.
enum CLI {
    static func run(_ args: [String]) -> Int32 {
        guard let cmd = args.first else { return usage() }
        // Chrome/Brave start the browser bridge by passing the extension's origin as the only argument.
        if cmd.hasPrefix("chrome-extension://") { return NativeHost.run(callerOrigin: cmd) }
        do {
            switch cmd {
            case "get":
                guard args.count == 2 else { return usage() }
                let name = args[1]
                let key = try VaultCore.unlock(reason: "give “\(name)” to a terminal", passphrase: readPassphrase())
                let idx = try VaultCore.index(key: key)
                guard let entry = idx.entries.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw VaultError.notFound(name)
                }
                let value = try VaultCore.reveal(entry, key: key)
                FileHandle.standardOutput.write(Data(value.utf8))
                if isatty(STDOUT_FILENO) != 0 { print("") }
            case "list":
                let key = try VaultCore.unlock(reason: "list your vault keys", passphrase: readPassphrase())
                for e in try VaultCore.index(key: key).entries.sorted(by: { $0.name < $1.name }) { print(e.name) }
            case "zip":
                guard args.count >= 2 else { return usage() }
                print(try FileTools.zip(args.dropFirst().map(fileURL)).path)
            case "extract":
                guard args.count == 2 else { return usage() }
                print(try FileTools.extract(fileURL(args[1])).path)
            case "convert":
                guard args.count == 3 else { return usage() }
                print(try FileTools.convert(fileURL(args[1]), to: args[2].lowercased()).path)
            case "shrink":
                guard args.count == 3, let mb = Double(args[2]) else { return usage() }
                let (out, note) = try FileTools.shrink(fileURL(args[1]), maxBytes: Int(mb * 1_000_000))
                print(out.path + (note.map { "  (\($0))" } ?? ""))
            default:
                return usage()
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("orbit: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func readPassphrase() -> String? {
        guard VaultCore.usesPassphrase else { return nil }
        guard let p = getpass("Vault passphrase: ") else { return nil }
        return String(cString: p)
    }

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: path).standardizedFileURL
    }

    private static func usage() -> Int32 {
        FileHandle.standardError.write(Data("""
            usage:
              orbit get <name>             print a vault key (Touch ID)
              orbit list                   list vault key names (Touch ID)
              orbit zip <file>...          zip files/folders
              orbit extract <archive>      extract zip/tar/7z/rar…
              orbit convert <file> <ext>   convert (png, jpg, heic, webp, pdf, mp4, mp3, docx, txt…)
              orbit shrink <file> <MB>     make a copy under MB megabytes

            """.utf8))
        return 2
    }
}
