import Foundation

public struct XCFDocument {
    public let version: Int
    public let width: Int
    public let height: Int
    public let baseType: BaseType
    public let precision: Precision
    public let compression: Compression
    public let colormap: [SIMD3<UInt8>]
    public internal(set) var layers: [XCFLayer]
    let data: Data
    let layerOffsets: [Int]

    public init(data: Data, limits: Limits = .default) throws {
        guard data.count <= limits.maxFileBytes else { throw XCFError.limitExceeded("file size") }
        let magic = Array("gimp xcf ".utf8)
        guard data.count >= magic.count, Array(data.prefix(magic.count)) == magic else {
            throw XCFError.notXCF
        }
        var r = ByteReader(data: data)
        try r.skip(magic.count)

        let tag = try r.bytes(4)
        let version = try Self.parseVersion(Array(tag))
        guard version < 100 else { throw XCFError.unsupportedVersion(version) }
        guard try r.u8() == 0 else { throw XCFError.corrupt("version tag not terminated") }
        r.pointerSize = version >= 11 ? 8 : 4

        let w = Int(try r.u32())
        let h = Int(try r.u32())
        guard w > 0, h > 0 else { throw XCFError.corrupt("zero image dimension") }
        guard w <= limits.maxDimension, h <= limits.maxDimension else {
            throw XCFError.limitExceeded("image dimension \(w)x\(h)")
        }
        guard let base = BaseType(rawValue: Int(try r.u32())) else {
            throw XCFError.corrupt("unknown base type")
        }
        let precision: Precision
        if version >= 4 {
            precision = try Precision.from(code: try r.u32(), version: version)
        } else {
            precision = .gamma8
        }

        // Document-wide parse work budget: an honest file consumes each byte about once, so
        // shared or overlapping structures cannot make a small file cause much more work.
        let budget = ParseBudget(bytes: data.count, deadline: limits.deadline)
        var compression = Compression.none
        var colormap: [SIMD3<UInt8>] = []
        for property in try PropertyList.parse(&r, context: .image, version: version, budget: budget) {
            switch property {
            case .compression(let c):
                guard let value = Compression(rawValue: c) else {
                    throw XCFError.unsupportedCompression(Int(c))
                }
                compression = value
            case .colormap(let colors):
                colormap = colors
            default:
                break
            }
        }

        var offsets: [Int] = []
        // Offsets of layer, mask and hierarchy structures. GIMP never shares them; a shared one
        // would make the parser repeat its work.
        var structures = Set<Int>()
        while true {
            let p = try r.pointer()
            if p == 0 { break }
            guard offsets.count < limits.maxLayers else {
                throw XCFError.limitExceeded("more than \(limits.maxLayers) layers")
            }
            guard structures.insert(p).inserted else { throw XCFError.corrupt("shared structure") }
            offsets.append(p)
        }

        self.version = version
        self.width = w
        self.height = h
        self.baseType = base
        self.precision = precision
        self.compression = compression
        self.colormap = base == .indexed ? colormap : []
        self.layers = try LayerParser.parse(
            data: data, offsets: offsets, version: version, baseType: base,
            precision: precision, limits: limits, structures: structures, budget: budget)
        self.data = data
        self.layerOffsets = offsets
    }

    private static func parseVersion(_ tag: [UInt8]) throws -> Int {
        if tag == Array("file".utf8) { return 0 }
        guard tag.count == 4, tag[0] == UInt8(ascii: "v"),
              tag[1...3].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            throw XCFError.corrupt("bad version tag")
        }
        return tag[1...3].reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }
}

/// Bounds the work of one parse. Structure headers, property lists, strings, effect pointers and
/// tile pointer lists are charged by the bytes they occupy against the file size: an honest file
/// stores each in its own bytes, so it never runs out. Also checks `Limits.deadline`.
final class ParseBudget {
    private var remaining: Int
    private let deadline: Date?
    private var steps = 0

    init(bytes: Int, deadline: Date?) {
        remaining = bytes
        self.deadline = deadline
    }

    func charge(_ bytes: Int) throws {
        guard bytes <= remaining else { throw XCFError.limitExceeded("parse work") }
        remaining -= bytes
    }

    /// Counts one property or effect pointer and checks the deadline every 4,096 steps.
    func step() throws {
        steps += 1
        if steps & 4095 == 0 { try checkDeadline() }
    }

    func checkDeadline() throws {
        if let deadline, Date() >= deadline { throw XCFError.limitExceeded("time") }
    }
}

/// Layer and channel names are kept only for inspection; longer names are cut to this many bytes.
private let maxNameBytes = 256

