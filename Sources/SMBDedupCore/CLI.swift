import Foundation

public enum CLI {

    public static func run() {
        var args = Array(CommandLine.arguments.dropFirst())
        var subcommand = "scan"
        if let first = args.first, !first.hasPrefix("-"),
           ["scan", "mount", "unmount", "help", "version"].contains(first) {
            subcommand = first
            args.removeFirst()
        }

        if subcommand == "help" {
            print(usage)
            return
        }
        if subcommand == "version" {
            print("smb-dedup 1.0.0 (Swift + BLAKE3, Apple Silicon / NEON)")
            return
        }

        do {
            switch subcommand {
            case "mount":
                try runMount(args)
            case "unmount":
                try runUnmount(args)
            default:
                try runScan(args)
            }
        } catch {
            err("Error: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    // MARK: - argument helpers

    private static func stringValue(_ flag: String, _ args: inout [String]) -> String? {
        for i in args.indices {
            let a = args[i]
            if a == flag {
                if i + 1 < args.count {
                    let v = args[i + 1]
                    args.remove(at: i + 1)
                    args.remove(at: i)
                    return v
                }
                args.remove(at: i)
                return nil
            } else if a.hasPrefix(flag + "=") {
                let v = String(a.dropFirst(flag.count + 1))
                args.remove(at: i)
                return v
            }
        }
        return nil
    }

    private static func boolFlag(_ flag: String, _ args: inout [String]) -> Bool {
        if let idx = args.firstIndex(of: flag) {
            args.remove(at: idx)
            return true
        }
        return false
    }

    private static func err(_ s: String) {
        FileHandle.standardError.write(Data(s.utf8))
    }

    // MARK: - scan

    private static func runScan(_ original: [String]) throws {
        var args = original
        let path = stringValue("--path", &args)
        let minSizeStr = stringValue("--min-size", &args)
        let formatStr = (stringValue("--format", &args) ?? "text").lowercased()
        let out = stringValue("--out", &args)
        let keepStr = (stringValue("--keep", &args) ?? "first").lowercased()
        let actionStr = (stringValue("--action", &args) ?? "report").lowercased()
        let smbHost = stringValue("--smb-host", &args)
        let smbShare = stringValue("--smb-share", &args)
        let smbUser = stringValue("--smb-user", &args)
        let smbPass = stringValue("--smb-pass", &args)
        let smbPassEnv = stringValue("--smb-pass-env", &args)
        let smbPassStdin = boolFlag("--smb-pass-stdin", &args)
        let mountPoint = stringValue("--mount-point", &args)
        let includeHidden = boolFlag("--include-hidden", &args)
        let dryRun = boolFlag("--dry-run", &args)
        let keepMount = boolFlag("--keep-mount", &args)
        let verbose = boolFlag("--verbose", &args) || boolFlag("-v", &args)

        guard let format = ReportFormat(rawValue: formatStr),
              let keep = KeepStrategy(rawValue: keepStr),
              let action = Action(rawValue: actionStr) else {
            throw CLIError.invalidArgument
        }
        let minSize = Int64(minSizeStr ?? "0") ?? 0

        let password: String?
        if let smbPass {
            password = smbPass
        } else if let envName = smbPassEnv, let p = ProcessInfo.processInfo.environment[envName] {
            password = p
        } else if smbPassStdin {
            print("SMB password: ", terminator: "")
            password = readLine(strippingNewline: true)
        } else {
            password = nil
        }

        let connection: SMBConnection?
        let scanRoot: String
        if let host = smbHost, let share = smbShare {
            connection = try SMBConnector.mount(
                host: host, share: share, user: smbUser, password: password, mountPoint: mountPoint
            )
            scanRoot = connection!.mountPoint
            if verbose { err("Mounted SMB //\(host)/\(share) at \(scanRoot)\n") }
        } else if let p = path {
            connection = nil
            scanRoot = p
        } else {
            throw CLIError.missingPath
        }

        defer {
            if let conn = connection, !keepMount {
                try? SMBConnector.unmount(conn.mountPoint)
                if verbose { err("Unmounted \(conn.mountPoint)\n") }
            }
        }

        if verbose { err("Scanning \(scanRoot) ...\n") }
        let entries = try FileScanner.scan(scanRoot, minSize: minSize, includeHidden: includeHidden)
        if verbose { err("Scanned \(entries.count) files; hashing candidates ...\n") }

        let report = DedupEngine.findDuplicates(entries, keep: keep) { hashed, total in
            if verbose {
                let pct = total > 0 ? Int(Double(hashed) / Double(total) * 100) : 100
                err("\r  hashed \(hashed)/\(total) (\(pct)%)")
            }
        }
        if verbose { err("\n") }

        let formatted = ReportFormatter.format(report, format: format)
        if let out {
            try formatted.write(toFile: out, atomically: true, encoding: .utf8)
            print("Report written to \(out)")
        } else {
            print(formatted)
        }

        if action != .report && !report.groups.isEmpty {
            let log = DedupEngine.applyActions(report, action: action, dryRun: dryRun)
            for line in log { print(line) }
        }
    }

    // MARK: - mount / unmount

    private static func runMount(_ original: [String]) throws {
        var args = original
        let host = stringValue("--smb-host", &args)
        let share = stringValue("--smb-share", &args)
        let user = stringValue("--smb-user", &args)
        let pass = stringValue("--smb-pass", &args)
        let passEnv = stringValue("--smb-pass-env", &args)
        let passStdin = boolFlag("--smb-pass-stdin", &args)
        let mountPoint = stringValue("--mount-point", &args)
        guard let host, let share else { throw CLIError.missingSMB }

        let password: String?
        if let pass {
            password = pass
        } else if let envName = passEnv, let p = ProcessInfo.processInfo.environment[envName] {
            password = p
        } else if passStdin {
            print("SMB password: ", terminator: "")
            password = readLine(strippingNewline: true)
        } else {
            password = nil
        }

        let conn = try SMBConnector.mount(
            host: host, share: share, user: user, password: password, mountPoint: mountPoint
        )
        print("Mounted at: \(conn.mountPoint)")
    }

    private static func runUnmount(_ original: [String]) throws {
        var args = original
        let mountPoint = stringValue("--mount-point", &args)
        guard let mountPoint else { throw CLIError.missingMountPoint }
        try SMBConnector.unmount(mountPoint)
        print("Unmounted \(mountPoint)")
    }

    private static let usage = """
smb-dedup — SMB file deduplication tool (Swift + BLAKE3)

USAGE:
  smbdedup scan    [options]           Find duplicates
  smbdedup mount   --smb-host ..       Mount an SMB share
  smbdedup unmount --mount-point <dir> Unmount a share
  smbdedup help | version

SCAN OPTIONS:
  --path <dir>            Local path or already-mounted SMB share to scan
  --min-size <bytes>      Skip files smaller than this (default 0)
  --format text|json|csv  Output format (default text)
  --out <file>            Write report to file instead of stdout
  --keep first|shortest|newest   Which copy to keep (default first)
  --action report|delete|link    What to do with duplicates (default report)
  --dry-run               For delete/link, only print what would happen
  --include-hidden        Also scan dotfiles (default: skip)
  --verbose, -v           Progress output

CONNECT TO SMB DIRECTLY (optional):
  --smb-host <host> --smb-share <share>
  --smb-user <user>            (optional)
  --smb-pass <pass>            (INSECURE: visible in process list)
  --smb-pass-env <NAME>        Read password from env var NAME
  --smb-pass-stdin             Read password from stdin
  --mount-point <dir>          Mount here (default: temp dir)
  --keep-mount                 Do not unmount after scanning
"""
}

enum CLIError: Error, LocalizedError {
    case invalidArgument
    case missingPath
    case missingSMB
    case missingMountPoint

    var errorDescription: String? {
        switch self {
        case .invalidArgument: return "invalid --format / --keep / --action value"
        case .missingPath: return "provide --path, or --smb-host + --smb-share"
        case .missingSMB: return "--smb-host and --smb-share are required"
        case .missingMountPoint: return "--mount-point is required"
        }
    }
}
