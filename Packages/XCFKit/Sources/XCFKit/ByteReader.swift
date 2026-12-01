import Foundation

/// Bounds-checked big-endian reader over untrusted bytes.
/// `offset` is relative to the start of the data (independent of `Data.startIndex`).
struct ByteReader {
    private let data: Data
    private(set) var offset: Int = 0
    var pointerSize: Int
    var count: Int { data.count }

    init(data: Data, pointerSize: Int = 4) {
        self.data = data
        self.pointerSize = pointerSize
    }

    mutating func seek(to position: Int) throws {
        guard position >= 0, position <= count else { throw XCFError.invalidOffset(position) }
        offset = position
    }

    mutating func skip(_ n: Int) throws {
        offset = try end(of: n)
    }

    /// Returns offset + n after verifying that n bytes remain.
    private func end(of n: Int) throws -> Int {
        guard n >= 0 else { throw XCFError.truncated }
        let (e, overflow) = offset.addingReportingOverflow(n)
        guard !overflow, e <= count else { throw XCFError.truncated }
        return e
    }

    private mutating func take(_ n: Int) throws -> Data {
        let e = try end(of: n)
        let start = data.startIndex + offset
        let slice = data[start..<(data.startIndex + e)]
        offset = e
        return slice
    }

    mutating func u8() throws -> UInt8 {
        let e = try end(of: 1)
        let v = data[data.startIndex + offset]
        offset = e
        return v
    }

    mutating func u32() throws -> UInt32 {
        let e = try end(of: 4)
        let s = data.startIndex + offset
        let v = (UInt32(data[s]) << 24) | (UInt32(data[s + 1]) << 16)
            | (UInt32(data[s + 2]) << 8) | UInt32(data[s + 3])
        offset = e
        return v
    }

    mutating func i32() throws -> Int32 {
        Int32(bitPattern: try u32())
    }

    mutating func f32() throws -> Float {
        Float(bitPattern: try u32())
    }

    /// Reads a file pointer (4 or 8 bytes) and validates it lies within the data.
    mutating func pointer() throws -> Int {
        let raw: UInt64
        switch pointerSize {
        case 4:
            raw = UInt64(try u32())
        case 8:
            let hi = UInt64(try u32())
            let lo = UInt64(try u32())
            raw = (hi << 32) | lo
        default:
            throw XCFError.corrupt("unsupported pointer size \(pointerSize)")
        }
        guard raw <= UInt64(Int.max) else {
            throw XCFError.invalidOffset(Int.max)
        }
        let value = Int(raw)
        guard value <= count else { throw XCFError.invalidOffset(value) }
        return value
    }

    /// Reads a u32 length (including the NUL terminator) followed by that many bytes.
    mutating func string() throws -> String {
        try string(maxDecodedBytes: Int.max)
    }

    /// Like `string()`, but decodes at most the first `maxDecodedBytes` bytes. The rest is skipped
    /// after the same bounds and terminator checks, without being copied.
    mutating func string(maxDecodedBytes: Int) throws -> String {
        let (start, contentEnd, e) = try stringBounds()
        var n = min(contentEnd - start, max(0, maxDecodedBytes))
        let s = data.startIndex + start
        // When cut short, back up to a UTF-8 character boundary: never end on a partial character
        // (continuation bytes are 0b10xxxxxx; a character is at most 4 bytes).
        if n < contentEnd - start {
            var backed = 0
            while n > 0, backed < 3, data[s + n] & 0xC0 == 0x80 {
                n -= 1
                backed += 1
            }
        }
        let value = data[s..<(s + n)].withUnsafeBytes {
            String(decoding: $0.assumingMemoryBound(to: UInt8.self), as: UTF8.self)
        }
        offset = e
        return value
    }

    /// Skips a string after checking its bounds and terminator.
    mutating func skipString() throws {
        offset = try stringBounds().end
    }

    /// Reads the u32 length of a string (including the NUL terminator, 0 for an empty string without
    /// one) and validates it. Returns the content start, the content end and the end past the terminator.
    private mutating func stringBounds() throws -> (start: Int, contentEnd: Int, end: Int) {
        let length = Int(try u32())
        if length == 0 { return (offset, offset, offset) }
        let e = try end(of: length)
        guard data[data.startIndex + e - 1] == 0 else { throw XCFError.corrupt("string not NUL-terminated") }
        return (offset, e - 1, e)
    }

    mutating func bytes(_ n: Int) throws -> Data {
        // Re-base so callers can index from 0.
        Data(try take(n))
    }
}