/// Parses layer, mask and hierarchy structures and assembles the group tree.
private enum LayerParser {
    static func parse(
        data: Data, offsets: [Int], version: Int, baseType: BaseType, precision: Precision, limits: Limits,
        structures: Set<Int>, budget: ParseBudget
    ) throws -> [XCFLayer] {
        var r = ByteReader(data: data, pointerSize: version >= 11 ? 8 : 4)
        var flat: [XCFLayer] = []
        var paths: [[UInt32]] = []
        var structures = structures
        flat.reserveCapacity(offsets.count)
        for offset in offsets {
            try r.seek(to: offset)
            let (layer, path) = try parseLayer(
                &r, version: version, baseType: baseType, precision: precision, limits: limits,
                structures: &structures, budget: budget)
            guard path.count <= limits.maxGroupDepth else {
                throw XCFError.limitExceeded("group nesting deeper than \(limits.maxGroupDepth)")
            }
            flat.append(layer)
            paths.append(path)
        }
        return assemble(flat, paths)
    }

    /// Records the offset of a mask or hierarchy structure; reuse of any structure offset is corrupt.
    private static func claim(_ offset: Int, in structures: inout Set<Int>) throws {
        guard structures.insert(offset).inserted else { throw XCFError.corrupt("shared structure") }
    }

    private static func parseLayer(
        _ r: inout ByteReader, version: Int, baseType: BaseType, precision: Precision, limits: Limits,
        structures: inout Set<Int>, budget: ParseBudget
    ) throws -> (XCFLayer, [UInt32]) {
        try budget.checkDeadline()
        try budget.charge(12)
        let width = Int(try r.u32())
        let height = Int(try r.u32())
        let type = Int(try r.u32())
        guard width <= limits.maxDimension, height <= limits.maxDimension else {
            throw XCFError.limitExceeded("layer dimension \(width)x\(height)")
        }
        guard (0...5).contains(type), type / 2 == baseType.rawValue else {
            throw XCFError.corrupt("layer type \(type) does not match image base type")
        }
        let hasAlpha = type % 2 == 1
        let nameStart = r.offset
        let name = try r.string(maxDecodedBytes: maxNameBytes)
        try budget.charge(r.offset - nameStart)

        var opacity: Float = 1
        var floatOpacity: Float?
        var visible = true, applyMask = true, isGroup = false, isFloating = false
        var mode: UInt32 = 0
        var x = 0, y = 0
        var compositeMode: Int32?, compositeSpace: Int32?, blendSpace: Int32?
        var path: [UInt32] = []
        for property in try PropertyList.parse(&r, context: .layer, version: version, budget: budget) {
            switch property {
            case .opacity(let v): opacity = Float(min(v, 255)) / 255
            case .floatOpacity(let v): floatOpacity = v
            case .visible(let v): visible = v
            case .mode(let v): mode = v
            case .offsets(let ox, let oy): x = Int(ox); y = Int(oy)
            case .applyMask(let v): applyMask = v
            case .compositeMode(let v): compositeMode = v
            case .compositeSpace(let v): compositeSpace = v
            case .blendSpace(let v): blendSpace = v
            case .groupItem: isGroup = true
            case .itemPath(let p): path = p
            case .floatingSelection: isFloating = true
            default: break
            }
        }
        if let f = floatOpacity { opacity = f.isNaN ? 1 : min(max(f, 0), 1) }

        try budget.charge(2 * r.pointerSize)
        let hptr = try r.pointer()
        let mptr = try r.pointer()
        if version >= 20 {
            // Effect pointers up to the zero terminator; effects are ignored. Each iteration
            // consumes bytes, so running off the end throws `.truncated`.
            repeat {
                try budget.charge(r.pointerSize)
                try budget.step()
            } while try r.pointer() != 0
        }

        let components = (baseType == .rgb ? 3 : 1) + (hasAlpha ? 1 : 0)
        let bytes = baseType == .indexed ? 1 : precision.bytesPerComponent
        var hierarchy: XCFHierarchy?
        if hptr != 0 {
            try claim(hptr, in: &structures)
            try r.seek(to: hptr)
            hierarchy = try parseHierarchy(&r, width: width, height: height, bpp: components * bytes, limits: limits, budget: budget)
        }
        var mask: XCFChannel?
        if mptr != 0 {
            try claim(mptr, in: &structures)
            try r.seek(to: mptr)
            mask = try parseChannel(&r, layerWidth: width, layerHeight: height,
                                    bpp: precision.bytesPerComponent, limits: limits,
                                    version: version, structures: &structures, budget: budget)
        }
        let layer = XCFLayer(
            name: name, width: width, height: height, hasAlpha: hasAlpha, x: x, y: y,
            opacity: opacity, visible: visible, mode: mode, compositeMode: compositeMode,
            compositeSpace: compositeSpace, blendSpace: blendSpace, isGroup: isGroup,
            isFloatingSelection: isFloating, applyMask: applyMask, mask: mask,
            hierarchy: hierarchy, children: [])
        return (layer, path)
    }

