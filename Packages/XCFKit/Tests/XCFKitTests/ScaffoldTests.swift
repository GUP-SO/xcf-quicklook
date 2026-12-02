import XCTest
@testable import XCFKit

final class ScaffoldTests: XCTestCase {
    func testErrorEquatable() {
        XCTAssertEqual(XCFError.truncated, .truncated)
        XCTAssertNotEqual(XCFError.invalidOffset(1), .invalidOffset(2))
    }
}
