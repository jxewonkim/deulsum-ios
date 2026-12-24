import CoreLocation
import XCTest

final class TripRecordingUITests: XCTestCase {
    private enum LocationMode {
        case stub
        case core

        var launchArgument: String {
            switch self {
            case .stub: "--ui-location-stub"
            case .core: "--ui-location-core"
            }
        }
    }

    @MainActor
    func testManualTripShowsUncalculatedDoseAndCanBeDeletedIndividually() {
        let app = launchIsolatedApp()

        tap("trip-start-manual", in: app)

        XCTAssertTrue(element("trip-end", in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(element("trip-sample-count", in: app).label, "위치 표본 없음")
        XCTAssertTrue(labeled("UI 시험", in: app).waitForExistence(timeout: 2))

        tap("trip-end", in: app)
        let row = firstTripRow(in: app)
        XCTAssertTrue(waitFor(row, toMatch: NSPredicate(format: "exists == true AND isHittable == true")))
        row.tap()

        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 3))
        scrollToAndTap(element("trip-report-open", in: app), in: app)
        XCTAssertTrue(element("trip-report-ready", in: app).waitForExistence(timeout: 5))

        let pm25 = element("trip-report-pm25", in: app)
        XCTAssertTrue(
            waitFor(
                pm25,
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@",
                    "PM2.5, 미산정",
                    "산정 0초 / 전체"
                )
            )
        )
        XCTAssertFalse(pm25.label.contains("µg"), "미산정 PM2.5에 질량값을 표시하면 안 됩니다.")

