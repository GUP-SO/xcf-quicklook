import Foundation
import CZlib

/// Position and size of one tile, relative to the owning layer or mask.
struct TileRect {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

private let tileSize = 64

/// Rectangle of tile `index` (row-major, 64x64 tiles; edge tiles are clipped). Zero-size when `index`
/// does not address a tile of a non-empty hierarchy.
func tileRect(index: Int, hierarchy: XCFHierarchy) -> TileRect {
    let empty = TileRect(x: 0, y: 0, width: 0, height: 0)
    guard hierarchy.width > 0, hierarchy.height > 0, index >= 0,
          hierarchy.width <= Int.max - tileSize, hierarchy.height <= Int.max - tileSize else { return empty }
    let tilesX = (hierarchy.width + tileSize - 1) / tileSize
    let tilesY = (hierarchy.height + tileSize - 1) / tileSize
    let (total, overflow) = tilesX.multipliedReportingOverflow(by: tilesY)
    guard !overflow, index < total else { return empty }
    let x = (index % tilesX) * tileSize
    let y = (index / tilesX) * tileSize
    return TileRect(x: x, y: y,
                    width: min(tileSize, hierarchy.width - x),
                    height: min(tileSize, hierarchy.height - y))
}

/// Decodes one tile to `width*height*bpp` bytes, pixel-interleaved with big-endian components.
func decodeTile(index: Int, hierarchy: XCFHierarchy, in document: XCFDocument) throws -> [UInt8] {
    guard index >= 0, index < hierarchy.tileOffsets.count else {
        throw XCFError.corrupt("tile index \(index) out of range")
    }
    let rect = tileRect(index: index, hierarchy: hierarchy)
    let bpp = hierarchy.bpp
    guard rect.width > 0, rect.height > 0, bpp > 0, bpp <= 32 else {
        throw XCFError.corrupt("invalid tile geometry")
    }
    let pixels = rect.width * rect.height
    let expected = pixels * bpp

    let data = document.data
    let start = hierarchy.tileOffsets[index]
    var end = hierarchy.tileDataEnd
    if index + 1 < hierarchy.tileOffsets.count, hierarchy.tileOffsets[index + 1] > start {
        end = hierarchy.tileOffsets[index + 1]
    }
    end = min(end, data.count)
    // Cap the range: covers GIMP's <=1.5x RLE and zlib worst-case expansion, and bounds the cost of
    // hostile non-monotonic pointers and zero-length RLE ops.
    let (cap, capOverflow) = start.addingReportingOverflow(expected * 2 + 64)
    if !capOverflow { end = min(end, cap) }
    guard start >= 0, start < end else { throw XCFError.truncated }

    return try data.withUnsafeBytes { raw -> [UInt8] in
        let encoded = UnsafeBufferPointer(rebasing: raw.bindMemory(to: UInt8.self)[start..<end])
        switch document.compression {
        case .none: return try decodeRaw(encoded, expected: expected)
        case .rle: return try decodeRLE(encoded, pixels: pixels, bpp: bpp)
        case .zlib: return try decodeZlib(encoded, expected: expected)
        }
    }
}

// MARK: - Codecs

func decodeRaw(_ src: UnsafeBufferPointer<UInt8>, expected: Int) throws -> [UInt8] {
    guard src.count >= expected else { throw XCFError.truncated }
    return Array(src[0..<expected])
}

func decodeRLE(_ src: UnsafeBufferPointer<UInt8>, pixels: Int, bpp: Int) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: pixels * bpp)
    let n = src.count
    var pos = 0
    try out.withUnsafeMutableBufferPointer { dst in
        for plane in 0..<bpp {
            var filled = 0
            while filled < pixels {
                guard pos < n else { throw XCFError.truncated }
                let op = Int(src[pos]); pos += 1
                let count: Int
                let literal: Bool
                if op <= 126 {
                    count = op + 1; literal = false
                } else if op >= 129 {
                    count = 256 - op; literal = true
                } else {
                    guard n - pos >= 2 else { throw XCFError.truncated }
                    count = Int(src[pos]) << 8 | Int(src[pos + 1]); pos += 2
                    literal = op == 128
                }
                guard count <= pixels - filled else { throw XCFError.corrupt("RLE run exceeds tile") }
                var o = filled * bpp + plane
                if literal {
                    guard count <= n - pos else { throw XCFError.truncated }
                    for i in 0..<count { dst[o] = src[pos + i]; o += bpp }
                    pos += count
                } else {
                    guard pos < n else { throw XCFError.truncated }
                    let v = src[pos]; pos += 1
                    for _ in 0..<count { dst[o] = v; o += bpp }
                }
                filled += count
            }
        }
    }
    return out
}

func decodeZlib(_ src: UnsafeBufferPointer<UInt8>, expected: Int) throws -> [UInt8] {
    guard src.count > 0, let base = src.baseAddress else { throw XCFError.truncated }
    var out = [UInt8](repeating: 0, count: expected)
    var outLen = uLongf(expected)
    let status = out.withUnsafeMutableBufferPointer { dst -> Int32 in
        guard let d = dst.baseAddress else { return Z_BUF_ERROR }
        return uncompress(d, &outLen, base, uLong(src.count))
    }
    guard status == Z_OK else { throw XCFError.corrupt("zlib tile error \(status)") }
    guard Int(outLen) == expected else { throw XCFError.corrupt("zlib tile size \(outLen), expected \(expected)") }
    return out
}

// Array conveniences (used by tests).
func decodeRaw(_ src: [UInt8], expected: Int) throws -> [UInt8] {
    try src.withUnsafeBufferPointer { try decodeRaw($0, expected: expected) }
}
func decodeRLE(_ src: [UInt8], pixels: Int, bpp: Int) throws -> [UInt8] {
    try src.withUnsafeBufferPointer { try decodeRLE($0, pixels: pixels, bpp: bpp) }
}
func decodeZlib(_ src: [UInt8], expected: Int) throws -> [UInt8] {
    try src.withUnsafeBufferPointer { try decodeZlib($0, expected: expected) }
}
