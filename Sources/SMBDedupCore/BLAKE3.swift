import Foundation
import cblake3

/// Swift wrapper around the vendored BLAKE3 C implementation.
public struct Blake3 {

    /// Default digest length in bytes (256-bit).
    public static let outputLength: Int = Int(BLAKE3_OUT_LEN)

    /// Hash an in-memory `Data` value, returning a 32-byte digest.
    public static func hash(_ data: Data) -> [UInt8] {
        let hasher = Hasher()
        hasher.update(data)
        return hasher.finalize()
    }

    /// Hash a file by streaming it in chunks so memory usage stays bounded
    /// regardless of file size.
    public static func hashFile(at url: URL, chunkSize: Int = 1 << 20) throws -> [UInt8] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let hasher = Hasher()
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(chunk)
        }
        return hasher.finalize()
    }

    /// Reusable incremental hasher.
    public final class Hasher {
        private let ptr: UnsafeMutablePointer<blake3_hasher>

        public init() {
            ptr = UnsafeMutablePointer<blake3_hasher>.allocate(capacity: 1)
            blake3_hasher_init(ptr)
        }

        deinit {
            ptr.deallocate()
        }

        public func update(_ data: Data) {
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    blake3_hasher_update(ptr, base, raw.count)
                }
            }
        }

        public func update(_ buffer: UnsafeRawBufferPointer) {
            if let base = buffer.baseAddress {
                blake3_hasher_update(ptr, base, buffer.count)
            }
        }

        public func finalize() -> [UInt8] {
            var out = [UInt8](repeating: 0, count: Blake3.outputLength)
            out.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    blake3_hasher_finalize(ptr, base, raw.count)
                }
            }
            return out
        }
    }
}

extension Sequence where Element == UInt8 {
    /// Hexadecimal representation of the bytes (lowercase).
    public var hexString: String {
        reduce(into: "") { $0.append(String(format: "%02x", Int($1))) }
    }
}
