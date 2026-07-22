import Foundation

/// Recursively walks a directory tree and collects regular files.
public struct FileScanner {

    /// - Parameters:
    ///   - root: directory to scan.
    ///   - minSize: skip files smaller than this many bytes.
    ///   - includeHidden: when false (default), files/dirs whose name starts
    ///     with "." are skipped (avoids e.g. `.DS_Store` noise on SMB shares).
    public static func scan(_ root: String, minSize: Int64 = 0, includeHidden: Bool = false) throws -> [FileEntry] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: root)

        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden {
            options.insert(.skipsHiddenFiles)
        }

        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: options
        ) else {
            return []
        }

        var result: [FileEntry] = []
        for case let fileURL as URL in enumerator {
            let res = try? fileURL.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .contentModificationDateKey
            ])
            guard let res, res.isRegularFile == true else { continue }
            let size = Int64(res.fileSize ?? 0)
            guard size >= minSize else { continue }
            result.append(FileEntry(
                path: fileURL.path,
                size: size,
                modifiedAt: res.contentModificationDate ?? Date.distantPast
            ))
        }
        return result
    }
}
