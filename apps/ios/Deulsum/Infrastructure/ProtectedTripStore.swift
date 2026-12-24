import Foundation
import TripCore

protocol DatabaseArtifactProtecting: Sendable {
    func prepareDirectory() throws
    func protectExistingArtifacts() throws
}

struct DatabaseArtifactProtector: DatabaseArtifactProtecting {
    let directoryURL: URL
    let databaseURL: URL

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        try protect(directoryURL)
    }

    func protectExistingArtifacts() throws {
        let paths = [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
            URL(fileURLWithPath: databaseURL.path + "-journal"),
        ]
        for url in paths where FileManager.default.fileExists(atPath: url.path) {
            try protect(url)
        }
    }

    private func protect(_ originalURL: URL) throws {
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: originalURL.path
        )

        var url = originalURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let rawProtection = attributes[.protectionKey]
        let expected = FileProtectionType.completeUntilFirstUserAuthentication
        let protectionMatches = (rawProtection as? FileProtectionType) == expected
            || (rawProtection as? String) == expected.rawValue
#if !targetEnvironment(simulator)
        guard protectionMatches else {
            throw TripStoreError.databaseFailure("기록 파일 보호 설정을 확인할 수 없습니다.")
        }
#else
        // CoreSimulator does not consistently report the iOS data-protection class.
        // Setting it must still succeed; exact read-back remains strict on devices.
        _ = protectionMatches
#endif

        let verified = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard verified.isExcludedFromBackup == true else {
            throw TripStoreError.databaseFailure("기록 파일의 백업 제외 설정을 확인할 수 없습니다.")
        }
    }
}

