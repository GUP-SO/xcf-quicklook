import Foundation
import CZlib
@testable import XCFKit

private func zlibCompress(_ input: [UInt8]) -> [UInt8] {
    var capacity = UInt(input.count + input.count / 1000 + 64)
    var out = [UInt8](repeating: 0, count: Int(capacity))
    let status = input.withUnsafeBufferPointer { src in
        out.withUnsafeMutableBufferPointer { dst in
            var len = uLongf(capacity)
            let rc = compress2(dst.baseAddress!, &len, src.baseAddress!, uLong(input.count), 6)
            capacity = UInt(len)
            return rc
        }
    }
    precondition(status == 0, "zlib compress2 failed")
    return Array(out.prefix(Int(capacity)))
}

struct LayerSpec {
    var name: String
    var width: Int
    var height: Int
    var type: Int
    var offset: (x: Int, y: Int) = (0, 0)
    var opacity: UInt32 = 255
    var visible = true
    var mode: UInt32? = nil
    var extraProperties: [(UInt32, [UInt8])] = []
    var pixels: [UInt8]
    /// Grayscale mask bytes; must be width*height*bytesPerComponent of the image precision.
    var mask: [UInt8]? = nil
    /// Skip the opacity/visible/mode/offset properties so tests can exercise parser defaults.
    var omitStandardProperties = false
}

/// Writes synthetic XCF files for tests. Layer pixel data is written uncompressed or with
/// literal-only RLE, depending on the builder's compression.
struct XCFBuilder {
    let version: Int
    let width: Int
    let height: Int
    let baseType: BaseType
    let precisionCode: UInt32?
    let compression: Compression
    private var imageProps: [(UInt32, [UInt8], UInt32?)] = []
    private var layers: [LayerSpec] = []

    init(version: Int, width: Int, height: Int, baseType: BaseType = .rgb,
         precisionCode: UInt32? = nil, compression: Compression = .rle) {
        self.version = version
        self.width = width
        self.height = height
        self.baseType = baseType
        self.precisionCode = precisionCode
        self.compression = compression
    }

    var pointerSize: Int { version >= 11 ? 8 : 4 }

    var effectiveCode: UInt32 {
        precisionCode ?? (version == 4 ? 0 : 150)
    }

    var bytesPerComponent: Int {
        if version < 4 { return 1 }
        return (try? Precision.from(code: effectiveCode, version: version).bytesPerComponent) ?? 1
    }

    mutating func addImageProperty(type: UInt32, payload: [UInt8], declaredLength: UInt32? = nil) {
        imageProps.append((type, payload, declaredLength))
    }

    mutating func addLayer(_ spec: LayerSpec) { layers.append(spec) }

    // MARK: - Encoding helpers

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    private static func property(_ type: UInt32, _ payload: [UInt8], declared: UInt32? = nil) -> [UInt8] {
        let length: UInt32 = declared ?? UInt32(payload.count)
        return concat(be32(type), be32(length), payload)
    }

    private static func string(_ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        let count: UInt32 = UInt32(b.count + 1)
        return concat(be32(count), b, [0])
    }

    private func ptr(_ v: Int) -> [UInt8] {
        pointerSize == 8 ? Self.be32(UInt32(v >> 32)) + Self.be32(UInt32(v & 0xFFFF_FFFF)) : Self.be32(UInt32(v))
    }

    private func encodeTile(_ tile: [UInt8], bpp: Int) -> [UInt8] {
        if compression == .none { return tile }
        if compression == .zlib { return zlibCompress(tile) }
        var out: [UInt8] = []
        let n = tile.count / bpp
        for c in 0..<bpp {
            let stream = (0..<n).map { tile[$0 * bpp + c] }
            var i = 0
            while i < stream.count {
                // Opcodes 129...255 are "n different bytes" with n = 256 - opcode, so n <= 127.
                let run = min(127, stream.count - i)
                out.append(UInt8(256 - run))
                out.append(contentsOf: stream[i..<(i + run)])
                i += run
            }
        }
        return out
    }

