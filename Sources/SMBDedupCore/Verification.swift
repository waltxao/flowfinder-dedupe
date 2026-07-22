import Foundation

/// Self-contained verification checks (no XCTest dependency), so the tool can be
/// validated on systems without the full Xcode install via `swift run smoketest`.
public enum Verification {

    public struct Result {
        public let name: String
        public let passed: Bool
        public let detail: String
    }

    public static func runAll() -> [Result] {
        [
            checkEmptyHash(),
            checkIncrementalEqualsOneShot(),
            checkDedupPipeline(),
            checkJSONReport()
        ]
    }

    /// BLAKE3("") == af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262
    private static func checkEmptyHash() -> Result {
        let h = Blake3.hash(Data()).hexString
        let expected = "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
        return Result(name: "BLAKE3 empty hash", passed: h == expected, detail: h)
    }

    private static func checkIncrementalEqualsOneShot() -> Result {
        var data = Data(count: 1 << 20)
        let count = data.count
        data.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress {
                for i in 0..<count {
                    (base + i).assumingMemoryBound(to: UInt8.self).pointee = UInt8((i * 31) & 0xff)
                }
            }
        }
        let oneShot = Blake3.hash(data).hexString
        let hasher = Blake3.Hasher()
        let mid = data.count / 2
        hasher.update(Data(data[..<mid]))
        hasher.update(Data(data[mid...]))
        let incremental = hasher.finalize().hexString
        return Result(
            name: "incremental == one-shot",
            passed: oneShot == incremental,
            detail: oneShot == incremental ? "match" : "MISMATCH"
        )
    }

    private static func checkDedupPipeline() -> Result {
        let dir = NSTemporaryDirectory() + "smbdedup-verify-\(UUID().uuidString)"
        do {
            try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
            let hello = "hello".data(using: .utf8)!
            let world = "world!!".data(using: .utf8)!
            try hello.write(to: URL(fileURLWithPath: dir + "/a.txt"))
            try hello.write(to: URL(fileURLWithPath: dir + "/b.txt"))
            try hello.write(to: URL(fileURLWithPath: dir + "/sub/d.txt"))
            try world.write(to: URL(fileURLWithPath: dir + "/c.txt"))
            try "unique-content-xyz".data(using: .utf8)!
                .write(to: URL(fileURLWithPath: dir + "/e.txt"))
            let entries = try FileScanner.scan(dir)
            let report = DedupEngine.findDuplicates(entries, keep: .first)
            try? FileManager.default.removeItem(atPath: dir)
            let ok = report.groups.count == 1
                && report.totalDuplicates == 2
                && report.totalWastedBytes == Int64(10)
            return Result(
                name: "dedup pipeline",
                passed: ok,
                detail: "groups=\(report.groups.count) dups=\(report.totalDuplicates) wasted=\(report.totalWastedBytes)"
            )
        } catch {
            return Result(name: "dedup pipeline", passed: false, detail: "error: \(error.localizedDescription)")
        }
    }

    private static func checkJSONReport() -> Result {
        let dir = NSTemporaryDirectory() + "smbdedup-verify2-\(UUID().uuidString)"
        do {
            try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
            let hello = "hello".data(using: .utf8)!
            try hello.write(to: URL(fileURLWithPath: dir + "/a.txt"))
            try hello.write(to: URL(fileURLWithPath: dir + "/sub/d.txt"))
            let entries = try FileScanner.scan(dir)
            let report = DedupEngine.findDuplicates(entries)
            let json = ReportFormatter.format(report, format: .json)
            let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            try? FileManager.default.removeItem(atPath: dir)
            let ok = (obj?["totalDuplicates"] as? Int == 1) && (obj?["totalWastedBytes"] as? Int == 5)
            return Result(name: "JSON report", passed: ok, detail: obj != nil ? "parsed ok" : "not JSON")
        } catch {
            return Result(name: "JSON report", passed: false, detail: "error: \(error.localizedDescription)")
        }
    }
}
