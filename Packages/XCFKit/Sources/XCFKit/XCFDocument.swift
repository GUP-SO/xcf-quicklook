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
        self.layers = []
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
