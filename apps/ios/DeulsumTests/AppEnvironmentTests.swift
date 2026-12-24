import Foundation
import XCTest
@testable import Deulsum

@MainActor
final class AppEnvironmentTests: XCTestCase {
    func testUITestStorePathAcceptsOnlyDefaultOrUUIDDirectChildren() throws {
        let applicationSupport = URL(fileURLWithPath: "/tmp/synthetic-application-support")
        let testRoot = applicationSupport
            .appendingPathComponent("DeulsumUITests", isDirectory: true)
            .standardizedFileURL

        let implicitDefault = try AppEnvironment.uiTestStoreDirectory(
            applicationSupport: applicationSupport,
            rawID: nil
        )
        let explicitDefault = try AppEnvironment.uiTestStoreDirectory(
            applicationSupport: applicationSupport,
            rawID: "default"
        )
        XCTAssertEqual(implicitDefault, testRoot.appendingPathComponent("default", isDirectory: true))
        XCTAssertEqual(explicitDefault, implicitDefault)

        let uuid = "65C893D2-BA79-4FB3-8D77-7D64E755FEE0"
        let uuidDirectory = try AppEnvironment.uiTestStoreDirectory(
            applicationSupport: applicationSupport,
            rawID: uuid
        )
        XCTAssertEqual(uuidDirectory.deletingLastPathComponent(), testRoot)
        XCTAssertEqual(uuidDirectory.lastPathComponent, uuid.lowercased())
    }

    func testUITestStorePathRejectsTraversalAndNonUUIDValues() {
        let applicationSupport = URL(fileURLWithPath: "/tmp/synthetic-application-support")
        for invalid in ["", ".", "..", "../Deulsum", "nested/value", "not-a-uuid"] {
            XCTAssertThrowsError(
                try AppEnvironment.uiTestStoreDirectory(
                    applicationSupport: applicationSupport,
                    rawID: invalid
                ),
                "Expected rejection for \(invalid.debugDescription)"
            )
        }
    }
}