    /// Appends hierarchy + level + tiles for a w x h pixel array; returns the hierarchy offset.
    private func writeHierarchy(_ buf: inout [UInt8], width w: Int, height h: Int, bpp: Int, pixels: [UInt8]) -> Int {
        let hierarchyOffset = buf.count
        let tilesX = (w + 63) / 64, tilesY = (h + 63) / 64
        // hierarchy: w, h, bpp, level pointer, terminator (no dummy levels); level follows directly.
        let levelOffset = hierarchyOffset + 12 + 2 * pointerSize
        buf += Self.be32(UInt32(w)) + Self.be32(UInt32(h)) + Self.be32(UInt32(bpp))
        buf += ptr(levelOffset) + ptr(0)
        buf += Self.be32(UInt32(w)) + Self.be32(UInt32(h))
        let tilePtrStart = buf.count
        let tileCount = tilesX * tilesY
        buf += [UInt8](repeating: 0, count: pointerSize * (tileCount + 1))
        for ty in 0..<tilesY {
            for tx in 0..<tilesX {
                let tw = min(64, w - tx * 64), th = min(64, h - ty * 64)
                var tile: [UInt8] = []
                for row in 0..<th {
                    let start = ((ty * 64 + row) * w + tx * 64) * bpp
                    tile += pixels[start..<(start + tw * bpp)]
                }
                let at = buf.count
                let index = ty * tilesX + tx
                buf.replaceSubrange((tilePtrStart + index * pointerSize)..<(tilePtrStart + (index + 1) * pointerSize), with: ptr(at))
                buf += encodeTile(tile, bpp: bpp)
            }
        }
        return hierarchyOffset
    }

    private func layerBpp(type: Int) -> Int {
        let components = [3, 4, 1, 2, 1, 2][type]
        let perComponent = type >= 4 ? 1 : bytesPerComponent
        return components * perComponent
    }

    func build() -> Data {
        var buf = Array("gimp xcf ".utf8)
        buf += version == 0 ? Array("file".utf8) : Array(String(format: "v%03d", version).utf8)
        buf.append(0)
        buf += Self.be32(UInt32(width)) + Self.be32(UInt32(height)) + Self.be32(UInt32(baseType.rawValue))
        if version >= 4 { buf += Self.be32(effectiveCode) }
        buf += Self.property(17, [compression.rawValue])
        for (type, payload, declared) in imageProps { buf += Self.property(type, payload, declared: declared) }
        buf += Self.property(0, [])
        let tableStart = buf.count
        buf += [UInt8](repeating: 0, count: pointerSize * (layers.count + 3))
        for (i, spec) in layers.enumerated() {
            let at = buf.count
            buf.replaceSubrange((tableStart + i * pointerSize)..<(tableStart + (i + 1) * pointerSize), with: ptr(at))
            let bpp = layerBpp(type: spec.type)
            buf += Self.be32(UInt32(spec.width)) + Self.be32(UInt32(spec.height)) + Self.be32(UInt32(spec.type))
            buf += Self.string(spec.name)
            if !spec.omitStandardProperties {
                buf += Self.property(6, Self.be32(spec.opacity))
                buf += Self.property(8, Self.be32(spec.visible ? 1 : 0))
                if let mode = spec.mode { buf += Self.property(7, Self.be32(mode)) }
                buf += Self.property(15, Self.be32(UInt32(bitPattern: Int32(spec.offset.x))) + Self.be32(UInt32(bitPattern: Int32(spec.offset.y))))
            }
            for (t, p) in spec.extraProperties { buf += Self.property(t, p) }
            buf += Self.property(0, [])
            let hptrAt = buf.count
            buf += ptr(0) + ptr(0)            // hptr, mptr (patched below)
            if version >= 20 { buf += ptr(0) } // effect list terminator
            let h = writeHierarchy(&buf, width: spec.width, height: spec.height, bpp: bpp, pixels: spec.pixels)
            buf.replaceSubrange(hptrAt..<(hptrAt + pointerSize), with: ptr(h))
            if let mask = spec.mask {
                let maskAt = buf.count
                buf += Self.be32(UInt32(spec.width)) + Self.be32(UInt32(spec.height)) + Self.string("mask")
                buf += Self.property(0, [])
                let mh = buf.count
                buf += ptr(0)
                let hier = writeHierarchy(&buf, width: spec.width, height: spec.height, bpp: bytesPerComponent, pixels: mask)
                buf.replaceSubrange(mh..<(mh + pointerSize), with: ptr(hier))
                buf.replaceSubrange((hptrAt + pointerSize)..<(hptrAt + 2 * pointerSize), with: ptr(maskAt))
            }
        }
        return Data(buf)
    }
}

/// Concatenates byte arrays without a long `+` chain (which old compilers fail to type-check in time).
func concat(_ parts: [UInt8]...) -> [UInt8] {
    var out: [UInt8] = []
    for part in parts { out.append(contentsOf: part) }
    return out
}
