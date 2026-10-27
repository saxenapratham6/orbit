import Foundation
import Darwin

/// Process-level defenses for the vault. None of these stop root on an already
/// compromised machine; they close the cheap, unprivileged ways in.
enum Hardening {
    private static let PT_DENY_ATTACH: CInt = 31

    static func apply() {
        // Refuse debugger attachment (lldb, dtrace-by-pid) for the life of the process.
        typealias PtraceFn = @convention(c) (CInt, pid_t, UnsafeMutableRawPointer?, CInt) -> CInt
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ptrace") {
            let ptrace = unsafeBitCast(sym, to: PtraceFn.self)
            _ = ptrace(PT_DENY_ATTACH, 0, nil, 0)
        }
        // Core dumps could contain decrypted secrets.
        var noCore = rlimit(rlim_cur: 0, rlim_max: 0)
        setrlimit(RLIMIT_CORE, &noCore)
        umask(0o077)
    }

    /// True when something is watching or injecting into this process. The vault refuses to unlock.
    static var environmentCompromised: Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0, (info.kp_proc.p_flag & P_TRACED) != 0 {
            return true
        }
        let env = ProcessInfo.processInfo.environment
        if env.keys.contains(where: { $0.hasPrefix("DYLD_") }) { return true }
        return false
    }
}
