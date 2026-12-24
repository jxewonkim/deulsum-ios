import ExposureCore
import Foundation
import TripCore

enum OutdoorStationScenarioArchiveCodecError: Error, Equatable {
    case archiveTooLarge
    case invalidArchive
    case unsupportedFormat
    case unsupportedPolicy
    case rebuiltReportMismatch
    case headerMismatch
}

struct OutdoorStationScenarioArchiveCodec: Sendable {
    static let format = TripCalculationArchiveFormat.outdoorStationArchiveV1

    private struct Envelope: Codable {
        let format: String
        let report: OutdoorStationScenarioReport
    }

    private let builder: OutdoorStationScenarioBuilder

    init(builder: OutdoorStationScenarioBuilder = OutdoorStationScenarioBuilder()) {
        self.builder = builder
    }

    func encode(_ report: OutdoorStationScenarioReport) throws -> Data {
        try validate(report)
        let data = try canonicalData(for: report)
        guard data.count <= SQLiteTripStore.maximumCalculationArchiveBytes else {
            throw OutdoorStationScenarioArchiveCodecError.archiveTooLarge
        }

        let decoded = try decodeEnvelope(data)
        guard try canonicalData(for: decoded.report) == data else {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        return data
    }

    func decode(
        _ data: Data,
        header: TripCalculationHistoryHeader? = nil
    ) throws -> OutdoorStationScenarioReport {
        guard !data.isEmpty,
              data.count <= SQLiteTripStore.maximumCalculationArchiveBytes else {
            throw OutdoorStationScenarioArchiveCodecError.archiveTooLarge
        }
        do {
            try StrictArchiveJSON.validateSyntaxAndBounds(data)
        } catch {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        let envelope = try decodeEnvelope(data)
        guard Self.exactText(envelope.format, Self.format.rawValue) else {
            throw OutdoorStationScenarioArchiveCodecError.unsupportedFormat
        }
        try validate(envelope.report)
        let canonical = try canonicalData(for: envelope.report)
        do {
            try StrictArchiveJSON.validate(data, matchingShapeOf: canonical)
        } catch {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        if let header {
            try validate(header: header, report: envelope.report, payloadByteCount: data.count)
        }
        return envelope.report
    }

    func semanticallyMatches(
        _ lhs: OutdoorStationScenarioReport,
        _ rhs: OutdoorStationScenarioReport
    ) throws -> Bool {
        try validate(lhs)
        try validate(rhs)
        return try canonicalData(for: lhs) == canonicalData(for: rhs)
    }

    func makeSaveCommand(
        report: OutdoorStationScenarioReport,
        history: TripCalculationHistorySnapshot,
        createdAt: Date,
        existingArchive: Data? = nil
    ) throws -> SaveTripCalculationCommand {
        let archive: Data
        if let existingArchive {
            let existingReport = try decode(existingArchive)
            guard try semanticallyMatches(existingReport, report) else {
                throw OutdoorStationScenarioArchiveCodecError.headerMismatch
            }
            archive = existingArchive
        } else {
            archive = try encode(report)
        }
        let trip = history.trip
        guard let endedAt = trip.endedAt else {
            throw OutdoorStationScenarioArchiveCodecError.headerMismatch
        }
        guard Self.exactText(report.inputReference.tripId, trip.id),
              report.inputReference.tripRevision == history.trip.revision,
              report.inputReference.segmentRevision == history.segmentRevision,
              report.inputSnapshot.recordedTrip.trip.startedAt == trip.startedAt,
              report.inputSnapshot.recordedTrip.trip.endedAt == endedAt,
              Self.exactText(report.inputSnapshot.recordedTrip.trip.timeZone, trip.timeZone),
              Self.captureOrigin(report.tripOrigin) == trip.captureOrigin else {
            throw OutdoorStationScenarioArchiveCodecError.headerMismatch
        }
        return SaveTripCalculationCommand(
            tripId: trip.id,
            inputId: report.inputId,
            kind: .outdoorStationScenario,
            policyVersion: report.policyVersion,
            modelVersion: report.modelVersion,
            archiveFormat: Self.format,
            expectedGeneration: history.context.generation,
            expectedDeletionEpoch: history.context.deletionEpoch,
            expectedTripRevision: history.trip.revision,
            expectedSegmentRevision: history.segmentRevision,
            expectedTripStartedAt: trip.startedAt,
            expectedTripEndedAt: endedAt,
            expectedTimeZone: trip.timeZone,
            expectedCaptureOrigin: trip.captureOrigin,
            isSynthetic: report.isSynthetic,
            createdAt: createdAt,
            archive: archive
        )
    }

    private func validate(_ report: OutdoorStationScenarioReport) throws {
        guard Self.exactText(report.policyVersion, OutdoorStationScenarioBuilder.policyVersion),
              Self.exactText(report.modelVersion, OutdoorStationScenarioBuilder.modelVersion) else {
            throw OutdoorStationScenarioArchiveCodecError.unsupportedPolicy
        }
        let rebuilt: OutdoorStationScenarioReport
        do {
            let result = try builder.build(report.inputSnapshot)
            guard result.status == .calculated, let value = result.report else {
                throw OutdoorStationScenarioArchiveCodecError.rebuiltReportMismatch
            }
            rebuilt = value
        } catch let error as OutdoorStationScenarioArchiveCodecError {
            throw error
        } catch {
            throw OutdoorStationScenarioArchiveCodecError.rebuiltReportMismatch
        }
        guard Self.exactText(rebuilt.inputId, report.inputId),
              try canonicalData(for: rebuilt) == canonicalData(for: report) else {
            throw OutdoorStationScenarioArchiveCodecError.rebuiltReportMismatch
        }
    }

    private func validate(
        header: TripCalculationHistoryHeader,
        report: OutdoorStationScenarioReport,
        payloadByteCount: Int
    ) throws {
        guard Self.exactText(header.inputId, report.inputId),
              Self.exactText(header.tripId, report.inputReference.tripId),
              Self.exactText(header.kind, TripCalculationKind.outdoorStationScenario.rawValue),
              Self.exactText(header.policyVersion, report.policyVersion),
              Self.exactText(header.modelVersion, report.modelVersion),
              Self.exactText(header.archiveFormat, Self.format.rawValue),
              header.tripRevision == report.inputReference.tripRevision,
              header.segmentRevision == report.inputReference.segmentRevision,
              header.tripStartedAt == report.inputSnapshot.recordedTrip.trip.startedAt,
              header.tripEndedAt == report.inputSnapshot.recordedTrip.trip.endedAt,
              Self.exactText(header.timeZone, report.inputSnapshot.recordedTrip.trip.timeZone),
              header.captureOrigin == Self.captureOrigin(report.tripOrigin),
              header.isSynthetic == report.isSynthetic,
              header.payloadByteCount == payloadByteCount else {
            throw OutdoorStationScenarioArchiveCodecError.headerMismatch
        }
    }

    private func canonicalData(for report: OutdoorStationScenarioReport) throws -> Data {
        let envelope = Envelope(format: Self.format.rawValue, report: report)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom(Self.encodeDate)
        do {
            return try encoder.encode(envelope)
        } catch {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
    }

    private func decodeEnvelope(_ data: Data) throws -> Envelope {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(Self.decodeDate)
        do {
            return try decoder.decode(Envelope.self, from: data)
        } catch let error as OutdoorStationScenarioArchiveCodecError {
            throw error
        } catch {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
    }

    private static func encodeDate(_ date: Date, to encoder: Encoder) throws {
        let value = date.timeIntervalSinceReferenceDate
        guard value.isFinite else {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        var container = encoder.singleValueContainer()
        try container.encode(String(format: "%016llx", value.bitPattern))
    }

    private static func decodeDate(from decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard raw.utf8.count == 16,
              raw.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (97...102).contains($0.value)
              }),
              let bits = UInt64(raw, radix: 16) else {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        let seconds = Double(bitPattern: bits)
        guard seconds.isFinite else {
            throw OutdoorStationScenarioArchiveCodecError.invalidArchive
        }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    private static func captureOrigin(
        _ origin: OutdoorStationScenarioTripOrigin
    ) -> CaptureOrigin {
        switch origin {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
    }

    private static func exactText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }
}
