import XCTest

final class ExposureSummaryUITests: XCTestCase {
    @MainActor
    func testPartialSyntheticScenarioExplainsCoverageAndMissingPM10() {
        let app = XCUIApplication()
        app.launch()
        openDemo(in: app)

        XCTAssertTrue(element("demo-banner", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["합성 데이터 데모"].exists)
        XCTAssertTrue(element("pm25-card", in: app).exists)
        XCTAssertEqual(element("pm25-dose", in: app).label, "16.00 µg")
        XCTAssertEqual(element("pm25-coverage", in: app).label, "일부 산정")
        XCTAssertTrue(app.staticTexts["산정 가능한 구간의 소계"].exists)
        XCTAssertTrue(element("pm10-card", in: app).exists)
        XCTAssertEqual(element("pm10-dose", in: app).label, "산정 자료 부족")
        XCTAssertEqual(element("pm10-coverage", in: app).label, "미산정")
    }

    @MainActor
    func testZeroAndNoDataScenariosKeepZeroSeparateFromMissing() {
        let app = XCUIApplication()
        app.launch()
        openDemo(in: app)
        selectScenario("유효한 0", in: app)

        XCTAssertEqual(element("pm25-dose", in: app).label, "0.00 µg")
        XCTAssertEqual(element("pm25-coverage", in: app).label, "전체 산정")
        XCTAssertEqual(element("pm10-dose", in: app).label, "산정 자료 부족")
        XCTAssertEqual(element("pm10-coverage", in: app).label, "미산정")

        selectScenario("전 구간 미산정", in: app)

        XCTAssertEqual(element("pm25-dose", in: app).label, "산정 자료 부족")
        XCTAssertEqual(element("pm25-coverage", in: app).label, "미산정")
        XCTAssertEqual(element("pm10-dose", in: app).label, "산정 자료 부족")
        XCTAssertEqual(element("pm10-coverage", in: app).label, "미산정")
    }

    @MainActor
    private func selectScenario(_ title: String, in app: XCUIApplication) {
        let picker = element("scenario-picker", in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()

        let option = app.buttons[title]
        XCTAssertTrue(option.waitForExistence(timeout: 2))
        option.tap()
        XCTAssertTrue(element("pm25-dose", in: app).waitForExistence(timeout: 2))
    }

    @MainActor
    private func openDemo(in app: XCUIApplication) {
        let tab = app.tabBars.buttons["데모"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }
}
