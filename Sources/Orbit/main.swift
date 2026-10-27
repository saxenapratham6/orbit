import AppKit

Hardening.apply()

// CLI verbs never start with "-"; dash args are launch options (old -psn_*, -startTab files).
let cliArgs = Array(CommandLine.arguments.dropFirst())
if let first = cliArgs.first, !first.hasPrefix("-") {
    exit(CLI.run(Array(cliArgs)))
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
