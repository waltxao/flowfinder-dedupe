import Foundation

public enum ReportFormat: String, CaseIterable {
    case text, json, csv
}

public enum KeepStrategy: String, CaseIterable, Codable {
    case first, shortest, newest
}

public enum Action: String, CaseIterable, Codable {
    case report, delete, link
}

/// A single file discovered during a scan.
public struct FileEntry: Codable {
    public let path: String
    public let size: Int64
    public let modifiedAt: Date

    public init(path: String, size: Int64, modifiedAt: Date) {
        self.path = path
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// A set of files that share the same BLAKE3 hash (i.e. exact duplicates).
public struct DuplicateGroup: Codable {
    public let hash: String
    public let size: Int64
    public let kept: String
    public let duplicates: [String]

    public var count: Int { duplicates.count + 1 }
    public var wastedBytes: Int64 { size * Int64(duplicates.count) }

    public init(hash: String, size: Int64, kept: String, duplicates: [String]) {
        self.hash = hash
        self.size = size
        self.kept = kept
        self.duplicates = duplicates
    }

    /// Convenience: create a modified copy with different duplicates list.
    public func replacingDuplicates(_ newDups: [String]) -> DuplicateGroup {
        .init(hash: hash, size: size, kept: kept, duplicates: newDups)
    }
}

/// Full deduplication result.
public struct DedupReport: Codable {
    public let scannedFiles: Int
    public let groups: [DuplicateGroup]
    public let totalDuplicates: Int
    public let totalWastedBytes: Int64
    public let scannedAt: Date

    public init(scannedFiles: Int, groups: [DuplicateGroup], totalDuplicates: Int, totalWastedBytes: Int64, scannedAt: Date) {
        self.scannedFiles = scannedFiles
        self.groups = groups
        self.totalDuplicates = totalDuplicates
        self.totalWastedBytes = totalWastedBytes
        self.scannedAt = scannedAt
    }
}
