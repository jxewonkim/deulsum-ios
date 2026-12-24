import ExposureCore
import Foundation
import TripCore
import XCTest
@testable import Deulsum

final class OutdoorStationScenarioArchiveCodecTests: XCTestCase {
    func testArchiveRoundTripsRebuildsAndMakesStableSaveCommand() throws {
        let codec = OutdoorStationScenarioArchiveCodec()
        let report = try CalculationHistoryTestFixture.report()
        let archive = try codec.encode(report)
        let header = CalculationHistoryTestFixture.header(report: report, archive: archive)

        let decoded = try codec.decode(archive, header: header)
        XCTAssertTrue(try codec.semanticallyMatches(report, decoded))

        let command = try codec.makeSaveCommand(
            report: report,
            history: CalculationHistoryTestFixture.history(),
            createdAt: CalculationHistoryTestFixture.end,
            existingArchive: archive
        )
        XCTAssertEqual(command.inputId, report.inputId)
        XCTAssertEqual(command.archive, archive)
        XCTAssertEqual(command.expectedTripRevision, 3)
        XCTAssertEqual(command.expectedSegmentRevision, 2)
        XCTAssertEqual(command.expectedGeneration, "generation-history")
    }

    func testDecodeAllowsEquivalentJSONSpellingButRejectsUnknownDuplicateAndTamperedShape() throws {
        let codec = OutdoorStationScenarioArchiveCodec()
        let report = try CalculationHistoryTestFixture.report()
        let canonical = try codec.encode(report)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: canonical) as? [String: Any])
        let reordered = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        XCTAssertTrue(try codec.semanticallyMatches(report, codec.decode(reordered)))

        let raw = try XCTUnwrap(String(data: canonical, encoding: .utf8))
        let unknown = Data(raw.replacingOccurrences(of: "{", with: "{\"unknown\":1,", maxReplacements: 1).utf8)
        XCTAssertThrowsError(try codec.decode(unknown))

        let duplicate = Data(raw.replacingOccurrences(
            of: "\"format\":\"outdoor_station_archive_v1\"",
            with: "\"format\":\"outdoor_station_archive_v1\",\"format\":\"outdoor_station_archive_v1\""
        ).utf8)
        XCTAssertThrowsError(try codec.decode(duplicate))

        let unsupported = Data(raw.replacingOccurrences(
            of: "outdoor_station_archive_v1",
            with: "outdoor_station_archive_v2"
        ).utf8)
        XCTAssertThrowsError(try codec.decode(unsupported)) {
            XCTAssertEqual($0 as? OutdoorStationScenarioArchiveCodecError, .unsupportedFormat)
        }
    }

    func testHeaderAndExistingArchiveMustMatchExactTypedReport() throws {
        let codec = OutdoorStationScenarioArchiveCodec()
        let report = try CalculationHistoryTestFixture.report()
        let archive = try codec.encode(report)
        let wrongHeader = CalculationHistoryTestFixture.header(
            report: report,
            archive: archive,
            archiveFormat: "future_archive"
        )
        XCTAssertThrowsError(try codec.decode(archive, header: wrongHeader)) {
            XCTAssertEqual($0 as? OutdoorStationScenarioArchiveCodecError, .headerMismatch)
        }

        let other = try CalculationHistoryTestFixture.report(age: 45)
        XCTAssertThrowsError(
            try codec.makeSaveCommand(
                report: other,
                history: CalculationHistoryTestFixture.history(),
                createdAt: CalculationHistoryTestFixture.end,
                existingArchive: archive
            )
        )

        let nfdTrip = CalculationHistoryTestFixture.trip(id: "e\u{301}")
        let nfcTrip = CalculationHistoryTestFixture.trip(id: "\u{e9}")
        let exactReport = try CalculationHistoryTestFixture.report(trip: nfdTrip)
        let exactArchive = try codec.encode(exactReport)
        XCTAssertThrowsError(
            try codec.makeSaveCommand(
                report: exactReport,
                history: CalculationHistoryTestFixture.history(trip: nfcTrip),
                createdAt: CalculationHistoryTestFixture.end
            )
        ) {
            XCTAssertEqual($0 as? OutdoorStationScenarioArchiveCodecError, .headerMismatch)
        }

        let baseHeader = CalculationHistoryTestFixture.header(
            report: exactReport,
            archive: exactArchive
        )
        let canonicalAliasHeader = TripCalculationHistoryHeader(
            inputId: baseHeader.inputId,
            tripId: nfcTrip.id,
            kind: baseHeader.kind,
            policyVersion: baseHeader.policyVersion,
            modelVersion: baseHeader.modelVersion,
            archiveFormat: baseHeader.archiveFormat,
            tripRevision: baseHeader.tripRevision,
            segmentRevision: baseHeader.segmentRevision,
            tripStartedAt: baseHeader.tripStartedAt,
            tripEndedAt: baseHeader.tripEndedAt,
            timeZone: baseHeader.timeZone,
            captureOrigin: baseHeader.captureOrigin,
            isSynthetic: baseHeader.isSynthetic,
            createdAt: baseHeader.createdAt,
            payloadByteCount: baseHeader.payloadByteCount,
            payloadDigest: baseHeader.payloadDigest
        )
        XCTAssertThrowsError(try codec.decode(exactArchive, header: canonicalAliasHeader)) {
            XCTAssertEqual($0 as? OutdoorStationScenarioArchiveCodecError, .headerMismatch)
        }
    }
}

private extension String {
    func replacingOccurrences(
        of target: String,
        with replacement: String,
        maxReplacements: Int
    ) -> String {
        guard maxReplacements > 0, let range = range(of: target) else { return self }
        return replacingCharacters(in: range, with: replacement)
    }
}
