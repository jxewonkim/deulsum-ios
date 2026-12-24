import XCTest

final class TripOutdoorStationScenarioUITests: XCTestCase {
    private let tripID = "ui-outdoor-scenario-trip"

    @MainActor
    func testExplicitSyntheticStationScenarioKeepsLocalReportSeparateAndShowsPartialPMStates() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing",
            "--ui-location-stub",
            "--ui-test-reset-store",
            "--ui-test-outdoor-scenario",
            "--ui-test-public-observation-reference",
        ]
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = UUID().uuidString
        app.launch()

        scrollToAndTap(element("trip-row-\(tripID)", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 5))

        let localPM25 = element("trip-report-pm25", in: app)
        scrollIntoView(localPM25, in: app)
        XCTAssertTrue(localPM25.label.contains("PM2.5, 미산정"))
        XCTAssertTrue(localPM25.label.contains("산정 0초 / 전체 30분 0초"))
        XCTAssertFalse(localPM25.label.contains("µg"))

        scrollToAndTap(element("trip-public-reference-load", in: app), in: app)
        let title = element("trip-outdoor-scenario-title", in: app)
        scrollIntoView(title, in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "관측소 기반 계산")
        XCTAssertTrue(element("trip-outdoor-scenario-source", in: app).label.contains("UI 시험용 합성 관측"))

        scrollToAndTap(element("trip-outdoor-scenario-calculate", in: app), in: app)
        let unavailable = element("trip-outdoor-scenario-message", in: app)
        scrollIntoView(unavailable, in: app)
        XCTAssertTrue(unavailable.label.contains("적용할 실외 구간을 선택"))
        XCTAssertTrue(unavailable.label.contains("연령을 입력"))
        XCTAssertTrue(unavailable.label.contains("측정소 적용 가정"))

        scrollToAndTap(element("trip-outdoor-scenario-segment-ui-outdoor-scenario-segment", in: app), in: app)
        let age = element("trip-outdoor-scenario-age", in: app)
        scrollIntoView(age, in: app)
        age.tap()
        age.typeText("21")
        let ageDone = element("trip-outdoor-scenario-age-done", in: app)
        XCTAssertTrue(ageDone.waitForExistence(timeout: 3))
        ageDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        chooseModerateIntensity(in: app)
        scrollToAndTap(element("trip-outdoor-scenario-assumption-station", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-assumption-time", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-assumption-epa", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-calculate", in: app), in: app)

        let result = element("trip-outdoor-scenario-result", in: app)
        scrollIntoView(result, in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["합성 입력으로 계산한 시험 시나리오"].exists)

        let pm25 = element("trip-outdoor-scenario-pm25", in: app)
        scrollIntoView(pm25, in: app)
        XCTAssertTrue(pm25.label.contains("PM2.5"))
        XCTAssertTrue(pm25.label.contains("산정 가능한 구간 소계"))
        XCTAssertTrue(pm25.label.contains("2.6 µg"))
        XCTAssertTrue(pm25.label.contains("산정 20분 0초 / 전체 30분 0초"))

        let pm10 = element("trip-outdoor-scenario-pm10", in: app)
        scrollIntoView(pm10, in: app)
        XCTAssertTrue(pm10.label.contains("PM10"))
        XCTAssertTrue(pm10.label.contains("미산정"))
        XCTAssertTrue(pm10.label.contains("산정 0초 / 전체 30분 0초"))
        XCTAssertTrue(pm10.label.contains("원자료 값 없음"))
        XCTAssertFalse(pm10.label.contains("µg"))

        scrollFullyIntoVisibleFrame(pm25, in: app)
        XCTAssertTrue(visibleFrame(in: app).contains(pm10.frame))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "명시적 합성 관측소 기반 PM별 계산 결과"
        attachment.lifetime = .keepAlways
        add(attachment)

        let reasons = element("trip-outdoor-scenario-interval-reasons", in: app)
        scrollIntoView(reasons, in: app)
        XCTAssertTrue(reasons.label.contains("실외가 아닌 구간"))
        XCTAssertTrue(reasons.label.contains("원자료 값 없음"))
        let day = element("trip-outdoor-scenario-day-2026-09-11", in: app)
        scrollIntoView(day, in: app)
        XCTAssertTrue(day.label.contains("PM2.5"))
        XCTAssertTrue(day.label.contains("PM10"))
    }
}

private extension TripOutdoorStationScenarioUITests {
    @MainActor
    func chooseModerateIntensity(in app: XCUIApplication) {
        let picker = element("trip-outdoor-scenario-intensity", in: app)
        scrollToAndTap(picker, in: app)
        let option = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "중간"))
            .firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 3))
        option.tap()
    }

    @MainActor
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        XCTAssertTrue(target.exists && target.isHittable, "Expected \(target.identifier) to be tappable")
        target.tap()
    }

    @MainActor
    func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        if target.isHittable { return }
        for _ in 0..<12 where !target.isHittable {
            scrollView.swipeUp()
        }
        for _ in 0..<24 where !target.isHittable {
            scrollView.swipeDown()
        }
        for _ in 0..<24 where !target.isHittable {
            scrollView.swipeUp()
        }
        XCTAssertTrue(
            target.waitForExistence(timeout: 5) && target.isHittable,
            "Expected \(target.identifier) to be visible"
        )
    }

    @MainActor
    func scrollFullyIntoVisibleFrame(_ target: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        let viewport = visibleFrame(in: app)
        for _ in 0..<30 {
            guard target.exists else { break }
            if viewport.contains(target.frame) { return }
            if target.frame.minY < viewport.minY {
                shortDrag(in: scrollView, fromY: 0.45, toY: 0.62)
            } else {
                shortDrag(in: scrollView, fromY: 0.68, toY: 0.51)
            }
        }
        XCTAssertTrue(
            target.exists && viewport.contains(target.frame),
            "Expected \(target.identifier) frame \(target.frame) inside visible viewport \(viewport)"
        )
    }

    @MainActor
    func visibleFrame(in app: XCUIApplication) -> CGRect {
        app.windows.firstMatch.frame.insetBy(dx: 8, dy: 76)
    }

    @MainActor
    func shortDrag(in scrollView: XCUIElement, fromY: CGFloat, toY: CGFloat) {
        let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
        let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
        start.press(forDuration: 0.05, thenDragTo: end)
    }
}
