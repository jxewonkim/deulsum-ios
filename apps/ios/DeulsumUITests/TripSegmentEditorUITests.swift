import XCTest

final class TripSegmentEditorUITests: XCTestCase {
    private let seededTripID = "ui-segment-trip"
    private let seededSegmentID = "ui-segment-seed-confirmed"

    @MainActor
    func testSeededCrossMidnightTimelineSeparatesInputAndUnknownTime() {
        let app = launchSeededApp(storeID: UUID().uuidString, resetStore: true)
        openEditor(in: app)

        assertDescendantContains(
            "2026.09.10 23:50:00 – 09.11 00:20:00",
            in: element("trip-segment-summary", in: app)
        )
        assertContains("30분 0초", in: element("trip-segment-total-duration", in: app))
        let inputDuration = element("trip-segment-confirmed-duration", in: app)
        assertContains("10분 0초", in: inputDuration)
        assertContains(
            "환경 확인 시간 10분 0초",
            in: element("trip-segment-known-environment-duration", in: app)
        )
        assertContains(
            "활동 확인 시간 10분 0초",
            in: element("trip-segment-known-activity-duration", in: app)
        )
        assertContains("20분 0초", in: element("trip-segment-unknown-duration", in: app))

        let seededRow = element("trip-segment-row-\(seededSegmentID)", in: app)
        XCTAssertTrue(seededRow.waitForExistence(timeout: 5))
        assertDescendantContains("지하철 객차", in: seededRow)
        assertDescendantContains("탑승", in: seededRow)
        assertDescendantContains("합성 노선", in: seededRow)
        assertDescendantContains("합성 출발 → 합성 도착", in: seededRow)
        assertDescendantContains("환승 구간", in: seededRow)
        assertDescendantContains("사용자 확인", in: seededRow)

        let timelineRows = elements(withIdentifierPrefix: "trip-segment-timeline-", in: app)
        XCTAssertEqual(timelineRows.count, 3)
        XCTAssertEqual(elements(containingLabel: "미확인 시간", within: timelineRows).count, 2)
        XCTAssertEqual(elements(containingLabel: "사용자 확인", within: timelineRows).count, 1)
        XCTAssertTrue(
            element("trip-segment-dose-unavailable", in: app)
                .waitForExistence(timeout: 3)
        )
        assertContains(
            "흡입량 미산정 — 농도와 환기량 자료가 아직 연결되지 않았습니다.",
            in: element("trip-segment-dose-unavailable", in: app)
        )
        attachScreenshot(of: app, name: "Seeded cross-midnight segment timeline")
    }