actor ProtectedTripStore: TripStore {
    private let store: any TripStore
    private let protector: any DatabaseArtifactProtecting
    private var requiresProtectionVerification = false

    init(databaseURL: URL) throws {
        let protector = DatabaseArtifactProtector(
            directoryURL: databaseURL.deletingLastPathComponent(),
            databaseURL: databaseURL
        )
        try protector.prepareDirectory()
        self.store = try SQLiteTripStore(databaseURL: databaseURL)
        self.protector = protector
        try protector.protectExistingArtifacts()
    }

    init(store: any TripStore, protector: any DatabaseArtifactProtecting) throws {
        try protector.prepareDirectory()
        self.store = store
        self.protector = protector
        try protector.protectExistingArtifacts()
    }

    func startTrip(_ command: StartTripCommand) async throws -> TripRecord {
        try await securingMutation { try await store.startTrip(command) }
    }

    func appendLocationSamples(
        tripId: String,
        samples: [LocationSampleInput],
        committedAt: Date,
        operationId: String
    ) async throws -> LocationAppendResult {
        try await securingMutation {
            try await store.appendLocationSamples(
                tripId: tripId,
                samples: samples,
                committedAt: committedAt,
                operationId: operationId
            )
        }
    }

    func checkpoint(tripId: String, at: Date) async throws -> TripRecord {
        try await securingMutation { try await store.checkpoint(tripId: tripId, at: at) }
    }

    func recordSessionEvent(
        tripId: String,
        event: SessionEventInput,
        committedAt: Date
    ) async throws {
        try await securingMutation {
            try await store.recordSessionEvent(tripId: tripId, event: event, committedAt: committedAt)
        }
    }

    func changeRecordingMode(
        tripId: String,
        to mode: RecordingMode,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord {
        try await securingMutation {
            try await store.changeRecordingMode(
                tripId: tripId,
                to: mode,
                at: at,
                eventId: eventId,
                reason: reason
            )
        }
    }

    func recoverRecordingTrip(at: Date, eventId: String) async throws -> RecoveryResult? {
        try await securingMutation { try await store.recoverRecordingTrip(at: at, eventId: eventId) }
    }

    func interruptTrip(
        tripId: String,
        at: Date,
        eventId: String,
        reason: SessionEventReason
    ) async throws -> TripRecord {
        try await securingMutation {
            try await store.interruptTrip(
                tripId: tripId,
                at: at,
                eventId: eventId,
                reason: reason
            )
        }
    }

    func resumeInterruptedTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try await securingMutation {
            try await store.resumeInterruptedTrip(tripId: tripId, at: at, eventId: eventId)
        }
    }

    func completeTrip(tripId: String, at: Date, eventId: String) async throws -> TripRecord {
        try await securingMutation {
            try await store.completeTrip(tripId: tripId, at: at, eventId: eventId)
        }
    }

    func fetchActiveTrip() async throws -> TripRecord? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchActiveTrip()
    }

    func fetchTrips() async throws -> [TripRecord] {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTrips()
    }

    func fetchTripDetails(id: String) async throws -> TripDetails? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripDetails(id: id)
    }

    func replaceTripSegments(
        _ command: ReplaceTripSegmentsCommand
    ) async throws -> TripSegmentSnapshot {
        try await securingMutation { try await store.replaceTripSegments(command) }
    }

    func fetchTripSegmentSnapshot(tripId: String) async throws -> TripSegmentSnapshot? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripSegmentSnapshot(tripId: tripId)
    }

    func fetchTripSegmentHistory(tripId: String) async throws -> [TripSegmentSnapshot] {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripSegmentHistory(tripId: tripId)
    }

    func createTripRouteTemplate(
        _ command: CreateTripRouteTemplateCommand
    ) async throws -> TripRouteTemplate {
        try await securingMutation { try await store.createTripRouteTemplate(command) }
    }

    func fetchTripRouteTemplates() async throws -> [TripRouteTemplateSummary] {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripRouteTemplates()
    }

    func fetchTripRouteTemplate(id: String) async throws -> TripRouteTemplate? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripRouteTemplate(id: id)
    }

    func deleteTripRouteTemplate(_ command: DeleteTripRouteTemplateCommand) async throws {
        try await securingMutation { try await store.deleteTripRouteTemplate(command) }
    }

    func materializeTripRouteTemplate(
        _ command: MaterializeTripRouteTemplateCommand
    ) async throws -> MaterializedTripRouteTemplate {
        try verifyPendingProtectionIfNeeded()
        return try await store.materializeTripRouteTemplate(command)
    }

    func saveTripCalculation(
        _ command: SaveTripCalculationCommand
    ) async throws -> TripCalculationHistoryRecord {
        try await securingMutation { try await store.saveTripCalculation(command) }
    }

    func fetchTripCalculationHistory(
        tripId: String
    ) async throws -> TripCalculationHistorySnapshot? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripCalculationHistory(tripId: tripId)
    }

    func fetchTripCalculation(
        tripId: String,
        inputId: String
    ) async throws -> TripCalculationHistoryRecord? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripCalculation(tripId: tripId, inputId: inputId)
    }

    func fetchTripDeletionCommand(id: String) async throws -> DeleteTripCommand? {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchTripDeletionCommand(id: id)
    }

    func fetchDailyTripCalculationSnapshot(
        _ request: DailyTripCalculationSnapshotRequest
    ) async throws -> DailyTripCalculationSnapshot {
        try verifyPendingProtectionIfNeeded()
        return try await store.fetchDailyTripCalculationSnapshot(request)
    }

    func deleteTripCalculation(
        _ command: DeleteTripCalculationCommand
    ) async throws -> DeleteTripCalculationResult {
        try await securingMutation { try await store.deleteTripCalculation(command) }
    }

    func deleteTrip(_ command: DeleteTripCommand) async throws {
        try await securingMutation { try await store.deleteTrip(command) }
    }

    func deleteAll() async throws {
        try await securingMutation { try await store.deleteAll() }
    }

    func storageCounts() async throws -> StoreCounts {
        try verifyPendingProtectionIfNeeded()
        return try await store.storageCounts()
    }

    private func securingMutation<T: Sendable>(
        _ operation: () async throws -> T
    ) async throws -> T {
        try verifyPendingProtectionIfNeeded()
        requiresProtectionVerification = true
        do {
            let result = try await operation()
            try verifyProtection()
            return result
        } catch {
            do {
                try verifyProtection()
            } catch let protectionError {
                throw protectionError
            }
            throw error
        }
    }

    private func verifyPendingProtectionIfNeeded() throws {
        guard requiresProtectionVerification else { return }
        try verifyProtection()
    }

    private func verifyProtection() throws {
        do {
            try protector.protectExistingArtifacts()
            requiresProtectionVerification = false
        } catch let error as TripStoreError {
            requiresProtectionVerification = true
            throw error
        } catch {
            requiresProtectionVerification = true
            throw TripStoreError.databaseFailure(
                "기록 파일 보호 설정을 확인할 수 없습니다."
            )
        }
    }
}