    private static func parseChannel(
        _ r: inout ByteReader, layerWidth: Int, layerHeight: Int, bpp: Int, limits: Limits,
        version: Int, structures: inout Set<Int>, budget: ParseBudget
    ) throws -> XCFChannel {
        try budget.checkDeadline()
        try budget.charge(8)
        let width = Int(try r.u32())
        let height = Int(try r.u32())
        guard width == layerWidth, height == layerHeight else {
            throw XCFError.corrupt("mask size \(width)x\(height) differs from layer")
        }
        let nameStart = r.offset
        try r.skipString()
        try budget.charge(r.offset - nameStart)
        _ = try PropertyList.parse(&r, context: .channel, version: version, budget: budget)
        try budget.charge(r.pointerSize)
        let hptr = try r.pointer()
        guard hptr != 0 else { throw XCFError.corrupt("mask without hierarchy") }
        try claim(hptr, in: &structures)
        try r.seek(to: hptr)
        return XCFChannel(
            width: width, height: height,
            hierarchy: try parseHierarchy(&r, width: width, height: height, bpp: bpp, limits: limits, budget: budget))
    }

    private static func parseHierarchy(
        _ r: inout ByteReader, width: Int, height: Int, bpp: Int, limits: Limits, budget: ParseBudget
    ) throws -> XCFHierarchy {
        try budget.charge(12 + r.pointerSize)
        let hw = Int(try r.u32())
        let hh = Int(try r.u32())
        let hbpp = Int(try r.u32())
        guard hw == width, hh == height else { throw XCFError.corrupt("hierarchy size differs from owner") }
        guard hbpp == bpp else { throw XCFError.corrupt("hierarchy bpp \(hbpp), expected \(bpp)") }
        let level = try r.pointer()
        guard level != 0 else { throw XCFError.corrupt("hierarchy without level") }
        // The dummy levels that follow are unused and not read.
        try r.seek(to: level)
        try budget.charge(8)
        let lw = Int(try r.u32())
        let lh = Int(try r.u32())
        guard lw == width, lh == height else { throw XCFError.corrupt("level size differs from hierarchy") }

        let expected = ((width + 63) / 64) * ((height + 63) / 64)
        // Bound the allocation by the bytes actually present (tile pointers plus terminator).
        guard expected <= (r.count - r.offset) / r.pointerSize else { throw XCFError.truncated }
        // Tile pointers and terminator; a shared level would otherwise repeat this allocation.
        try budget.charge((expected + 1) * r.pointerSize)
        var tiles: [Int] = []
        tiles.reserveCapacity(expected)
        while true {
            let p = try r.pointer()
            if p == 0 { break }
            guard tiles.count < expected else { throw XCFError.corrupt("more tiles than expected") }
            tiles.append(p)
        }
        guard tiles.count == expected else {
            throw XCFError.corrupt("tile count \(tiles.count), expected \(expected)")
        }
        let end = tiles.last.map { min(r.count, $0 + 64 * 64 * bpp * 2) } ?? 0
        return XCFHierarchy(width: width, height: height, bpp: bpp, tileOffsets: tiles, tileDataEnd: end)
    }

    /// Builds the nested tree: a layer goes under the group registered for its item path's parent,
    /// or becomes a root when it has no path or no such group exists.
    private static func assemble(_ flat: [XCFLayer], _ paths: [[UInt32]]) -> [XCFLayer] {
        var groupIndex: [[UInt32]: Int] = [:]
        var childIndices = [[Int]](repeating: [], count: flat.count)
        var roots: [Int] = []
        // GIMP omits PROP_ITEM_PATH on top-level layers, so their path is implicitly [position among
        // such layers]; children of a top-level group refer to it that way.
        var topLevelCount: UInt32 = 0
        for (i, layer) in flat.enumerated() {
            var p = paths[i]
            if p.isEmpty {
                p = [topLevelCount]
                topLevelCount += 1
            }
            if p.count > 1, let parent = groupIndex[Array(p.dropLast())] {
                childIndices[parent].append(i)
            } else {
                roots.append(i)
            }
            if layer.isGroup { groupIndex[p] = i }
        }
        // Children always have a higher index than their parent, and path length bounds the depth.
        func build(_ i: Int) -> XCFLayer {
            var layer = flat[i]
            layer.children = childIndices[i].map(build)
            return layer
        }
        return roots.map(build)
    }
}
