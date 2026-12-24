import XCTest

final class TripCalculationHistoryUITests: XCTestCase {
    private let tripID = "ui-outdoor-scenario-trip"
    private let outdoorSegmentID = "ui-outdoor-scenario-segment"
    private let subwaySegmentID = "ui-outdoor-scenario-subway"

    @MainActor
    func testSaveRelaunchPastRevisionReuseReconfirmAndDeleteOneHistory() {
        continueAfterFailure = false
        let storeID = UUID().uuidString
        let app = launchApp(storeID: storeID, reset: true)
        openDetail(in: app)
        calculateScenario(in: app)

        scrollToAndTap(element("trip-outdoor-scenario-save", in: app), in: app)
        XCTAssertTrue(element("trip-calculation-history-title", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("trip-calculation-history-detail", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["현재 구간으로 저장한 계산"].exists)
        XCTAssertEqual(historyRows(in: app).count, 1)
        attach(app, name: "저장한 관측소 계산 이력")
        scrollToAndTap(element("trip-calculation-history-close", in: app), in: app)

        relaunch(app, storeID: storeID)
        openDetail(in: app)
        openHistory(in: app)
        XCTAssertEqual(historyRows(in: app).count, 1)
        historyRows(in: app).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["현재 구간으로 저장한 계산"].waitForExistence(timeout: 5))
        let pm25 = element("trip-calculation-history-pm25", in: app)
        let pm10 = element("trip-calculation-history-pm10", in: app)
        bringFullyIntoViewport(pm10, in: app)
        let viewport = app.windows.firstMatch.frame.insetBy(dx: 8, dy: 110)
        XCTAssertTrue(viewport.contains(pm25.frame))
        XCTAssertTrue(viewport.contains(pm10.frame))
        XCTAssertTrue(pm25.label.contains("PM2.5"))
        XCTAssertTrue(pm25.label.contains("2.6 µg"))
        XCTAssertTrue(pm25.label.contains("20분"))
        XCTAssertTrue(pm10.label.contains("PM10"))
        XCTAssertTrue(pm10.label.contains("미산정"))
        XCTAssertTrue(pm10.label.contains("30분"))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        attach(app, name: "저장한 PM별 계산 결과")
        scrollToAndTap(element("trip-calculation-history-close", in: app), in: app)

        scrollToAndTap(element("trip-segments-open", in: app), in: app)
        XCTAssertTrue(element("trip-segment-editor", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-segment-delete-\(subwaySegmentID)", in: app), in: app)
        scrollToAndTap(element("trip-segment-save", in: app), in: app)
        XCTAssertTrue(element("trip-segment-close", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-segment-close", in: app), in: app)

        openDetail(in: app)
        openHistory(in: app)
        historyRows(in: app).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["구간 수정 전 계산"].waitForExistence(timeout: 5))
        attach(app, name: "구간 수정 전으로 구분한 과거 계산")
        scrollToAndTap(element("trip-calculation-history-close", in: app), in: app)

        loadReportAndReference(in: app)
        openHistory(in: app)
        historyRows(in: app).firstMatch.tap()
        scrollToAndTap(element("trip-calculation-history-reuse", in: app), in: app)
        XCTAssertTrue(element("trip-outdoor-scenario-age", in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(element("trip-outdoor-scenario-age", in: app).value as? String, "21")
        XCTAssertTrue(element("trip-outdoor-scenario-message", in: app).label.contains("다시 선택"))
        scrollToAndTap(element("trip-outdoor-scenario-calculate", in: app), in: app)
        XCTAssertTrue(element("trip-outdoor-scenario-message", in: app).label.contains("실외 구간을 선택"))
        XCTAssertTrue(element("trip-outdoor-scenario-message", in: app).label.contains("적용 가정을 확인"))

        completeScenarioInputs(in: app, ageAlreadyEntered: true)
        scrollToAndTap(element("trip-outdoor-scenario-save", in: app), in: app)
        XCTAssertTrue(waitForHistoryCount(2, in: app))

        let older = historyRows(in: app).element(boundBy: 1)
        scrollToAndTap(older, in: app)
        scrollToAndTap(element("trip-calculation-history-delete", in: app), in: app)
        scrollToAndTap(element("trip-calculation-history-delete-confirm", in: app), in: app)
        XCTAssertTrue(waitForHistoryCount(1, in: app))
        scrollToAndTap(element("trip-calculation-history-close", in: app), in: app)

        relaunch(app, storeID: storeID)
        openDetail(in: app)
        openHistory(in: app)
        XCTAssertEqual(historyRows(in: app).count, 1)
        attach(app, name: "재계산 저장과 개별 이력 삭제 후 상태")
        scrollToAndTap(element("trip-calculation-history-close", in: app), in: app)

        scrollToAndTap(element("trip-delete-\(tripID)", in: app), in: app)
        scrollToAndTap(element("trip-delete-confirm", in: app), in: app)
        XCTAssertTrue(element("trip-row-\(tripID)", in: app).waitForNonExistence(timeout: 8))
        XCTAssertFalse(element("trip-calculation-history-open", in: app).exists)
    }
}

private extension TripCalculationHistoryUITests {
    @MainActor
    func launchApp(storeID: String, reset: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        configure(app, storeID: storeID, reset: reset)
        app.launch()
        XCTAssertTrue(element("trip-row-\(tripID)", in: app).waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func relaunch(_ app: XCUIApplication, storeID: String) {
        app.terminate()
        configure(app, storeID: storeID, reset: false)
        app.launch()
        XCTAssertTrue(element("trip-row-\(tripID)", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func configure(_ app: XCUIApplication, storeID: String, reset: Bool) {
        app.launchArguments = [
            "--ui-testing",
            "--ui-location-stub",
            "--ui-test-outdoor-scenario",
            "--ui-test-public-observation-reference",
        ]
        if reset { app.launchArguments.append("--ui-test-reset-store") }
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
    }

    @MainActor
    func openDetail(in app: XCUIApplication) {
        scrollToAndTap(element("trip-row-\(tripID)", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    func openHistory(in app: XCUIApplication) {
        scrollToAndTap(element("trip-calculation-history-open", in: app), in: app)
        XCTAssertTrue(element("trip-calculation-history-title", in: app).waitForExistence(timeout: 8))
    }

    @MainActor
    func calculateScenario(in app: XCUIApplication) {
        loadReportAndReference(in: app)
        completeScenarioInputs(in: app, ageAlreadyEntered: false)
    }

    @MainActor
    func loadReportAndReference(in app: XCUIApplication) {
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 8))
        scrollToAndTap(element("trip-public-reference-load", in: app), in: app)
        XCTAssertTrue(element("trip-outdoor-scenario-title", in: app).waitForExistence(timeout: 8))
    }

    @MainActor
    func completeScenarioInputs(in app: XCUIApplication, ageAlreadyEntered: Bool) {
        scrollToAndTap(element("trip-outdoor-scenario-segment-\(outdoorSegmentID)", in: app), in: app)
        if !ageAlreadyEntered {
            let age = element("trip-outdoor-scenario-age", in: app)
            scrollToAndTap(age, in: app)
            age.typeText("21")
            let done = element("trip-outdoor-scenario-age-done", in: app)
            XCTAssertTrue(done.waitForExistence(timeout: 3))
            done.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        }
        let intensity = element("trip-outdoor-scenario-intensity", in: app)
        if !ageAlreadyEntered {
            scrollToAndTap(intensity, in: app)
            let moderate = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "중간"))
                .firstMatch
            XCTAssertTrue(moderate.waitForExistence(timeout: 3))
            moderate.tap()
        }
        scrollToAndTap(element("trip-outdoor-scenario-assumption-station", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-assumption-time", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-assumption-epa", in: app), in: app)
        scrollToAndTap(element("trip-outdoor-scenario-calculate", in: app), in: app)
        XCTAssertTrue(element("trip-outdoor-scenario-result", in: app).waitForExistence(timeout: 8))
    }

    @MainActor
    func historyRows(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "trip-calculation-history-row-")
        )
    }

    @MainActor
    func waitForHistoryCount(_ count: Int, in app: XCUIApplication) -> Bool {
        let predicate = NSPredicate { _, _ in self.historyRows(in: app).count == count }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: 8) == .completed
    }

    @MainActor
    func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<18 where !target.isHittable { scroll.swipeUp() }
        for _ in 0..<24 where !target.isHittable { scroll.swipeDown() }
        for _ in 0..<24 where !target.isHittable { scroll.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 5) && target.isHittable)
        target.tap()
    }

    @MainActor
    func bringFullyIntoViewport(_ target: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        let viewport = app.windows.firstMatch.frame.insetBy(dx: 8, dy: 110)
        for _ in 0..<24 where target.exists && target.frame.maxY > viewport.maxY {
            scroll.swipeUp()
        }
        for _ in 0..<24 where target.exists && target.frame.minY < viewport.minY {
            scroll.swipeDown()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(viewport.contains(target.frame))
    }

    @MainActor
    func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
