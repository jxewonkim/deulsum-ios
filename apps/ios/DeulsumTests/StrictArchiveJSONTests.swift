import Foundation
import XCTest
@testable import Deulsum

final class StrictArchiveJSONTests: XCTestCase {
    func testAcceptsEquivalentShapeDespiteFormattingKeyOrderAndEscapes() throws {
        let canonical = data(#"{"route":"a/b","items":[{"name":"one","value":1}],"enabled":true}"#)
        let archive = data("""
            { "enabled" : true, "items" : [ { "value" : 1.0, "name" : "one" } ],
              "route" : "a\\/b" }
            """)

        XCTAssertNoThrow(try StrictArchiveJSON.validate(archive, matchingShapeOf: canonical))
    }

    func testRejectsDuplicateKeysThatDecodeToTheSameString() {
        assertError(.duplicateKey, data(#"{"name":1,"\u006eame":2}"#))
    }

    func testRejectsNestedDuplicateKeys() {
        assertError(.duplicateKey, data(#"{"report":{"value":1,"value":2}}"#))
    }

    func testTreatsNormalizationDistinctKeysAsDistinctJSONKeys() throws {
        let composedThenDecomposed = data(#"{"\u00e9":1,"e\u0301":2}"#)
        let decomposedThenComposed = data(#"{"e\u0301":9,"\u00e9":8}"#)

        XCTAssertNoThrow(try StrictArchiveJSON.validateSyntaxAndBounds(composedThenDecomposed))
        XCTAssertNoThrow(try StrictArchiveJSON.validate(composedThenDecomposed, matchingShapeOf: decomposedThenComposed))
    }

    func testRejectsNormalizationDistinctKeysAsDifferentShapes() {
        assertError(.shapeMismatch, data(#"{"\u00e9":1}"#), canonical: data(#"{"e\u0301":2}"#))
    }

    func testDoesNotTreatBracesInsideEscapedStringsAsStructure() throws {
        let canonical = data(#"{"message":"x"}"#)
        let archive = data(#"{"message":"{ \"nested\": [1] }"}"#)

        XCTAssertNoThrow(try StrictArchiveJSON.validate(archive, matchingShapeOf: canonical))
    }

    func testRejectsUnknownAndMissingNestedKeys() {
        let canonical = data(#"{"report":{"id":1,"status":"ok"}}"#)
        assertError(.shapeMismatch, data(#"{"report":{"id":2,"status":"new","extra":false}}"#), canonical: canonical)
        assertError(.shapeMismatch, data(#"{"report":{"id":2}}"#), canonical: canonical)
    }

    func testRejectsArrayCountAndContainerScalarMismatches() {
        let canonical = data(#"{"items":[{"id":1},{"id":2}],"meta":{"active":true}}"#)
        assertError(.shapeMismatch, data(#"{"items":[{"id":1}],"meta":{"active":true}}"#), canonical: canonical)
        assertError(.shapeMismatch, data(#"{"items":{},"meta":true}"#), canonical: canonical)
        assertError(.shapeMismatch, data(#"{"items":[{"id":"1"},{"id":2}],"meta":{"active":true}}"#), canonical: canonical)
        assertError(.shapeMismatch, data(#"{"items":[{"id":1},{"id":2}],"meta":{"active":null}}"#), canonical: canonical)
    }

    func testRejectsMalformedAndTrailingJSON() {
        assertError(.invalidData, data(#"{"value":1"#))
        assertError(.invalidData, data(#"{"value":1} trailing"#))
        assertError(.invalidCanonicalData, data(#"{"value":1}"#), canonical: data(#"{"value":1"#))
        XCTAssertThrowsError(try StrictArchiveJSON.validateSyntaxAndBounds(data(#"{"value":1} trailing"#)))
    }

    func testRejectsByteAndNestingCapsForBothInputs() {
        let canonical = data(#"{"value":1}"#)
        let oversized = Data(repeating: 32, count: StrictArchiveJSON.maximumByteCount + 1)
        assertError(.dataTooLarge, oversized, canonical: canonical)
        assertError(.canonicalDataTooLarge, canonical, canonical: oversized)

        let tooDeep = data(String(repeating: "[", count: StrictArchiveJSON.maximumNestingDepth + 1)
            + "0" + String(repeating: "]", count: StrictArchiveJSON.maximumNestingDepth + 1))
        assertError(.nestingTooDeep, tooDeep, canonical: tooDeep)
        assertError(.canonicalNestingTooDeep, canonical, canonical: tooDeep)
    }

    private func assertError(
        _ expected: StrictArchiveJSON.ValidationError,
        _ archive: Data,
        canonical: Data = Data(#"{"value":1}"#.utf8),
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try StrictArchiveJSON.validate(archive, matchingShapeOf: canonical), file: file, line: line) { error in
            XCTAssertEqual(error as? StrictArchiveJSON.ValidationError, expected, file: file, line: line)
        }
    }

    private func data(_ string: String) -> Data {
        Data(string.utf8)
    }
}
