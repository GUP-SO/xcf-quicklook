public struct Limits: Sendable {
    public var maxDimension = 262_144
    public var maxLayers = 10_000
    public var maxGroupDepth = 64
    public var maxWorkingBytes = 256 * 1024 * 1024

    public init() {}

    public static let `default` = Limits()
}
