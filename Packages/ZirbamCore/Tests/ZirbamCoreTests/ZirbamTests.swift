import XCTest
@testable import ZirbamCore

final class ZirbamTests: XCTestCase {
    func testVersionString() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "7"]
        XCTAssertEqual(Zirbam.versionString(info: info), "0.1.0 (7)")
    }

    func testVersionStringMissingInfo() {
        XCTAssertEqual(Zirbam.versionString(info: nil), "? (?)")
    }
}
