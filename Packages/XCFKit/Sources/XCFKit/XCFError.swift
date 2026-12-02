public enum XCFError: Error, Equatable {
    case notXCF
    case truncated
    case invalidOffset(Int)
    case unsupportedVersion(Int)
    case unsupportedCompression(Int)
    case unsupportedPrecision(Int)
    case limitExceeded(String)
    case corrupt(String)
}
