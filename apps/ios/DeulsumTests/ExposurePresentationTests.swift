import XCTest
@testable import Deulsum

final class ExposurePresentationTests: XCTestCase {
    func testZeroDoseIsNotPresentedAsMissing() {
        XCTAssertEqual(ExposurePresentation.doseText(0), "0.00 µg")
        XCTAssertEqual(ExposurePresentation.doseText(nil), "산정 자료 부족")
    }

    func testDurationIncludesSecondsWhenNeeded() {
        XCTAssertEqual(ExposurePresentation.durationText(0), "0초")
        XCTAssertEqual(ExposurePresentation.durationText(90), "1분 30초")
        XCTAssertEqual(ExposurePresentation.durationText(3_900), "1시간 5분")
    }
}
