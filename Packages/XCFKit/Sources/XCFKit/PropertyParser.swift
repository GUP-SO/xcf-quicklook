import Foundation

enum PropertyContext {
    case image, layer, channel
}

enum Property {
    case colormap([SIMD3<UInt8>])
    case compression(UInt8)
    case opacity(UInt32)
    case floatOpacity(Float)
    case visible(Bool)
    case mode(UInt32)
    case offsets(Int32, Int32)
    case applyMask(Bool)
    case compositeMode(Int32)
    case compositeSpace(Int32)
    case blendSpace(Int32)
    case groupItem
    case itemPath([UInt32])
    case floatingSelection(Int)
    case unknown(type: UInt32)
}

struct PropertyList {
    /// Parses properties until the end marker. Every iteration consumes at least 8 bytes,
    /// so the loop terminates on any input (running out of data throws `.truncated`).
    /// `version` is the XCF file version; it selects version-dependent layouts (e.g. PROP_USER_UNIT).
    /// When a `budget` is given, every property (8-byte header plus the payload bytes consumed) is
    /// charged to it and counted as one step.
    static func parse(_ r: inout ByteReader, context: PropertyContext, version: Int = Int.max,
                      budget: ParseBudget? = nil) throws -> [Property] {
        var result: [Property] = []
        while true {
            let start = r.offset
            let type = try r.u32()
            let length = try r.u32()
            if type == 0 {
                if length != 0 { try r.skip(Int(length)) }
                try budget?.charge(r.offset - start)
                return result
            }
            let property = try parseOne(&r, type: type, length: length, context: context, version: version)
            try budget?.charge(r.offset - start)
            try budget?.step()
            result.append(property)
        }
    }

    private static func parseOne(
        _ r: inout ByteReader, type: UInt32, length: UInt32, context: PropertyContext, version: Int
    ) throws -> Property {
        switch (context, type) {
        case (.image, 1):
            // Declared length is unreliable (historic n+4 bug): read n, then exactly 3n bytes.
            let n = Int(try r.u32())
            guard n <= 256 else { throw XCFError.corrupt("colormap has \(n) entries") }
            let raw = try r.bytes(3 * n)
            var colors: [SIMD3<UInt8>] = []
            colors.reserveCapacity(n)
            for i in 0..<n {
                colors.append(SIMD3(raw[raw.startIndex + 3 * i],
                                    raw[raw.startIndex + 3 * i + 1],
                                    raw[raw.startIndex + 3 * i + 2]))
            }
            return .colormap(colors)
        case (.image, 17):
            return .compression(try r.u8())
        case (.layer, 5):
            return .floatingSelection(try r.pointer())
        case (.layer, 6), (.channel, 6):
            return .opacity(try r.u32())
        case (.layer, 33), (.channel, 33):
            return .floatOpacity(try r.f32())
        case (.layer, 8), (.channel, 8):
            return .visible(try r.u32() != 0)
        case (.layer, 11):
            return .applyMask(try r.u32() != 0)
        case (.layer, 7):
            return .mode(try r.u32())
        case (.layer, 35):
            return .compositeMode(try r.i32())
        case (.layer, 36):
            return .compositeSpace(try r.i32())
        case (.layer, 37):
            return .blendSpace(try r.i32())
        case (.layer, 15):
            let x = try r.i32()
            let y = try r.i32()
            return .offsets(x, y)
        case (.layer, 29):
            return .groupItem
        case (.layer, 30):
            guard length % 4 == 0 else { throw XCFError.corrupt("item path length \(length)") }
            // Bound the allocation by the bytes actually present.
            guard Int(length) <= r.count - r.offset else { throw XCFError.truncated }
            var path: [UInt32] = []
            path.reserveCapacity(Int(length) / 4)
            for _ in 0..<(Int(length) / 4) { path.append(try r.u32()) }
            return .itemPath(path)
        case (.image, 24):
            // Declared length is wrong in all GIMP releases: parse the fields and discard them.
            _ = try r.f32()
            _ = try r.u32()
            for _ in 0..<3 { try r.skipString() }
            if version < 21 {
                try r.skipString()
                try r.skipString()
            }
            return .unknown(type: 24)
        case (.image, 23):
            // GIMP does not validate plength: parse structurally, bounding counts by remaining bytes.
            _ = try r.u32()
            let n = Int(try r.u32())
            // A path takes at least 4 (name) + 4 + 1 + 4 + 4 + 4 + 4 bytes.
            guard n <= (r.count - r.offset) / 25 else { throw XCFError.truncated }
            for _ in 0..<n {
                try r.skipString()
                _ = try r.u32()
                _ = try r.u8()
                _ = try r.u32()
                let np = Int(try r.u32())
                let pathVersion = try r.u32()
                guard (1...3).contains(pathVersion) else { throw XCFError.corrupt("path version \(pathVersion)") }
                if pathVersion >= 2 { _ = try r.u32() }
                if pathVersion == 3 { _ = try r.u32() }
                guard np <= (r.count - r.offset) / 12 else { throw XCFError.truncated }
                try r.skip(np * 12)
            }
            return .unknown(type: 23)
        default:
            try r.skip(Int(length))
            return .unknown(type: type)
        }
    }
}
