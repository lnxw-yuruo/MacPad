#if canImport(XCTest) && !CORE_STANDALONE
import XCTest
@testable import MacPad
final class CoreTests: XCTestCase {
    func testCoreContracts() throws { try runCoreAssertions() }
}
#endif