    @MainActor
    func testUnknownUserRowWithSecondPrecisionPersistsThenCanBeDeleted() {
        let storeID = UUID().uuidString
        let app = launchSeededApp(storeID: storeID, resetStore: true)
        openEditor(in: app)

        scrollToAndTap(element("trip-segment-add", in: app), in: app)
        XCTAssertTrue(element("trip-segment-draft", in: app).waitForExistence(timeout: 3))
        assertContains("미확인", in: element("trip-segment-environment", in: app))
        assertContains("미확인", in: element("trip-segment-activity", in: app))

        incrementStepper("trip-segment-start-second", in: app)
        assertContains("초 1", in: element("trip-segment-start-second", in: app))
        scrollToAndTap(element("trip-segment-apply", in: app), in: app)
        XCTAssertTrue(waitFor(element("trip-segment-draft", in: app), toMatch: NSPredicate(format: "exists == false")))

        let inputDuration = element("trip-segment-confirmed-duration", in: app)
        assertContains("14분 59초", in: inputDuration)
        assertContains(
            "환경 확인 시간 10분 0초",
            in: element("trip-segment-known-environment-duration", in: app)
        )
        assertContains(
            "활동 확인 시간 10분 0초",
            in: element("trip-segment-known-activity-duration", in: app)
        )
        assertContains("15분 1초", in: element("trip-segment-unknown-duration", in: app))
        XCTAssertEqual(elements(withIdentifierPrefix: "trip-segment-row-", in: app).count, 2)

        saveChanges(in: app, expectedRevision: 2)
        attachScreenshot(of: app, name: "Unknown user row saved with second precision")

        relaunchSeededApp(app, storeID: storeID)
        openEditor(in: app)
        assertDescendantContains("저장한 수정 2회", in: element("trip-segment-summary", in: app))
        assertContains("14분 59초", in: element("trip-segment-confirmed-duration", in: app))
        XCTAssertEqual(elements(withIdentifierPrefix: "trip-segment-row-", in: app).count, 2)

        let generatedDelete = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier != %@",
                "trip-segment-delete-",
                "trip-segment-delete-\(seededSegmentID)"
            )
        ).firstMatch
        scrollToAndTap(generatedDelete, in: app)
        XCTAssertEqual(elements(withIdentifierPrefix: "trip-segment-row-", in: app).count, 1)
        assertContains("10분 0초", in: element("trip-segment-confirmed-duration", in: app))
        assertContains("20분 0초", in: element("trip-segment-unknown-duration", in: app))
        saveChanges(in: app, expectedRevision: 3)

        relaunchSeededApp(app, storeID: storeID)
        openEditor(in: app)
        XCTAssertTrue(element("trip-segment-row-\(seededSegmentID)", in: app).waitForExistence(timeout: 3))
        XCTAssertEqual(elements(withIdentifierPrefix: "trip-segment-row-", in: app).count, 1)
        assertContains("20분 0초", in: element("trip-segment-unknown-duration", in: app))
        attachScreenshot(of: app, name: "Added segment deletion persisted")
    }

    @MainActor
    func testEnvironmentOnlyEditPreservesActivityRouteStationsAndTransfer() {
        let storeID = UUID().uuidString
        let app = launchSeededApp(storeID: storeID, resetStore: true)
        openEditor(in: app)

        scrollToAndTap(element("trip-segment-edit-\(seededSegmentID)", in: app), in: app)
        XCTAssertTrue(element("trip-segment-draft", in: app).waitForExistence(timeout: 3))
        assertContains("탑승", in: element("trip-segment-activity", in: app))
        chooseMenuOption("실외", pickerIdentifier: "trip-segment-environment", in: app)
        assertContains("실외", in: element("trip-segment-environment", in: app))
        assertContains("탑승", in: element("trip-segment-activity", in: app))
        assertFieldValue("합성 노선", identifier: "trip-segment-line", in: app)
        assertFieldValue("합성 출발", identifier: "trip-segment-origin", in: app)
        assertFieldValue("합성 도착", identifier: "trip-segment-destination", in: app)
        assertContains("1", in: element("trip-segment-transfer", in: app))

        scrollToAndTap(element("trip-segment-apply", in: app), in: app)
        saveChanges(in: app, expectedRevision: 2)

        relaunchSeededApp(app, storeID: storeID)
        openEditor(in: app)
        let row = element("trip-segment-row-\(seededSegmentID)", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        assertDescendantContains("환경 · 실외", in: row)
        assertDescendantContains("활동 · 탑승", in: row)
        assertDescendantContains("합성 노선", in: row)
        assertDescendantContains("합성 출발 → 합성 도착", in: row)
        assertDescendantContains("환승 구간", in: row)
        attachScreenshot(of: app, name: "Environment edit preserved independent fields")
    }

    @MainActor
    private func launchSeededApp(storeID: String, resetStore: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        configure(app, storeID: storeID, resetStore: resetStore)
        app.launch()
        XCTAssertTrue(element("trip-row-\(seededTripID)", in: app).waitForExistence(timeout: 8))
        return app
    }

    @MainActor
    private func relaunchSeededApp(_ app: XCUIApplication, storeID: String) {
        app.terminate()
        configure(app, storeID: storeID, resetStore: false)
        app.launch()
        XCTAssertTrue(element("trip-row-\(seededTripID)", in: app).waitForExistence(timeout: 8))
    }

    @MainActor
    private func configure(_ app: XCUIApplication, storeID: String, resetStore: Bool) {
        app.launchArguments = ["--ui-testing", "--ui-location-stub", "--ui-test-seed-segments"]
        if resetStore {
            app.launchArguments.append("--ui-test-reset-store")
        }
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
    }

    @MainActor
    private func openEditor(in app: XCUIApplication) {
        scrollToAndTap(element("trip-row-\(seededTripID)", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 4))
        scrollToAndTap(element("trip-segments-open", in: app), in: app)
        XCTAssertTrue(element("trip-segment-editor", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("trip-segment-summary", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func saveChanges(in app: XCUIApplication, expectedRevision: Int) {
        let save = element("trip-segment-save", in: app)
        scrollToAndTap(save, in: app)
        XCTAssertTrue(
            waitFor(
                elementContainingLabel(
                    "저장한 수정 \(expectedRevision)회",
                    within: element("trip-segment-summary", in: app)
                ),
                toMatch: NSPredicate(format: "exists == true"),
                timeout: 8
            )
        )
        XCTAssertFalse(save.isEnabled)
    }

    @MainActor
    private func incrementStepper(_ identifier: String, in app: XCUIApplication) {
        let stepper = element(identifier, in: app)
        scrollIntoView(stepper, in: app)
        let titles = ["Increment", "증가"]
        for title in titles {
            let button = stepper.buttons[title]
            if button.exists && button.isHittable {
                button.tap()
                return
            }
        }
        let fallback = stepper.buttons.element(boundBy: 1)
        guard fallback.exists && fallback.isHittable else {
            XCTFail("Expected an increment button in \(identifier)")
            return
        }
        fallback.tap()
    }

    @MainActor
    private func chooseMenuOption(
        _ title: String,
        pickerIdentifier: String,
        in app: XCUIApplication
    ) {
        scrollToAndTap(element(pickerIdentifier, in: app), in: app)
        let option = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", title)
        ).firstMatch
        guard waitFor(option, toMatch: NSPredicate(format: "exists == true AND isHittable == true")) else {
            XCTFail("Expected menu option \(title)")
            return
        }
        option.tap()
    }

    @MainActor
    private func assertFieldValue(_ expected: String, identifier: String, in app: XCUIApplication) {
        let field = element(identifier, in: app)
        scrollIntoView(field, in: app)
        XCTAssertEqual(field.value as? String, expected)
    }

    @MainActor
    private func assertContains(
        _ expected: String,
        in target: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(target.waitForExistence(timeout: 3), file: file, line: line)
        XCTAssertTrue(
            accessibilityText(of: target).contains(expected),
            "Expected accessibility text for \(target.identifier) to contain \(expected); got \(accessibilityText(of: target))",
            file: file,
            line: line
        )
    }

    @MainActor
    private func assertDescendantContains(
        _ expected: String,
        in parent: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let target = elementContainingLabel(expected, within: parent)
        XCTAssertTrue(
            target.waitForExistence(timeout: 3),
            "Expected a descendant label containing \(expected)",
            file: file,
            line: line
        )
    }

    @MainActor
    private func elementContainingLabel(_ text: String, within parent: XCUIElement) -> XCUIElement {
        parent.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", text)
        ).firstMatch
    }

    @MainActor
    private func elements(
        containingLabel text: String,
        within query: XCUIElementQuery
    ) -> XCUIElementQuery {
        query.matching(NSPredicate(format: "label CONTAINS %@", text))
    }

    @MainActor
    private func accessibilityText(of element: XCUIElement) -> String {
        [element.label, element.value as? String]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    @MainActor
    private func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        guard waitFor(target, toMatch: NSPredicate(format: "exists == true AND isHittable == true")) else {
            XCTFail("Expected \(target.identifier) to become tappable")
            return
        }
        target.tap()
    }

    @MainActor
    private func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        guard target.waitForExistence(timeout: 4) else {
            XCTFail("Expected target to exist before scrolling")
            return
        }
        for _ in 0..<6 where !target.isHittable {
            app.swipeUp()
        }
    }

    @MainActor
    private func waitFor(
        _ element: XCUIElement,
        toMatch predicate: NSPredicate,
        timeout: TimeInterval = 5
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func elements(
        withIdentifierPrefix prefix: String,
        in app: XCUIApplication
    ) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        )
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
