import Foundation

public enum BaseType: Int {
    case rgb = 0, gray = 1, indexed = 2
}

public enum Compression: UInt8 {
    case none = 0, rle = 1, zlib = 2
}

public struct Precision: Equatable {
    public let bytesPerComponent: Int
    public let isFloat: Bool
    public let isLinear: Bool

    static let gamma8 = Precision(bytesPerComponent: 1, isFloat: false, isLinear: false)

    /// Maps the header precision code to a concrete precision. The code tables differ per XCF version.
    static func from(code: UInt32, version: Int) throws -> Precision {
        func p(_ b: Int, _ f: Bool, _ l: Bool) -> Precision {
            Precision(bytesPerComponent: b, isFloat: f, isLinear: l)
        }
        if version < 4 { return .gamma8 }
        let result: Precision?
        if version == 4 {
            switch code {
            case 0: result = p(1, false, false)
            case 1: result = p(2, false, false)
            case 2: result = p(4, false, true)
            case 3: result = p(2, true, true)
            case 4: result = p(4, true, true)
            default: result = nil
            }
        } else {
            switch code {
            case 100: result = p(1, false, true)
            case 150: result = p(1, false, false)
            case 200: result = p(2, false, true)
            case 250: result = p(2, false, false)
            case 300: result = p(4, false, true)
            case 350: result = p(4, false, false)
            default:
                if version <= 6 {
                    switch code {
                    case 400: result = p(2, true, true)
                    case 450: result = p(2, true, false)
                    case 500: result = p(4, true, true)
                    case 550: result = p(4, true, false)
                    default: result = nil
                    }
                } else {
                    switch code {
                    case 500: result = p(2, true, true)
                    case 550: result = p(2, true, false)
                    case 600: result = p(4, true, true)
                    case 650: result = p(4, true, false)
                    case 700: result = p(8, true, true)
                    case 750: result = p(8, true, false)
                    default: result = nil
                    }
                }
            }
        }
        guard let precision = result else { throw XCFError.unsupportedPrecision(Int(code)) }
        // XCF 7-11 with >8-bit data was only written by development builds with undefined byte order.
        if (7...11).contains(version), precision.bytesPerComponent > 1 {
            throw XCFError.unsupportedPrecision(Int(code))
        }
        return precision
    }
}

/// Location of the tile data of one pixel array (layer or mask), with its level-0 tile offsets.
public struct XCFHierarchy {
    public let width: Int
    public let height: Int
    public let bpp: Int
    /// Absolute file offsets of the tiles in row-major order.
    public let tileOffsets: [Int]
    /// Upper bound for the end of the last tile: `min(data.count, lastTileOffset + 64*64*bpp*2)`.
    public let tileDataEnd: Int
}

public struct XCFChannel {
    public let width: Int
    public let height: Int
    public let hierarchy: XCFHierarchy
}

public struct XCFLayer {
    public let name: String
    public let width: Int
    public let height: Int
    public let hasAlpha: Bool
    public let x: Int
    public let y: Int
    public let opacity: Float
    public let visible: Bool
    public let mode: UInt32
    public let compositeMode: Int32?
    public let compositeSpace: Int32?
    public let blendSpace: Int32?
    public let isGroup: Bool
    public let isFloatingSelection: Bool
    public let applyMask: Bool
    public let mask: XCFChannel?
    public let hierarchy: XCFHierarchy?
    /// Children of a group layer, top-to-bottom.
    public var children: [XCFLayer]
}
