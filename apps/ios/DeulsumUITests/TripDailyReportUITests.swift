import XCTest

final class TripDailyReportUITests: XCTestCase {
    private let primaryTripID = "ui-daily-report-primary"
    private let overlapTripID = "ui-daily-report-overlap"

    @MainActor
    func testExplicitHistorySelectionBuildsDailyReportAfterDateNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing",
            "--ui-location-stub",
            "--ui-test-reset-store",
            "--ui-test-daily-report",
        ]
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = UUID().uuidString
        app.launch()

        XCTAssertTrue(element("trip-row-\(primaryTripID)", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element("trip-row-\(overlapTripID)", in: app).exists)
        scrollToAndTap(element("trip-daily-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-daily-report-title", in: app).waitForExistence(timeout: 8))
        waitForReady(in: app)

        XCTAssertTrue(element("trip-daily-report-recorded", in: app).label.contains("40분 0초"))
        XCTAssertTrue(element("trip-daily-report-overlap", in: app).label.contains("10분 0초"))
        XCTAssertTrue(element("trip-daily-report-dose-title", in: app).label.contains("추정 흡입량"))
        XCTAssertTrue(element("trip-daily-report-status-\(primaryTripID)", in: app).label.contains("선택하지 않아 미산정"))
        let initialOverlapStatus = element("trip-daily-report-status-\(overlapTripID)", in: app)
        scrollIntoView(initialOverlapStatus, in: app)
        XCTAssertTrue(initialOverlapStatus.label.contains("선택하지 않아 미산정"))
        let unselectedPM25 = element("trip-daily-report-pm25", in: app)
        bringFullyIntoViewport(unselectedPM25, in: app)
        XCTAssertTrue(unselectedPM25.label.contains("산정 결과 없음"))
        XCTAssertTrue(unselectedPM25.label.contains("산정 0초 / 기록 40분 0초"))
        attach(app, name: "계산을 자동 선택하지 않은 하루 이동 리포트")

        scrollToAndTap(element("trip-daily-report-date-next", in: app), in: app)
        XCTAssertTrue(element("trip-daily-report-empty", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("trip-daily-report-empty", in: app).label.contains("완료된 이동이 없습니다"))
        scrollToAndTap(element("trip-daily-report-date-previous", in: app), in: app)
        waitForReady(in: app)
        XCTAssertTrue(element("trip-daily-report-status-\(primaryTripID)", in: app).waitForExistence(timeout: 8))

        scrollToAndTap(element("trip-daily-report-select-\(primaryTripID)", in: app), in: app)
        let option = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@",
                "trip-daily-report-option-\(primaryTripID)-"
            )
        ).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        waitForReady(in: app)

        let pm25 = element("trip-daily-report-pm25", in: app)
        let pm10 = element("trip-daily-report-pm10", in: app)
        bringFullyIntoViewport(pm10, in: app)
        let viewport = visibleFrame(in: app)
        XCTAssertTrue(viewport.contains(pm25.frame))
        XCTAssertTrue(viewport.contains(pm10.frame))
        XCTAssertTrue(pm25.label.contains("산정 가능한 구간의 소계"))
        XCTAssertTrue(pm25.label.contains("2.6 µg"))
        XCTAssertTrue(pm25.label.contains("산정 20분 0초 / 기록 40분 0초"))
        XCTAssertTrue(pm10.label.contains("산정 결과 없음"))
        XCTAssertTrue(pm10.label.contains("산정 0초 / 기록 40분 0초"))
        XCTAssertFalse(pm10.label.contains("µg"))
        attach(app, name: "겹친 시간을 제외한 PM별 하루 추정 흡입량")

        let tripPM25 = element("trip-daily-report-trip-pm25-\(primaryTripID)", in: app)
        scrollIntoView(tripPM25, in: app)
        XCTAssertTrue(tripPM25.label.contains("산정 20분 0초 / 기록 30분 0초"))
        XCTAssertTrue(tripPM25.label.contains("전체 합계 기여도 100%"))
        let overlapStatus = element("trip-daily-report-status-\(overlapTripID)", in: app)
        scrollIntoView(overlapStatus, in: app)
        XCTAssertTrue(overlapStatus.label.contains("선택하지 않아 미산정"))

        let provenance = element("trip-daily-report-provenance-\(primaryTripID)", in: app)
        scrollToAndTap(provenance, in: app)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "합성 시험 관측")
        ).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "원 관측 의미 검증 대기")
        ).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "outdoor_station_scenario_v1")
        ).firstMatch.exists)

        let overlap = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "trip-daily-report-interval-",
                "2개가 겹쳐 미산정"
            )
        ).firstMatch
        scrollIntoView(overlap, in: app)
        XCTAssertTrue(overlap.label.contains("2개가 겹쳐 미산정"))
    }

    @MainActor
    private func waitForReady(in app: XCUIApplication) {
        XCTAssertTrue(element("trip-daily-report-scope", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("trip-daily-report-loading", in: app).waitForNonExistence(timeout: 8))
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        XCTAssertTrue(target.exists && target.isHittable, "Expected \(target.identifier) to be tappable")
        target.tap()
    }

    @MainActor
    private func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        if target.isHittable { return }
        for _ in 0..<20 where !target.isHittable { scroll.swipeUp() }
        for _ in 0..<30 where !target.isHittable { scroll.swipeDown() }
        for _ in 0..<30 where !target.isHittable { scroll.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 5) && target.isHittable)
    }

    @MainActor
    private func bringFullyIntoViewport(_ target: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        let viewport = visibleFrame(in: app)
        for _ in 0..<30 {
            guard target.exists else { break }
            if viewport.contains(target.frame) { return }
            if target.frame.minY < viewport.minY {
                shortDrag(in: scroll, fromY: 0.45, toY: 0.62)
            } else {
                shortDrag(in: scroll, fromY: 0.68, toY: 0.51)
            }
        }
        XCTAssertTrue(target.exists && viewport.contains(target.frame))
    }

    @MainActor
    private func visibleFrame(in app: XCUIApplication) -> CGRect {
        app.windows.firstMatch.frame.insetBy(dx: 8, dy: 90)
    }

    @MainActor
    private func shortDrag(in scroll: XCUIElement, fromY: CGFloat, toY: CGFloat) {
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    @MainActor
    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
