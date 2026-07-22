import Foundation

public enum SMBError: Error, LocalizedError {
    case mountFailed(String)
    case unmountFailed(String)

    public var errorDescription: String? {
        switch self {
        case .mountFailed(let m): return "SMB mount failed: \(m)"
        case .unmountFailed(let m): return "SMB unmount failed: \(m)"
        }
    }
}

public struct SMBConnection {
    public let mountPoint: String
    public let wasMountedByUs: Bool
}

/// Thin wrapper around macOS `mount_smbfs` / `umount`.
public struct SMBConnector {

    /// Mount `//[user[:password]@]host/share` at `mountPoint` (a temp dir if nil).
    public static func mount(
        host: String,
        share: String,
        user: String? = nil,
        password: String? = nil,
        mountPoint: String? = nil
    ) throws -> SMBConnection {
        let fm = FileManager.default
        let mp: String
        if let mountPoint {
            mp = mountPoint
        } else {
            mp = (NSTemporaryDirectory() as NSString).appendingPathComponent("smbdedup-\(UUID().uuidString)")
        }
        try fm.createDirectory(atPath: mp, withIntermediateDirectories: true)

        // Build the userinfo part, percent-encoding user/password for safety.
        var userinfo = ""
        if let user {
            let u = user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user
            if let password {
                let p = password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? password
                userinfo = "\(u):\(p)@"
            } else {
                userinfo = "\(u)@"
            }
        }
        let urlString = "//\(userinfo)\(host)/\(share)"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/mount_smbfs")
        proc.arguments = [urlString, mp]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let msg = String(
                data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? "unknown error"
            throw SMBError.mountFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return SMBConnection(mountPoint: mp, wasMountedByUs: true)
    }

    public static func unmount(_ mountPoint: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/umount")
        proc.arguments = [mountPoint]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(
                data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? "unknown error"
            throw SMBError.unmountFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
