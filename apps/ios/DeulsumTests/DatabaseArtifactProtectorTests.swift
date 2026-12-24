import Foundation
import XCTest
import TripCore
@testable import Deulsum

@MainActor
final class DatabaseArtifactProtectorTests: XCTestCase {
    func testProtectedStoreExcludesDirectoryAndSQLiteArtifactsFromBackup() async throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let directoryURL = temporaryRoot.appendingPathComponent("TripRecords", isDirectory: true)
        let databaseURL = directoryURL.appendingPathComponent("trips.sqlite3")
        let store = try ProtectedTripStore(databaseURL: databaseURL)
        let startedAt = Date(timeIntervalSince1970: 1_800_000_000)

        _ = try await store.startTrip(
            StartTripCommand(
                id: "synthetic-protection-trip",
                startedAt: startedAt,
                recordingMode: .gps,
                captureOrigin: .uiTest,
                eventId: "synthetic-protection-start"
            )
        )
        _ = try await store.appendLocationSamples(
            tripId: "synthetic-protection-trip",
            samples: [
                LocationSampleInput(
                    id: "synthetic-protection-sample",
                    observedAt: startedAt.addingTimeInterval(1),
                    receivedAt: startedAt.addingTimeInterval(2),
                    latitude: 37.5,
                    longitude: 127.0,
                    horizontalAccuracy: 5,
                    source: .uiTest
                ),
            ],
            committedAt: startedAt.addingTimeInterval(2),
            operationId: "synthetic-protection-append"
        )
        let endedAt = startedAt.addingTimeInterval(1_800)
        _ = try await store.completeTrip(
            tripId: "synthetic-protection-trip",
            at: endedAt,
            eventId: "synthetic-protection-complete"
        )
        let loadedHistoryValue = try await store.fetchTripCalculationHistory(
            tripId: "synthetic-protection-trip"
        )
        let history = try XCTUnwrap(loadedHistoryValue)
        _ = try await store.saveTripCalculation(
            SaveTripCalculationCommand(
                tripId: history.trip.id,
                inputId: "synthetic-protection-archive",
                kind: .outdoorStationScenario,
                policyVersion: "outdoor_station_scenario_v1",
                modelVersion: "outdoor_station_scenario_v1",
                archiveFormat: .outdoorStationArchiveV1,
                expectedGeneration: history.context.generation,
                expectedDeletionEpoch: history.context.deletionEpoch,
                expectedTripRevision: history.trip.revision,
                expectedSegmentRevision: history.segmentRevision,
                expectedTripStartedAt: history.trip.startedAt,
                expectedTripEndedAt: endedAt,
                expectedTimeZone: history.trip.timeZone,
                expectedCaptureOrigin: history.trip.captureOrigin,
                isSynthetic: true,
                createdAt: endedAt.addingTimeInterval(1),
                archive: Data("synthetic protected archive".utf8)
            )
        )
        let countsWithArchive = try await store.storageCounts()
        XCTAssertEqual(countsWithArchive.calculationHistories, 1)
        let loadedDeleteCommand = try await store.fetchTripDeletionCommand(
            id: "synthetic-protection-trip"
        )
        try await store.deleteTrip(try XCTUnwrap(loadedDeleteCommand))
        let reopenedStore = try ProtectedTripStore(databaseURL: databaseURL)
        let reopenedCounts = try await reopenedStore.storageCounts()
        XCTAssertEqual(
            reopenedCounts,
            StoreCounts(trips: 0, locationSamples: 0, sessionEvents: 0)
        )

        let artifactURLs = [
            directoryURL,
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
        ]

        for artifactURL in artifactURLs {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: artifactURL.path),
                "Expected SQLite artifact \(artifactURL.lastPathComponent)"
            )
            let resourceValues = try artifactURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(
                resourceValues.isExcludedFromBackup,
                true,
                "Expected backup exclusion for \(artifactURL.lastPathComponent)"
            )
        }

#if targetEnvironment(simulator)
        var observations: [String] = []
        for artifactURL in artifactURLs {
            let rawProtection = try FileManager.default.attributesOfItem(
                atPath: artifactURL.path
            )[.protectionKey]
            observations.append(
                "\(artifactURL.lastPathComponent): \(protectionDescription(rawProtection))"
            )
        }
        let attachment = XCTAttachment(string: observations.joined(separator: "\n"))
        attachment.name = "Simulator raw file-protection attributes"
        attachment.lifetime = .keepAlways
        add(attachment)
#else
        for artifactURL in artifactURLs {
            let rawProtection = try FileManager.default.attributesOfItem(
                atPath: artifactURL.path
            )[.protectionKey]
            XCTAssertTrue(
                protectionMatchesCompleteUntilFirstAuthentication(rawProtection),
                "Expected completeUntilFirstUserAuthentication for \(artifactURL.lastPathComponent)"
            )
        }
#endif
    }

    func testProtectedStoreFailsWhenDirectoryLocationIsARegularFile() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let blockedDirectoryURL = temporaryRoot.appendingPathComponent("TripRecords")
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: blockedDirectoryURL.path,
                contents: Data("synthetic blocker".utf8)
            )
        )

        XCTAssertThrowsError(
            try ProtectedTripStore(
                databaseURL: blockedDirectoryURL.appendingPathComponent("trips.sqlite3")
            )
        )
    }

    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DatabaseArtifactProtectorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false
        )
        return root
    }

    private func protectionDescription(_ rawProtection: Any?) -> String {
        if let protection = rawProtection as? FileProtectionType {
            return protection.rawValue
        }
        if let protection = rawProtection as? String {
            return protection
        }
        return rawProtection == nil ? "nil (not provided)" : String(describing: rawProtection!)
    }

    private func protectionMatchesCompleteUntilFirstAuthentication(_ rawProtection: Any?) -> Bool {
        let expected = FileProtectionType.completeUntilFirstUserAuthentication
        return (rawProtection as? FileProtectionType) == expected
            || (rawProtection as? String) == expected.rawValue
    }
}
