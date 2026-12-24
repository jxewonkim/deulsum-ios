import XCTest

final class TripPublicObservationReferenceUITests: XCTestCase {
    @MainActor
    func testExplicitSyntheticReferenceShowsSourceZeroMissingAndKeepsReportUncalculated() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing",
            "--ui-location-stub",
            "--ui-test-reset-store",
            "--ui-test-seed-segments",
            "--ui-test-public-observation-reference",
        ]
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = UUID().uuidString
        app.launch()

        scrollToAndTap(element("trip-row-ui-segment-trip", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 5))

        let pm25Report = element("trip-report-pm25", in: app)
        scrollIntoView(pm25Report, in: app)
        XCTAssertTrue(pm25Report.label.contains("PM2.5, 미산정"))
        XCTAssertFalse(pm25Report.label.contains("µg"))

        let load = element("trip-public-reference-load", in: app)
        scrollToAndTap(load, in: app)
        let source = element("trip-public-reference-source", in: app)
        scrollIntoView(source, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(source.label.contains("UI 시험용 합성 관측"))

        let range = element("trip-public-reference-range", in: app)
        XCTAssertTrue(range.label.contains("조회 시간범위"))
        XCTAssertTrue(range.label.contains("2026-09-10T14:50:00.000Z"))
        XCTAssertTrue(range.label.contains("2026-09-10T16:20:00.000Z"))

        let pm25 = element(withPrefix: "trip-public-reference-item-ui-test-pm25", in: app)
        scrollIntoView(pm25, in: app)
        XCTAssertTrue(pm25.label.contains("PM2.5"))
        XCTAssertTrue(pm25.label.contains("0 µg/m³"))
        XCTAssertTrue(pm25.label.contains("원 표시시각: 2026-09-11 00:00"))

        let pm10 = element(withPrefix: "trip-public-reference-item-ui-test-pm10", in: app)
        scrollIntoView(pm10, in: app)
        XCTAssertTrue(pm10.label.contains("PM10"))
        XCTAssertTrue(pm10.label.contains("자료 없음"))
        XCTAssertFalse(pm10.label.contains("0 µg/m³"))
        XCTAssertTrue(app.staticTexts["현재 위치나 이동 경로의 대표 측정소로 확정한 것은 아닙니다."].exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "격리 합성 실외 관측 참고 화면"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension TripPublicObservationReferenceUITests {
    @MainActor
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func element(withPrefix prefix: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .firstMatch
    }

    @MainActor
    func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        XCTAssertTrue(target.exists && target.isHittable)
        target.tap()
    }

    @MainActor
    func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        for _ in 0..<12 where !target.isHittable {
            scrollView.swipeUp()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
    }
}