        let pm10 = element("trip-report-pm10", in: app)
        XCTAssertTrue(
            waitFor(
                pm10,
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@",
                    "PM10, 미산정",
                    "산정 0초 / 전체"
                )
            )
        )
        XCTAssertFalse(pm10.label.contains("µg"), "미산정 PM10에 질량값을 표시하면 안 됩니다.")
        XCTAssertTrue(labeled("UI 시험", in: app).exists)
        XCTAssertTrue(labeled("없음", in: app).exists)

        let deleteButton = firstElement(withIdentifierPrefix: "trip-delete-trip-", in: app)
        scrollToAndTap(deleteButton, in: app)
        tap("trip-delete-confirm", in: app)

        XCTAssertTrue(waitFor(row, toMatch: NSPredicate(format: "exists == false")))
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 3))
    }

    @MainActor
    func testDeleteAllRemovesEveryCompletedTrip() {
        let app = launchIsolatedApp()

        completeManualTrip(in: app)
        completeManualTrip(in: app)

        let rows = tripRows(in: app)
        XCTAssertEqual(rows.count, 2)

        tap("trip-delete-all", in: app)
        tapDeleteAllConfirmation(in: app)

        XCTAssertTrue(waitFor(rows.firstMatch, toMatch: NSPredicate(format: "exists == false")))
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 3))
    }

    @MainActor
    func testDeleteAllDoesNotReseedRecordsWhenTheSameStoreRelaunches() {
        let storeID = UUID().uuidString
        let app = XCUIApplication()
        configure(app, storeID: storeID, resetStore: true, locationMode: .stub)
        app.launchArguments.append("--ui-test-daily-report")
        app.launch()

        let primary = element("trip-row-ui-daily-report-primary", in: app)
        let overlap = element("trip-row-ui-daily-report-overlap", in: app)
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertTrue(overlap.exists)

        scrollToAndTap(element("trip-delete-all", in: app), in: app)
        let confirmation = app.staticTexts[
            "이동 기록, 구간, 저장한 계산 이력과 반복 경로가 모두 삭제됩니다. 삭제한 내용은 되돌릴 수 없습니다."
        ]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        attachScreenshot(of: app, name: "D16 delete-all scope confirmation")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        )
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(primary.exists)
        XCTAssertTrue(overlap.exists)

        scrollToAndTap(element("trip-delete-all", in: app), in: app)
        tapDeleteAllConfirmation(in: app)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8))
        XCTAssertTrue(overlap.waitForNonExistence(timeout: 2))
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 3))

        app.terminate()
        configure(app, storeID: storeID, resetStore: false, locationMode: .stub)
        app.launch()

        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 8))
        XCTAssertFalse(primary.exists)
        XCTAssertFalse(overlap.exists)
        XCTAssertFalse(
            firstElement(withIdentifierPrefix: "trip-row-", in: app)
                .waitForExistence(timeout: 2)
        )
        scrollToAndTap(element("trip-daily-report-open", in: app), in: app)
        let emptyDailyReport = element("trip-daily-report-empty", in: app)
        XCTAssertTrue(emptyDailyReport.waitForExistence(timeout: 8))
        for _ in 0..<4 where !emptyDailyReport.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(
            waitFor(
                emptyDailyReport,
                toMatch: NSPredicate(format: "exists == true AND isHittable == true")
            )
        )
        attachScreenshot(of: app, name: "D16 same-store relaunch empty daily report")
    }

    @MainActor
    func testRelaunchRecoversRecordingAsInterruptedThenAllowsManualResumeAndEnd() {
        let storeID = UUID().uuidString
        let app = launchApp(storeID: storeID, resetStore: true, locationMode: .stub)

        tap("trip-start-manual", in: app)
        XCTAssertTrue(element("trip-end", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(labeled("기록 중", in: app).waitForExistence(timeout: 2))

        app.terminate()
        configure(app, storeID: storeID, resetStore: false, locationMode: .stub)
        app.launch()

        XCTAssertTrue(labeled("기록 중단됨", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("trip-resume-manual", in: app).waitForExistence(timeout: 2))

        tap("trip-resume-manual", in: app)
        XCTAssertTrue(waitFor(labeled("기록 중", in: app), toMatch: NSPredicate(format: "exists == true")))
        XCTAssertTrue(waitFor(element("trip-resume-manual", in: app), toMatch: NSPredicate(format: "exists == false")))

        tap("trip-end", in: app)
        let row = firstTripRow(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(
                row,
                toMatch: NSPredicate(format: "label CONTAINS %@", "완료")
            )
        )
    }

    @MainActor
    func testGPSStubPersistsOneSampleWithoutDisplayingCoordinates() {
        let app = launchIsolatedApp(locationMode: .stub)

        tap("trip-start-gps", in: app)

        let sampleCount = element("trip-sample-count", in: app)
        XCTAssertTrue(
            waitFor(
                sampleCount,
                toMatch: NSPredicate(format: "label == %@", "위치 표본 1개")
            )
        )
        XCTAssertTrue(
            waitFor(
                element("trip-gps-status", in: app),
                toMatch: NSPredicate(format: "label CONTAINS %@", "GPS 위치 수신됨")
            )
        )
        XCTAssertTrue(labeled("UI 시험", in: app).exists)

        tap("trip-end", in: app)
        let row = firstTripRow(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(
                row,
                toMatch: NSPredicate(format: "label CONTAINS %@", "위치 표본 1개")
            )
        )
    }

    @MainActor
    func testCoreLocationPermissionAllowsSyntheticSampleAndStopsAfterEnd() throws {
#if targetEnvironment(simulator)
        guard #available(iOS 16.4, *) else {
            throw XCTSkip("Simulated XCUIDevice location requires iOS 16.4 or later")
        }

        let device = XCUIDevice.shared
        let originalLocation = device.location
        defer { device.location = originalLocation }
        device.location = syntheticLocation(
            latitude: 37.7749,
            longitude: -122.4194,
            timestamp: Date(timeIntervalSinceNow: -1)
        )

        let app = XCUIApplication()
        configure(
            app,
            storeID: UUID().uuidString,
            resetStore: true,
            locationMode: .core
        )
        app.resetAuthorizationStatus(for: .location)
        app.launch()

        XCTAssertTrue(element("trip-start-gps", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(
            isLocationPurposeVisible(in: app),
            "Location prompt must wait for the GPS action"
        )

        tap("trip-start-gps", in: app)
        let prompt = locationPermissionPrompt(in: app)
        assertLocationPurpose(in: prompt)
        tapSystemButton(
            titledAnyOf: ["앱을 사용하는 동안 허용", "Allow While Using App"],
            in: prompt,
            app: app
        )

        XCTAssertTrue(
            waitFor(
                element("trip-gps-status", in: app),
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ OR label CONTAINS %@",
                    "GPS 위치를 수집 중입니다",
                    "GPS 위치 수신됨"
                )
            )
        )

        device.location = syntheticLocation(
            latitude: 37.7752,
            longitude: -122.4190,
            timestamp: Date()
        )

        let sampleCount = element("trip-sample-count", in: app)
        XCTAssertTrue(
            waitFor(
                sampleCount,
                toMatch: NSPredicate(format: "label MATCHES %@", "위치 표본 [1-9][0-9]*개")
            )
        )
        XCTAssertTrue(labeled("시뮬레이터", in: app).waitForExistence(timeout: 2))

        device.press(.home)
        device.location = syntheticLocation(
            latitude: 37.7754,
            longitude: -122.4188,
            timestamp: Date()
        )
        app.activate()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(element("trip-end", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(labeled("기록 중", in: app).waitForExistence(timeout: 2))
        XCTAssertFalse(element("trip-resume-gps", in: app).exists)
        XCTAssertFalse(element("trip-resume-manual", in: app).exists)

        let foregroundSampleCount = element("trip-sample-count", in: app)
        XCTAssertTrue(
            waitFor(
                foregroundSampleCount,
                toMatch: NSPredicate(format: "label MATCHES %@", "위치 표본 [1-9][0-9]*개")
            )
        )
        let persistedSampleText = foregroundSampleCount.label
        attachScreenshot(of: app, name: "Core Location allowed foreground return")

        tap("trip-end", in: app)
        let row = firstTripRow(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(
                row,
                toMatch: NSPredicate(format: "label CONTAINS %@", persistedSampleText)
            )
        )
        let completedRowLabel = row.label

        device.location = syntheticLocation(
            latitude: 37.7755,
            longitude: -122.4187,
            timestamp: Date()
        )

        let unexpectedChange = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", completedRowLabel),
            object: row
        )
        unexpectedChange.isInverted = true
        let stoppedResult = XCTWaiter.wait(for: [unexpectedChange], timeout: 2)
        if stoppedResult != .completed {
            attachScreenshot(of: app, name: "Core Location did not stop after ending")
        }
        XCTAssertEqual(stoppedResult, .completed, "A completed trip must ignore later locations")
        attachScreenshot(of: app, name: "Core Location completed trip")
#else
        throw XCTSkip("Core Location injection is simulator-only to avoid collecting device location")
#endif
    }

    @MainActor
    func testCoreLocationPermissionDeniedContinuesAsManualWithZeroSamples() throws {
#if targetEnvironment(simulator)
        guard #available(iOS 16.4, *) else {
            throw XCTSkip("Simulated XCUIDevice location requires iOS 16.4 or later")
        }

        let device = XCUIDevice.shared
        let originalLocation = device.location
        defer { device.location = originalLocation }
        device.location = syntheticLocation(
            latitude: 37.7749,
            longitude: -122.4194,
            timestamp: Date(timeIntervalSinceNow: -1)
        )

        let app = XCUIApplication()
        configure(
            app,
            storeID: UUID().uuidString,
            resetStore: true,
            locationMode: .core
        )
        app.resetAuthorizationStatus(for: .location)
        app.launch()

        XCTAssertTrue(element("trip-start-gps", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(
            isLocationPurposeVisible(in: app),
            "Location prompt must wait for the GPS action"
        )

        tap("trip-start-gps", in: app)
        let prompt = locationPermissionPrompt(in: app)
        assertLocationPurpose(in: prompt)
        tapSystemButton(
            titledAnyOf: ["허용 안 함", "Don’t Allow", "Don't Allow"],
            in: prompt,
            app: app
        )

        XCTAssertTrue(
            waitFor(
                element("trip-gps-status", in: app),
                toMatch: NSPredicate(format: "label CONTAINS %@", "수동으로 시간을 기록 중입니다")
            )
        )
        XCTAssertTrue(labeled("수동", in: app).waitForExistence(timeout: 2))

        let sampleCount = element("trip-sample-count", in: app)
        XCTAssertTrue(
            waitFor(
                sampleCount,
                toMatch: NSPredicate(format: "label == %@", "위치 표본 없음")
            )
        )

        device.location = syntheticLocation(
            latitude: 37.7752,
            longitude: -122.4190,
            timestamp: Date()
        )

        let unexpectedSample = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", "위치 표본 없음"),
            object: sampleCount
        )
        unexpectedSample.isInverted = true
        let deniedResult = XCTWaiter.wait(for: [unexpectedSample], timeout: 2)
        if deniedResult != .completed {
            attachScreenshot(of: app, name: "Denied location produced a sample")
        }
        XCTAssertEqual(deniedResult, .completed, "Denied permission must keep the manual trip at zero samples")

        tap("trip-end", in: app)
        let row = firstTripRow(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(
            waitFor(
                row,
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@",
                    "수동",
                    "위치 표본 없음"
                )
            )
        )
        scrollToAndTap(row, in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 3))
        XCTAssertTrue(labeled("시뮬레이터", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(labeled("없음", in: app).waitForExistence(timeout: 2))
        attachScreenshot(of: app, name: "Location denied manual trip detail")
#else
        throw XCTSkip("Core Location permission testing is simulator-only to avoid collecting device location")
#endif
    }

    @MainActor
    func testDeviceQALocationDenialPersistsZeroSampleTripThenDeletesAfterRelaunch() throws {
#if targetEnvironment(simulator)
        throw XCTSkip("The device QA denial observation runs only on a physical iPhone")
#else
        let qaAppBundleIdentifier = "kr.co.deulsum.d16b.app"
        let qaUITestBundleIdentifier = "kr.co.deulsum.d16b.app.uitests"
        let runnerBundleIdentifier = Bundle.main.bundleIdentifier ?? ""
        guard runnerBundleIdentifier == qaUITestBundleIdentifier
                || runnerBundleIdentifier == "\(qaUITestBundleIdentifier).xctrunner" else {
            throw XCTSkip("Refusing to reset location permission outside the isolated D16b QA runner")
        }

        let storeID = UUID().uuidString
        let app = XCUIApplication(bundleIdentifier: qaAppBundleIdentifier)
        defer { app.terminate() }
        configure(app, storeID: storeID, resetStore: true, locationMode: .core)
        app.resetAuthorizationStatus(for: .location)
        app.launch()

        let startGPSButton = element("trip-start-gps", in: app)
        guard waitFor(
            startGPSButton,
            toMatch: NSPredicate(format: "exists == true AND isHittable == true"),
            timeout: 8
        ) else {
            XCTFail("Expected the GPS action to become tappable in the isolated QA app")
            return
        }
        guard waitFor(
            element("trip-gps-status", in: app),
            toMatch: NSPredicate(
                format: "label == %@",
                "이동을 시작할 때 위치 권한을 요청합니다."
            ),
            timeout: 8
        ) else {
            XCTFail("Refusing to start GPS because the QA app does not have fresh location authorization")
            return
        }
        guard !isLocationPurposeVisible(in: app) else {
            XCTFail("Location prompt must wait for the GPS action")
            return
        }

        startGPSButton.tap()
        let appPrompt = app.alerts.firstMatch
        let springboardPrompt = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .alerts.firstMatch
        let prompt: XCUIElement
        if appPrompt.waitForExistence(timeout: 2) {
            prompt = appPrompt
        } else if springboardPrompt.waitForExistence(timeout: 3) {
            prompt = springboardPrompt
        } else {
            XCTFail("Expected the location permission prompt after starting GPS recording")
            return
        }

        guard prompt.descendants(matching: .any)[locationUsageDescription]
            .waitForExistence(timeout: 2) else {
            XCTFail("The system prompt did not show the exact location usage description")
            return
        }

        let deniedTitles = ["허용 안 함", "Don’t Allow", "Don't Allow"]
        var denyButton: XCUIElement?
        for title in deniedTitles {
            let candidate = prompt.buttons[title]
            if candidate.waitForExistence(timeout: 1) {
                denyButton = candidate
                break
            }
        }
        guard let denyButton else {
            XCTFail("Expected an explicit deny choice in the location permission prompt")
            return
        }
        denyButton.tap()

        guard waitFor(
            element("trip-gps-status", in: app),
            toMatch: NSPredicate(format: "label CONTAINS %@", "수동으로 시간을 기록 중입니다"),
            timeout: 8
        ) else {
            XCTFail("Location denial was not reflected as manual recording")
            return
        }
        guard labeled("수동", in: app).waitForExistence(timeout: 3) else {
            XCTFail("Expected manual recording after denying location permission")
            return
        }
        guard waitFor(
            element("trip-sample-count", in: app),
            toMatch: NSPredicate(format: "label == %@", "위치 표본 없음")
        ) else {
            XCTFail("Denied location permission must preserve a zero-sample recording")
            return
        }

        tap("trip-end", in: app)
        let originalRow = firstTripRow(in: app)
        XCTAssertTrue(originalRow.waitForExistence(timeout: 8))
        XCTAssertTrue(
            waitFor(
                originalRow,
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@",
                    "수동",
                    "위치 표본 없음"
                )
            )
        )

        app.terminate()
        configure(app, storeID: storeID, resetStore: false, locationMode: .core)
        app.launch()

        let reopenedRow = firstTripRow(in: app)
        XCTAssertTrue(reopenedRow.waitForExistence(timeout: 8))
        XCTAssertTrue(
            waitFor(
                reopenedRow,
                toMatch: NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@",
                    "수동",
                    "위치 표본 없음"
                )
            )
        )
        scrollToAndTap(reopenedRow, in: app)
        XCTAssertTrue(element("trip-detail", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(labeled("없음", in: app).waitForExistence(timeout: 3))

        let deleteButton = firstElement(withIdentifierPrefix: "trip-delete-trip-", in: app)
        scrollToAndTap(deleteButton, in: app)
        tap("trip-delete-confirm", in: app)

        XCTAssertTrue(reopenedRow.waitForNonExistence(timeout: 8))
        XCTAssertTrue(labeled("아직 저장된 이동 기록이 없습니다.", in: app).waitForExistence(timeout: 5))
#endif
    }

    @MainActor
    private func launchIsolatedApp(locationMode: LocationMode = .stub) -> XCUIApplication {
        launchApp(storeID: UUID().uuidString, resetStore: true, locationMode: locationMode)
    }

    @MainActor
    private func launchApp(
        storeID: String,
        resetStore: Bool,
        locationMode: LocationMode
    ) -> XCUIApplication {
        let app = XCUIApplication()
        configure(app, storeID: storeID, resetStore: resetStore, locationMode: locationMode)
        app.launch()
        XCTAssertTrue(element("trip-start-manual", in: app).waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func configure(
        _ app: XCUIApplication,
        storeID: String,
        resetStore: Bool,
        locationMode: LocationMode
    ) {
        app.launchArguments = ["--ui-testing", locationMode.launchArgument]
        if resetStore {
            app.launchArguments.append("--ui-test-reset-store")
        }
        app.launchEnvironment["DEULSUM_UI_TEST_STORE_ID"] = storeID
    }

    @available(iOS 16.4, *)
    @MainActor
    private func syntheticLocation(
        latitude: CLLocationDegrees,
        longitude: CLLocationDegrees,
        timestamp: Date
    ) -> XCUILocation {
        XCUILocation(
            location: CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                altitude: 0,
                horizontalAccuracy: 5,
                verticalAccuracy: 5,
                timestamp: timestamp
            )
        )
    }

    @MainActor
    private func locationPermissionPrompt(in app: XCUIApplication) -> XCUIElement {
        let appPrompt = app.alerts.firstMatch
        if appPrompt.waitForExistence(timeout: 2) {
            return appPrompt
        }

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let systemPrompt = springboard.alerts.firstMatch
        if systemPrompt.waitForExistence(timeout: 3) {
            return systemPrompt
        }

        attachScreenshot(of: app, name: "Location permission prompt missing")
        XCTFail("Expected the location permission prompt after starting GPS recording")
        return appPrompt
    }

    @MainActor
    private func assertLocationPurpose(in prompt: XCUIElement) {
        XCTAssertTrue(
            prompt.descendants(matching: .any)[locationUsageDescription].waitForExistence(timeout: 2),
            "The system prompt must show the app's exact location usage description"
        )
    }

    @MainActor
    private func isLocationPurposeVisible(in app: XCUIApplication) -> Bool {
        if app.descendants(matching: .any)[locationUsageDescription].exists {
            return true
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        return springboard.descendants(matching: .any)[locationUsageDescription].exists
    }

    private var locationUsageDescription: String {
        "시작한 이동의 경로와 시간을 기기에 기록하기 위해 위치를 사용합니다. 기록 중에는 화면이 꺼져도 위치를 받을 수 있습니다."
    }

    @MainActor
    private func tapSystemButton(
        titledAnyOf titles: [String],
        in prompt: XCUIElement,
        app: XCUIApplication
    ) {
        for title in titles {
            let button = prompt.buttons[title]
            if button.waitForExistence(timeout: 1) {
                button.tap()
                return
            }
        }
        attachScreenshot(of: app, name: "Location permission choice missing")
        XCTFail("Expected one of the localized location permission choices: \(titles.joined(separator: ", "))")
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func completeManualTrip(in app: XCUIApplication) {
        tap("trip-start-manual", in: app)
        XCTAssertTrue(element("trip-end", in: app).waitForExistence(timeout: 5))
        tap("trip-end", in: app)
        XCTAssertTrue(
            waitFor(
                element("trip-start-manual", in: app),
                toMatch: NSPredicate(format: "exists == true AND isHittable == true")
            )
        )
    }

    @MainActor
    private func tap(_ identifier: String, in app: XCUIApplication) {
        let target = element(identifier, in: app)
        guard waitFor(
            target,
            toMatch: NSPredicate(format: "exists == true AND isHittable == true")
        ) else {
            XCTFail("Expected \(identifier) to become tappable")
            return
        }
        target.tap()
    }

    @MainActor
    private func tapDeleteAllConfirmation(in app: XCUIApplication) {
        let confirm = element("trip-delete-all-confirm", in: app)
        guard waitFor(
            confirm,
            toMatch: NSPredicate(format: "exists == true AND isHittable == true")
        ) else {
            XCTFail("Expected the delete-all confirmation button to become tappable")
            return
        }
        confirm.tap()
    }

    @MainActor
    private func scrollToAndTap(_ target: XCUIElement, in app: XCUIApplication) {
        guard target.waitForExistence(timeout: 3) else {
            XCTFail("Expected target to exist before scrolling")
            return
        }
        for _ in 0..<3 where !target.isHittable {
            app.swipeUp()
        }
        guard waitFor(
            target,
            toMatch: NSPredicate(format: "exists == true AND isHittable == true")
        ) else {
            XCTFail("Expected target to become tappable after scrolling")
            return
        }
        target.tap()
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
        app.descendants(matching: .any)[identifier]
    }

    @MainActor
    private func labeled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", label)
        ).firstMatch
    }

    @MainActor
    private func tripRows(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "trip-row-trip-")
        )
    }

    @MainActor
    private func firstTripRow(in app: XCUIApplication) -> XCUIElement {
        tripRows(in: app).firstMatch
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
}
