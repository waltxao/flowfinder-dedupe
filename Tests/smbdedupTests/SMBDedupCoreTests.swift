import XCTest
import SMBDedupCore

final class SMBDedupCoreTests: XCTestCase {
    func testAll() {
        for r in Verification.runAll() {
            XCTAssertTrue(r.passed, "\(r.name): \(r.detail)")
        }
    }
}
