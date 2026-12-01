import Foundation

public struct Limits: Sendable {
    public var maxDimension = 262_144
    public var maxLayers = 10_000
    public var maxGroupDepth = 64
    public var maxWorkingBytes = 256 * 1024 * 1024
    /// Maximum number of layer and mask tiles one render may decode.
    public var maxDecodedTiles = 1_000_000
    /// When set, parsing and rendering throw `.limitExceeded("time")` once this moment has passed.
    public var deadline: Date?

    public init(
        maxDimension: Int = 262_144,
        maxLayers: Int = 10_000,
        maxGroupDepth: Int = 64,
        maxWorkingBytes: Int = 256 * 1024 * 1024,
        maxDecodedTiles: Int = 1_000_000,
        deadline: Date? = nil
    ) {
        self.maxDimension = maxDimension
        self.maxLayers = maxLayers
        self.maxGroupDepth = maxGroupDepth
        self.maxWorkingBytes = maxWorkingBytes
        self.maxDecodedTiles = maxDecodedTiles
        self.deadline = deadline
    }

    public static let `default` = Limits()
}
