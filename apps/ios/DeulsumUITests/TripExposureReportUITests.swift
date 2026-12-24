import XCTest

final class TripExposureReportUITests: XCTestCase {
    private let tripID = "ui-segment-trip"

    @MainActor
    func testCompletedTripReportShowsCoveragePMStatesDaysAndIntervals() {
        let app = launch(storeID: UUID().uuidString, reset: true)
        openReport(in: app)

        let coverage = element("trip-report-coverage", in: app)
        scrollIntoView(coverage, in: app)
        assertContains("전체 이동, 30분 0초", in: coverage)
        assertContains("구간 입력, 10분 0초", in: coverage)
        assertContains("구간 미입력, 20분 0초", in: coverage)
        let pm25 = element("trip-report-pm25", in: app)
        scrollIntoView(pm25, in: app)
        assertContains("PM2.5, 미산정", in: pm25)
        assertContains("산정 0초 / 전체 30분 0초", in: pm25)
        let pm10 = element("trip-report-pm10", in: app)
        scrollIntoView(pm10, in: app)
        assertContains("PM10, 미산정", in: pm10)
        attachScreenshot(of: app, name: "30 minute recorded trip report coverage")

        let secondDay = element("trip-report-day-2026-09-11", in: app)
        scrollIntoView(secondDay, in: app)
        assertContains("2026년 9월 11일", in: secondDay)
        assertContains("전체 20분 0초", in: secondDay)
        XCTAssertEqual(elements(withIdentifierPrefix: "trip-report-interval-", in: app).count, 3)
        let intervals = element("trip-report-intervals", in: app)
        scrollIntoView(intervals, in: app)
        XCTAssertTrue(elementContainingLabel("이동에 적용할 농도 자료가 연결되지 않았습니다", within: intervals).exists)
        XCTAssertTrue(elementContainingLabel("호흡량 산정 자료가 없습니다", within: intervals).exists)
        attachScreenshot(of: app, name: "Recorded trip daily and interval reasons")
    }

    @MainActor
    func testSavedSegmentEditAppearsOnlyAfterReportIsReopened() {
        let app = launch(storeID: UUID().uuidString, reset: true)
        openReport(in: app)
        let initialCoverage = element("trip-report-coverage", in: app)
        scrollIntoView(initialCoverage, in: app)
        assertContains("구간 입력, 10분 0초", in: initialCoverage)

        scrollToAndTap(element("trip-segments-open", in: app), in: app)
        XCTAssertTrue(element("trip-segment-editor", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-segment-add", in: app), in: app)
        incrementStepper("trip-segment-start-second", in: app)
        scrollToAndTap(element("trip-segment-apply", in: app), in: app)
        scrollToAndTap(element("trip-segment-save", in: app), in: app)
        XCTAssertTrue(element("trip-segment-summary", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(
            elementContainingLabel(
                "저장한 수정 2회",
                within: element("trip-segment-summary", in: app)
            ).waitForExistence(timeout: 5)
        )
        scrollToAndTap(element("trip-segment-close", in: app), in: app)

        scrollToAndTap(element("trip-row-\(tripID)", in: app), in: app)
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 5))
        let refreshedCoverage = element("trip-report-coverage", in: app)
        scrollIntoView(refreshedCoverage, in: app)
        assertContains("구간 입력, 14분 59초", in: refreshedCoverage)
        assertContains("구간 미입력, 15분 1초", in: refreshedCoverage)
    }
}

private extension TripExposureReportUITests {
    @MainActor
    func launch(storeID: String, reset: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-location-stub", "--ui-test-seed-segments"]
        if reset { app.launchArguments.append("--ui-test-reset-store") }
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
        app.launch()
        XCTAssertTrue(element("trip-row-\(tripID)", in: app).waitForExistence(timeout: 8))
        return app
    }

    @MainActor
    func openReport(in app: XCUIApplication) {
        scrollToAndTap(element("trip-row-\(tripID)", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 4))
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    func incrementStepper(_ identifier: String, in app: XCUIApplication) {
        let stepper = element(identifier, in: app)
        scrollIntoView(stepper, in: app)
        for title in ["Increment", "증가"] {
            let button = stepper.buttons[title]
            if button.exists && button.isHittable {
                button.tap()
                return
            }
        }
        let fallback = stepper.buttons.element(boundBy: 1)
        XCTAssertTrue(fallback.exists && fallback.isHittable)
        fallback.tap()
    }

    @MainActor
    func assertContains(
        _ expected: String,
        in target: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(target.waitForExistence(timeout: 4), file: file, line: line)
        let actual = [target.label, target.value as? String].compactMap { $0 }.joined(separator: " ")
        XCTAssertTrue(
            actual.contains(expected),
            "Expected \(target.identifier) to contain \(expected); got \(actual)",
            file: file,
            line: line
        )
    }

    @MainActor
    func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        XCTAssertTrue(target.exists && target.isHittable, "Expected \(target.identifier) to be tappable")
        target.tap()
    }

    @MainActor
    func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !target.exists || !target.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 4))
    }

    @MainActor
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func elementContainingLabel(_ text: String, within parent: XCUIElement) -> XCUIElement {
        parent.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", text)
        ).firstMatch
    }

    @MainActor
    func elements(withIdentifierPrefix prefix: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        )
    }

    @MainActor
    func attachScreenshot(of app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
