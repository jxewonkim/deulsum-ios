import XCTest

final class TripRouteTemplateUITests: XCTestCase {
    private let sourceTripID = "ui-segment-trip"
    private let targetTripID = "ui-route-target-trip"
    private let templateName = "평일 합성 경로"

    @MainActor
    func testRouteTemplateCanBeAppliedSavedRelaunchedAndDeletedWithoutRemovingTripSegments() {
        let storeID = UUID().uuidString
        let app = launchSeededApp(storeID: storeID, resetStore: true)

        openEditor(for: sourceTripID, in: app)
        openRouteTemplates(in: app)
        enterTemplateName(templateName, in: app)
        scrollToAndTap(element("trip-route-template-create", in: app), in: app)

        let createdTemplate = firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
        XCTAssertTrue(createdTemplate.waitForExistence(timeout: 5))
        assertDescendantContains(templateName, in: createdTemplate)
        attachScreenshot(of: app, name: "Registered synthetic route template")

        closeRouteTemplatesAndReturnToTripList(in: app)
        openEditor(for: targetTripID, in: app)
        openRouteTemplates(in: app)

        scrollToAndTap(
            firstElement(withIdentifierPrefix: "trip-route-template-apply-", in: app),
            in: app
        )
        scrollToAndTap(element("trip-route-template-apply-confirm", in: app), in: app)

        let importNotice = element("trip-route-template-import-notice", in: app)
        XCTAssertTrue(importNotice.waitForExistence(timeout: 5))
        assertContains(
            "반복 경로에서 불러온 초안 · 시간을 확인한 뒤 저장해 주세요.",
            in: importNotice
        )
        assertImportedSegment(in: app)
        attachScreenshot(of: app, name: "Imported route template draft before explicit save")

        saveChanges(in: app, expectedRevision: 1)
        XCTAssertTrue(
            waitFor(
                importNotice,
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 5
            )
        )

        relaunchSeededApp(app, storeID: storeID)
        openEditor(for: targetTripID, in: app)
        assertImportedSegment(in: app)
        XCTAssertFalse(element("trip-route-template-import-notice", in: app).exists)

        openRouteTemplates(in: app)
        let persistedTemplate = firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
        XCTAssertTrue(persistedTemplate.waitForExistence(timeout: 5))
        assertDescendantContains(templateName, in: persistedTemplate)
        scrollToAndTap(
            firstElement(withIdentifierPrefix: "trip-route-template-delete-", in: app),
            in: app
        )
        scrollToAndTap(element("trip-route-template-delete-confirm", in: app), in: app)
        XCTAssertTrue(
            waitFor(
                persistedTemplate,
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 5
            )
        )

        relaunchSeededApp(app, storeID: storeID)
        openEditor(for: targetTripID, in: app)
        assertImportedSegment(in: app)
        openRouteTemplates(in: app)
        XCTAssertFalse(
            firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
                .waitForExistence(timeout: 2)
        )
        attachScreenshot(of: app, name: "Deleted route template preserved saved trip segments")

        closeRouteTemplatesAndReturnToTripList(in: app)
        deleteTrip(targetTripID, in: app)
        deleteTrip(sourceTripID, in: app)
        assertEmptyTripListCanPurgeAllArtifacts(in: app)
    }

    @MainActor
    func testTemplateOnlyStoreCanBePurgedFromEmptyTripList() {
        let storeID = UUID().uuidString
        let app = launchSeededApp(storeID: storeID, resetStore: true)

        openEditor(for: sourceTripID, in: app)
        openRouteTemplates(in: app)
        enterTemplateName(templateName, in: app)
        scrollToAndTap(element("trip-route-template-create", in: app), in: app)
        XCTAssertTrue(
            firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
                .waitForExistence(timeout: 5)
        )

        closeRouteTemplatesAndReturnToTripList(in: app)
        deleteTrip(targetTripID, in: app)
        deleteTrip(sourceTripID, in: app)

        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("trip-delete-all", in: app).waitForExistence(timeout: 5))
        openRouteTemplates(in: app)
        XCTAssertTrue(
            firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
                .waitForExistence(timeout: 5)
        )
        scrollToAndTap(element("trip-route-template-close", in: app), in: app)
        XCTAssertTrue(element("trip-delete-all", in: app).waitForExistence(timeout: 5))
        attachScreenshot(of: app, name: "Empty trip list can purge saved route templates")

