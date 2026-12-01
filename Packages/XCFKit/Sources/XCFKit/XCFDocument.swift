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

        var compression = Compression.none
        var colormap: [SIMD3<UInt8>] = []
        for property in try PropertyList.parse(&r, context: .image, version: version) {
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
        while true {
            let p = try r.pointer()
            if p == 0 { break }
            guard offsets.count < limits.maxLayers else {
                throw XCFError.limitExceeded("more than \(limits.maxLayers) layers")
            }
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
            precision: precision, limits: limits)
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

private struct TileBudget {
    var remaining: Int
    mutating func charge(_ n: Int) throws {
        guard n <= remaining else { throw XCFError.limitExceeded("tile pointers") }
        remaining -= n
    }
}

/// Parses layer, mask and hierarchy structures and assembles the group tree.
private enum LayerParser {
    static func parse(
        data: Data, offsets: [Int], version: Int, baseType: BaseType, precision: Precision, limits: Limits
    ) throws -> [XCFLayer] {
        var r = ByteReader(data: data, pointerSize: version >= 11 ? 8 : 4)
        var flat: [XCFLayer] = []
        var paths: [[UInt32]] = []
        // Document-wide tile pointer budget: an honest file stores each pointer list in its own bytes,
        // so it cannot hold more than data.count / pointerSize pointers. Shared hierarchy pointers
        // would otherwise let a small file force huge repeated allocations.
        var budget = TileBudget(remaining: data.count / r.pointerSize)
        flat.reserveCapacity(offsets.count)
        for offset in offsets {
            try r.seek(to: offset)
            let (layer, path) = try parseLayer(
                &r, version: version, baseType: baseType, precision: precision, limits: limits, budget: &budget)
            guard path.count <= limits.maxGroupDepth else {
                throw XCFError.limitExceeded("group nesting deeper than \(limits.maxGroupDepth)")
            }
            flat.append(layer)
            paths.append(path)
        }
        return assemble(flat, paths)
    }

    private static func parseLayer(
        _ r: inout ByteReader, version: Int, baseType: BaseType, precision: Precision, limits: Limits,
        budget: inout TileBudget
    ) throws -> (XCFLayer, [UInt32]) {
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
        let name = try r.string()

        var opacity: Float = 1
        var floatOpacity: Float?
        var visible = true, applyMask = true, isGroup = false, isFloating = false
        var mode: UInt32 = 0
        var x = 0, y = 0
        var compositeMode: Int32?, compositeSpace: Int32?, blendSpace: Int32?
        var path: [UInt32] = []
        for property in try PropertyList.parse(&r, context: .layer, version: version) {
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

        let hptr = try r.pointer()
        let mptr = try r.pointer()
        if version >= 20 {
            // Effect pointers up to the zero terminator; effects are ignored. Each iteration
            // consumes bytes, so running off the end throws `.truncated`.
            while try r.pointer() != 0 {}
        }

        let components = (baseType == .rgb ? 3 : 1) + (hasAlpha ? 1 : 0)
        let bytes = baseType == .indexed ? 1 : precision.bytesPerComponent
        var hierarchy: XCFHierarchy?
        if hptr != 0 {
            try r.seek(to: hptr)
            hierarchy = try parseHierarchy(&r, width: width, height: height, bpp: components * bytes, limits: limits, budget: &budget)
        }
        var mask: XCFChannel?
        if mptr != 0 {
            try r.seek(to: mptr)
            mask = try parseChannel(&r, layerWidth: width, layerHeight: height,
                                    bpp: precision.bytesPerComponent, limits: limits,
                                    version: version, budget: &budget)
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
        version: Int, budget: inout TileBudget
    ) throws -> XCFChannel {
        let width = Int(try r.u32())
        let height = Int(try r.u32())
        guard width == layerWidth, height == layerHeight else {
            throw XCFError.corrupt("mask size \(width)x\(height) differs from layer")
        }
        _ = try r.string()
        _ = try PropertyList.parse(&r, context: .channel, version: version)
        let hptr = try r.pointer()
        guard hptr != 0 else { throw XCFError.corrupt("mask without hierarchy") }
        try r.seek(to: hptr)
        return XCFChannel(
            width: width, height: height,
            hierarchy: try parseHierarchy(&r, width: width, height: height, bpp: bpp, limits: limits, budget: &budget))
    }

    private static func parseHierarchy(
        _ r: inout ByteReader, width: Int, height: Int, bpp: Int, limits: Limits, budget: inout TileBudget
    ) throws -> XCFHierarchy {
        let hw = Int(try r.u32())
        let hh = Int(try r.u32())
        let hbpp = Int(try r.u32())
        guard hw == width, hh == height else { throw XCFError.corrupt("hierarchy size differs from owner") }
        guard hbpp == bpp else { throw XCFError.corrupt("hierarchy bpp \(hbpp), expected \(bpp)") }
        let level = try r.pointer()
        guard level != 0 else { throw XCFError.corrupt("hierarchy without level") }
        // The dummy levels that follow are unused and not read.
        try r.seek(to: level)
        let lw = Int(try r.u32())
        let lh = Int(try r.u32())
        guard lw == width, lh == height else { throw XCFError.corrupt("level size differs from hierarchy") }

        let expected = ((width + 63) / 64) * ((height + 63) / 64)
        // Bound the allocation by the bytes actually present (tile pointers plus terminator).
        guard expected <= (r.count - r.offset) / r.pointerSize else { throw XCFError.truncated }
        try budget.charge(expected)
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
