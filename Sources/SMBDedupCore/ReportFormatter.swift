import Foundation

public struct ReportFormatter {

    public static func format(_ report: DedupReport, format: ReportFormat) -> String {
        switch format {
        case .json: return formatJSON(report)
        case .csv: return formatCSV(report)
        case .text: return formatText(report)
        }
    }

    private static func formatJSON(_ report: DedupReport) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"failed to encode report\"}"
        }
        return str
    }

    private static func formatCSV(_ report: DedupReport) -> String {
        var lines = ["group_index,hash,size_bytes,kept_path,duplicate_path"]
        for (i, g) in report.groups.enumerated() {
            let kept = g.kept.replacingOccurrences(of: "\"", with: "\"\"")
            for dup in g.duplicates {
                let d = dup.replacingOccurrences(of: "\"", with: "\"\"")
                lines.append("\(i),\(g.hash),\(g.size),\"\(kept)\",\"\(d)\"")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func formatText(_ report: DedupReport) -> String {
        var out: [String] = []
        out.append("SMB Dedup Report")
        out.append("Scanned files    : \(report.scannedFiles)")
        out.append("Duplicate groups : \(report.groups.count)")
        out.append("Total duplicates : \(report.totalDuplicates)")
        out.append("Wasted space     : \(ByteCountFormatter.string(fromByteCount: report.totalWastedBytes, countStyle: .file)) (\(report.totalWastedBytes) bytes)")
        out.append("")
        if report.groups.isEmpty {
            out.append("No duplicates found.")
        } else {
            for (i, g) in report.groups.enumerated() {
                out.append("── Group #\(i + 1)  hash=\(g.hash)")
                out.append("   size=\(g.size) bytes  copies=\(g.count)  wasted=\(g.wastedBytes) bytes")
                out.append("   keep : \(g.kept)")
                for dup in g.duplicates {
                    out.append("   dup  : \(dup)")
                }
            }
        }
        return out.joined(separator: "\n")
    }
}