        assertEmptyTripListCanPurgeAllArtifacts(in: app)
        relaunchWithoutSeed(app, storeID: storeID)
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 5))
        openRouteTemplates(in: app)
        XCTAssertFalse(
            firstElement(withIdentifierPrefix: "trip-route-template-row-", in: app)
                .waitForExistence(timeout: 2)
        )
    }

    @MainActor
    private func launchSeededApp(storeID: String, resetStore: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        configure(app, storeID: storeID, resetStore: resetStore)
        app.launch()
        XCTAssertTrue(element("trip-row-\(sourceTripID)", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("trip-row-\(targetTripID)", in: app).waitForExistence(timeout: 8))
        return app
    }

    @MainActor
    private func relaunchSeededApp(_ app: XCUIApplication, storeID: String) {
        app.terminate()
        configure(app, storeID: storeID, resetStore: false)
        app.launch()
        XCTAssertTrue(element("trip-row-\(sourceTripID)", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("trip-row-\(targetTripID)", in: app).waitForExistence(timeout: 8))
    }

    @MainActor
    private func relaunchWithoutSeed(_ app: XCUIApplication, storeID: String) {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-location-stub"]
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
        app.launch()
    }

    @MainActor
    private func configure(_ app: XCUIApplication, storeID: String, resetStore: Bool) {
        app.launchArguments = [
            "--ui-testing",
            "--ui-location-stub",
            "--ui-test-seed-route-templates"
        ]
        if resetStore {
            app.launchArguments.append("--ui-test-reset-store")
        }
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
    }

    @MainActor
    private func openEditor(for tripID: String, in app: XCUIApplication) {
        scrollToAndTap(element("trip-row-\(tripID)", in: app), in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 4))
        scrollToAndTap(element("trip-segments-open", in: app), in: app)
        XCTAssertTrue(element("trip-segment-editor", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("trip-segment-summary", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func openRouteTemplates(in app: XCUIApplication) {
        scrollToAndTap(element("trip-route-templates-open", in: app), in: app)
        XCTAssertTrue(element("trip-route-template-screen", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func closeRouteTemplatesAndReturnToTripList(in app: XCUIApplication) {
        scrollToAndTap(element("trip-route-template-close", in: app), in: app)
        XCTAssertTrue(
            waitFor(
                element("trip-route-template-screen", in: app),
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 5
            )
        )
        scrollToAndTap(element("trip-segment-close", in: app), in: app)
        XCTAssertTrue(
            waitFor(
                element("trip-segment-editor", in: app),
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 5
            )
        )
        XCTAssertTrue(element("trip-row-\(targetTripID)", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func deleteTrip(_ tripID: String, in app: XCUIApplication) {
        let row = element("trip-row-\(tripID)", in: app)
        scrollToAndTap(row, in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 4))
        scrollToAndTap(element("trip-delete-\(tripID)", in: app), in: app)
        scrollToAndTap(element("trip-delete-confirm", in: app), in: app)
        XCTAssertTrue(
            waitFor(
                row,
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 5
            )
        )
    }

    @MainActor
    private func assertEmptyTripListCanPurgeAllArtifacts(in app: XCUIApplication) {
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 5))
        scrollToAndTap(element("trip-delete-all", in: app), in: app)
        let purge = element("trip-delete-all-confirm", in: app)
        XCTAssertTrue(
            waitFor(
                purge,
                toMatch: NSPredicate(format: "exists == true AND isHittable == true"),
                timeout: 5
            )
        )
        purge.tap()
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 5))
    }

    @MainActor
    private func enterTemplateName(_ name: String, in app: XCUIApplication) {
        let field = element("trip-route-template-name", in: app)
        scrollIntoView(field, in: app)
        XCTAssertTrue(
            waitFor(
                field,
                toMatch: NSPredicate(format: "exists == true AND isHittable == true"),
                timeout: 5
            )
        )
        field.tap()
        field.typeText(name)
        dismissKeyboard(in: app)
    }

    @MainActor
    private func dismissKeyboard(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.waitForExistence(timeout: 2) else { return }
        for title in ["완료", "Done", "return", "Return"] {
            let button = app.keyboards.buttons[title]
            if button.exists && button.isHittable {
                button.tap()
                return
            }
        }
        app.swipeDown()
        XCTAssertTrue(
            waitFor(
                app.keyboards.firstMatch,
                toMatch: NSPredicate(format: "exists == false"),
                timeout: 3
            )
        )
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
    private func assertImportedSegment(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let row = firstElement(withIdentifierPrefix: "trip-segment-row-", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), file: file, line: line)
        assertDescendantContains("9/12 07:05:00", in: row, file: file, line: line)
        assertDescendantContains("9/12 07:15:00", in: row, file: file, line: line)
        assertDescendantContains("지하철 객차", in: row, file: file, line: line)
        assertDescendantContains("탑승", in: row, file: file, line: line)
        assertDescendantContains("합성 노선", in: row, file: file, line: line)
        assertDescendantContains("합성 출발 → 합성 도착", in: row, file: file, line: line)
        assertDescendantContains("환승 구간", in: row, file: file, line: line)
        assertContains(
            "10분 0초",
            in: element("trip-segment-confirmed-duration", in: app),
            file: file,
            line: line
        )
        assertContains(
            "20분 0초",
            in: element("trip-segment-unknown-duration", in: app),
            file: file,
            line: line
        )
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
    private func accessibilityText(of element: XCUIElement) -> String {
        [element.label, element.value as? String]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    @MainActor
    private func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        scrollIntoView(target, in: app)
        guard waitFor(
            target,
            toMatch: NSPredicate(format: "exists == true AND isHittable == true"),
            timeout: 5
        ) else {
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
        timeout: TimeInterval
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func labeled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", label)
        ).firstMatch
    }

    @MainActor
    private func firstElement(
        withIdentifierPrefix prefix: String,
        in app: XCUIApplication
    ) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        ).firstMatch
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
