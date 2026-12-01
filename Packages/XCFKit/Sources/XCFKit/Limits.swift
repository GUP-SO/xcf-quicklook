public struct Limits: Sendable {
    public var maxDimension = 262_144
    public var maxLayers = 10_000
    public var maxGroupDepth = 64
    public var maxWorkingBytes = 256 * 1024 * 1024

    public init(
        maxDimension: Int = 262_144,
        maxLayers: Int = 10_000,
        maxGroupDepth: Int = 64,
        maxWorkingBytes: Int = 256 * 1024 * 1024
    ) {
        self.maxDimension = maxDimension
        self.maxLayers = maxLayers
        self.maxGroupDepth = maxGroupDepth
        self.maxWorkingBytes = maxWorkingBytes
    }

    public static let `default` = Limits()
}
