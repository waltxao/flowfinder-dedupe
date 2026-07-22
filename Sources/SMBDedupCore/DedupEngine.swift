import Foundation

/// Exact-duplicate detection using a two-stage strategy:
///   1. Group files by size — only size collisions can be duplicates.
///   2. BLAKE3-hash the candidates and group by content hash.
public struct DedupEngine {

    public static func findDuplicates(
        _ entries: [FileEntry],
        keep: KeepStrategy = .first,
        progress: ((_ hashed: Int, _ total: Int) -> Void)? = nil,
        onGroupFound: ((DuplicateGroup) -> Void)? = nil
    ) -> DedupReport {
        // Stage 1: group by size.
        var bySize: [Int64: [FileEntry]] = [:]
        for e in entries {
            bySize[e.size, default: []].append(e)
        }
        let candidates = bySize.values.filter { $0.count > 1 }

        // Stage 2: hash candidate files, group by content hash.
        var hashToFiles: [String: [FileEntry]] = [:]
        let total = candidates.reduce(0) { $0 + $1.count }
        var hashed = 0
        for group in candidates {
            for e in group {
                let hash = (try? Blake3.hashFile(at: URL(fileURLWithPath: e.path)))
                    .map { $0.hexString } ?? "ERROR"
                hashToFiles[hash, default: []].append(e)
                hashed += 1
                progress?(hashed, total)

                // Stream: emit the duplicate group exactly ONCE, the moment this
                // hash bucket first becomes a duplicate (count == 2). Emitting on
                // every increment would push the same hash multiple times, which
                // makes the results ForEach (keyed by hash) hit duplicate ids and
                // crash SwiftUI. The final report is rebuilt from hashToFiles anyway.
                let bucket = hashToFiles[hash]!
                if bucket.count == 2 && hash != "ERROR" {
                    if let g = makeGroup(hash: hash, files: bucket, keep: keep) {
                        onGroupFound?(g)
                    }
                }
            }
        }

        // Build final report from all buckets (deduplicated — onGroupFound may have already fired).
        var groups: [DuplicateGroup] = []
        var seenHashes = Set<String>()
        for (hash, files) in hashToFiles where files.count > 1 && hash != "ERROR" {
            guard !seenHashes.contains(hash) else { continue }
            seenHashes.insert(hash)
            if let g = makeGroup(hash: hash, files: files, keep: keep) {
                groups.append(g)
            }
        }

        let totalDuplicates = groups.reduce(0) { $0 + $1.duplicates.count }
        let wasted = groups.reduce(Int64(0)) { $0 + $1.wastedBytes }
        return DedupReport(
            scannedFiles: entries.count,
            groups: groups,
            totalDuplicates: totalDuplicates,
            totalWastedBytes: wasted,
            scannedAt: Date()
        )
    }

    // MARK: - Private helpers

    private static func makeGroup(hash: String, files: [FileEntry], keep: KeepStrategy) -> DuplicateGroup? {
        guard files.count > 1 else { return nil }
        let kept: FileEntry
        switch keep {
        case .first:
            kept = files.first!
        case .shortest:
            kept = files.min(by: { $0.path.count < $1.path.count })!
        case .newest:
            kept = files.max(by: { $0.modifiedAt < $1.modifiedAt })!
        }
        let duplicates = files.filter { $0.path != kept.path }.map { $0.path }
        return DuplicateGroup(
            hash: hash,
            size: files.first!.size,
            kept: kept.path,
            duplicates: duplicates
        )
    }

    /// Apply delete/link actions to the duplicates. Returns a human-readable log.
    public static func applyActions(_ report: DedupReport, action: Action, dryRun: Bool) -> [String] {
        var log: [String] = []
        let fm = FileManager.default
        for g in report.groups {
            for dup in g.duplicates {
                switch action {
                case .report:
                    break
                case .delete:
                    if dryRun {
                        log.append("would delete: \(dup)")
                    } else {
                        do {
                            try fm.removeItem(atPath: dup)
                            log.append("deleted: \(dup)")
                        } catch {
                            log.append("failed to delete \(dup): \(error.localizedDescription)")
                        }
                    }
                case .link:
                    if dryRun {
                        log.append("would hardlink: \(dup) -> \(g.kept)")
                    } else {
                        do {
                            try fm.removeItem(atPath: dup)
                            try fm.linkItem(atPath: g.kept, toPath: dup)
                            log.append("hardlinked: \(dup) -> \(g.kept)")
                        } catch {
                            log.append("hardlink failed \(dup): \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
        return log
    }
}
