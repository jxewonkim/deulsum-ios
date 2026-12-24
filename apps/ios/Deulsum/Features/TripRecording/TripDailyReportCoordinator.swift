import ExposureCore
import Foundation
import TripCore

enum TripDailyReportStatus: Equatable {
    case idle
    case loading
    case ready
    case needsRefresh
    case failure
}

struct TripDailyReportHistoryItem: Equatable, Identifiable {
    let id: String
    let savedAtText: String
    let revisionText: String
    let sourceText: String
}

struct TripDailyReportPollutantItem: Equatable {
    let title: String
    let doseText: String
    let coverageText: String
    let modeledText: String
    let sourceText: String?
    let contributionText: String?
}

struct TripDailyReportTripItem: Equatable, Identifiable {
    let id: String
    let rangeText: String
    let recordedText: String
    let overlapText: String
    let statusText: String
    let selectedInputID: String?
    let histories: [TripDailyReportHistoryItem]
    let stationText: String?
    let inputText: String?
    let provenanceText: String?
    let fullInputIDText: String?
    let pm25: TripDailyReportPollutantItem
    let pm10: TripDailyReportPollutantItem
}

struct TripDailyReportIntervalItem: Equatable, Identifiable {
    let id: String
    let rangeText: String
    let statusText: String
}

struct TripDailyReportResultItem: Equatable {
    let scopeText: String
    let recordedText: String
    let overlapText: String
    let virtualSourceText: String?
    let pm25: TripDailyReportPollutantItem
    let pm10: TripDailyReportPollutantItem
    let trips: [TripDailyReportTripItem]
    let intervals: [TripDailyReportIntervalItem]
}

struct TripDailyReportViewState: Equatable {
    var isPresented = false
    var status: TripDailyReportStatus = .idle
    var selectedDate = Date(timeIntervalSinceReferenceDate: 0)
    var selectedOrigin: CaptureOrigin = .device
    var result: TripDailyReportResultItem?
    var message: String?
    var hasRetainedSelections = false
}

@MainActor
struct TripDailyReportActions {
    let close: () -> Void
    let refresh: () -> Void
    let setDate: (Date) -> Void
    let setOrigin: (CaptureOrigin) -> Void
    let selectHistory: (String, String?) -> Void
    let clearSelections: () -> Void

    init(
        close: @escaping () -> Void = {},
        refresh: @escaping () -> Void = {},
        setDate: @escaping (Date) -> Void = { _ in },
        setOrigin: @escaping (CaptureOrigin) -> Void = { _ in },
        selectHistory: @escaping (String, String?) -> Void = { _, _ in },
        clearSelections: @escaping () -> Void = {}
    ) {
        self.close = close
        self.refresh = refresh
        self.setDate = setDate
        self.setOrigin = setOrigin
        self.selectHistory = selectHistory
        self.clearSelections = clearSelections
    }
}

actor TripDailyReportProcessor {
    enum ProcessingError: Error {
        case invalidTripMetadata
    }

    struct Output: Sendable {
        let snapshot: DailyTripCalculationSnapshot
        let report: DailyTripExposureReport
        let provenance: [Data: Provenance]
    }

    struct Provenance: Sendable {
        let source: OutdoorStationScenarioObservationSource
        let collectionStatus: OutdoorStationScenarioCollectionStatus
        let policyVersion: String
        let modelVersion: String
    }

    private let codec: OutdoorStationScenarioArchiveCodec
    private let builder: DailyTripExposureReportBuilder

    init(
        codec: OutdoorStationScenarioArchiveCodec = OutdoorStationScenarioArchiveCodec(),
        builder: DailyTripExposureReportBuilder = DailyTripExposureReportBuilder()
    ) {
        self.codec = codec
        self.builder = builder
    }

    func process(_ snapshot: DailyTripCalculationSnapshot) throws -> Output {
        let origin = Self.origin(snapshot.captureOrigin)
        let trips = try snapshot.entries.map { entry in
            guard entry.trip.state == .completed,
                  let endedAt = entry.trip.endedAt,
                  entry.trip.startedAt.timeIntervalSinceReferenceDate.isFinite,
                  endedAt.timeIntervalSinceReferenceDate.isFinite,
                  entry.trip.startedAt < endedAt,
                  entry.trip.timeZone == SQLiteTripStore.supportedTimeZone else {
                throw ProcessingError.invalidTripMetadata
            }
            return DailyTripReportTrip(
                id: entry.trip.id,
                startedAt: entry.trip.startedAt,
                endedAt: endedAt,
                timeZone: entry.trip.timeZone,
                captureOrigin: origin,
                tripRevision: entry.trip.revision,
                segmentRevision: entry.segmentRevision,
                selection: selection(for: entry)
            )
        }
        let report = try builder.build(
            DailyTripExposureReportRequest(
                date: snapshot.date,
                captureOrigin: origin,
                trips: trips
            )
        )
        var provenance: [Data: Provenance] = [:]
        for trip in trips {
            guard let selected = trip.selection.report else { continue }
            provenance[Data(trip.id.utf8)] = Provenance(
                source: selected.observationSource,
                collectionStatus: selected.inputSnapshot.collectionStatus,
                policyVersion: selected.policyVersion,
                modelVersion: selected.modelVersion
            )
        }
        return Output(snapshot: snapshot, report: report, provenance: provenance)
    }

    private func selection(for entry: DailyTripCalculationEntry) -> DailyTripReportSelection {
        switch entry.selectionStatus {
        case .notSelected:
            return DailyTripReportSelection(status: .notSelected)
        case .missing:
            return unavailableSelection(.selectionMissing, entry: entry)
        case .identityChanged:
            return unavailableSelection(.selectionIdentityChanged, entry: entry)
        case .unreadable:
            return unavailableSelection(.archiveUnreadable, entry: entry)
        case .available:
            guard let record = entry.selectedRecord else {
                return unavailableSelection(.archiveUnreadable, entry: entry)
            }
            let header = record.header
            guard header.kind == TripCalculationKind.outdoorStationScenario.rawValue,
                  header.archiveFormat == OutdoorStationScenarioArchiveCodec.format.rawValue,
                  header.policyVersion == OutdoorStationScenarioBuilder.policyVersion,
                  header.modelVersion == OutdoorStationScenarioBuilder.modelVersion else {
                return unavailableSelection(.archiveUnsupported, entry: entry)
            }
            do {
                return DailyTripReportSelection(
                    status: .selected,
                    inputId: header.inputId,
                    savedAt: header.createdAt,
                    report: try codec.decode(record.archive, header: header)
                )
            } catch let error as OutdoorStationScenarioArchiveCodecError {
                let status: DailyTripReportSelectionStatus = switch error {
                case .unsupportedFormat, .unsupportedPolicy: .archiveUnsupported
                default: .archiveUnreadable
                }
                return unavailableSelection(status, entry: entry)
            } catch {
                return unavailableSelection(.archiveUnreadable, entry: entry)
            }
        }
    }

    private func unavailableSelection(
        _ status: DailyTripReportSelectionStatus,
        entry: DailyTripCalculationEntry
    ) -> DailyTripReportSelection {
        guard let requested = entry.requestedSelection else {
            return DailyTripReportSelection(status: .notSelected)
        }
        return DailyTripReportSelection(
            status: status,
            inputId: requested.inputId,
            savedAt: requested.header.createdAt
        )
    }

    private static func origin(_ value: CaptureOrigin) -> DailyTripReportCaptureOrigin {
        switch value {
        case .device: .device
        case .simulator: .simulator
        case .uiTest: .uiTest
        }
    }
}

@MainActor
final class TripDailyReportCoordinator: ObservableObject {
    @Published private(set) var viewState = TripDailyReportViewState()

    private let processor: TripDailyReportProcessor
    private let now: @MainActor () -> Date
    private let interactionAllowed: @MainActor () -> Bool
    private var generation: UInt64 = 0
    private var store: (any TripStore)?
    private var snapshot: DailyTripCalculationSnapshot?
    private var selections: [Data: DailyTripCalculationSelection] = [:]

    init(
        processor: TripDailyReportProcessor = TripDailyReportProcessor(),
        now: @escaping @MainActor () -> Date = Date.init,
        interactionAllowed: @escaping @MainActor () -> Bool = { true }
    ) {
        self.processor = processor
        self.now = now
        self.interactionAllowed = interactionAllowed
    }

    var actions: TripDailyReportActions {
        let expectedGeneration = generation
        let expectedDate = dateIdentifier(viewState.selectedDate)
        let expectedOrigin = viewState.selectedOrigin
        return TripDailyReportActions(
            close: { [weak self] in self?.close(expectedGeneration: expectedGeneration) },
            refresh: { [weak self] in
                self?.requestReload(
                    expectedGeneration: expectedGeneration,
                    expectedDate: expectedDate,
                    expectedOrigin: expectedOrigin,
                    resetSelections: false
                )
            },
            setDate: { [weak self] date in
                self?.setDate(date, expectedGeneration: expectedGeneration)
            },
            setOrigin: { [weak self] origin in
                self?.setOrigin(origin, expectedGeneration: expectedGeneration)
            },
            selectHistory: { [weak self] tripID, inputID in
                self?.selectHistory(
                    tripID: tripID,
                    inputID: inputID,
                    expectedGeneration: expectedGeneration
                )
            },
            clearSelections: { [weak self] in
                self?.clearSelections(expectedGeneration: expectedGeneration)
            }
        )
    }

    func open(store: any TripStore, origin: CaptureOrigin) {
        guard interactionAllowed() else { return }
        generation &+= 1
        self.store = store
        snapshot = nil
        selections = [:]
        let date = now()
        viewState = TripDailyReportViewState(
            isPresented: true,
            status: .loading,
            selectedDate: date,
            selectedOrigin: origin
        )
        startLoad(
            generation: generation,
            date: dateIdentifier(date),
            origin: origin,
            store: store
        )
    }

    func invalidateForParentChange() {
        generation &+= 1
        snapshot = nil
        viewState.result = nil
        viewState.message = viewState.isPresented
            ? "이동 또는 계산 이력이 바뀌었습니다. 새로고침해 다시 확인해 주세요."
            : nil
        viewState.status = viewState.isPresented ? .needsRefresh : .idle
    }

    func invalidateForTripDeletion(_ tripID: String) {
        generation &+= 1
        snapshot = nil
        selections[Data(tripID.utf8)] = nil
        viewState.result = nil
        viewState.message = viewState.isPresented
            ? "삭제한 이동의 계산 선택을 지웠습니다. 새로고침해 다시 확인해 주세요."
            : nil
        viewState.status = viewState.isPresented ? .needsRefresh : .idle
        viewState.hasRetainedSelections = !selections.isEmpty
    }

    func purgeForAllDeletion() {
        generation &+= 1
        store = nil
        snapshot = nil
        selections = [:]
        viewState = TripDailyReportViewState()
    }

    func replaceStore(_ value: (any TripStore)?) {
        store = value
        invalidateForParentChange()
    }

    func invalidateForInactiveScene() {
        guard viewState.isPresented else { return }
        generation &+= 1
        snapshot = nil
        viewState.result = nil
        viewState.status = .needsRefresh
        viewState.message = "앱으로 돌아온 뒤 새로고침해 저장 상태를 다시 확인해 주세요."
    }

    private func requestReload(
        expectedGeneration: UInt64,
        expectedDate: String,
        expectedOrigin: CaptureOrigin,
        resetSelections: Bool
    ) {
        guard interactionAllowed(),
              generation == expectedGeneration,
              viewState.isPresented,
              dateIdentifier(viewState.selectedDate) == expectedDate,
              viewState.selectedOrigin == expectedOrigin,
              let store else { return }
        if resetSelections { selections = [:] }
        generation &+= 1
        viewState.status = .loading
        viewState.result = nil
        viewState.message = nil
        viewState.hasRetainedSelections = !selections.isEmpty
        startLoad(
            generation: generation,
            date: expectedDate,
            origin: expectedOrigin,
            store: store
        )
    }

    private func setDate(_ value: Date, expectedGeneration: UInt64) {
        guard interactionAllowed(),
              generation == expectedGeneration,
              viewState.isPresented,
              store != nil else { return }
        viewState.selectedDate = value
        requestReload(
            expectedGeneration: expectedGeneration,
            expectedDate: dateIdentifier(value),
            expectedOrigin: viewState.selectedOrigin,
            resetSelections: true
        )
    }

    private func setOrigin(_ value: CaptureOrigin, expectedGeneration: UInt64) {
        guard interactionAllowed(),
              generation == expectedGeneration,
              viewState.isPresented,
              store != nil else { return }
        viewState.selectedOrigin = value
        requestReload(
            expectedGeneration: expectedGeneration,
            expectedDate: dateIdentifier(viewState.selectedDate),
            expectedOrigin: value,
            resetSelections: true
        )
    }

    private func selectHistory(
        tripID: String,
        inputID: String?,
        expectedGeneration: UInt64
    ) {
        guard interactionAllowed(),
              generation == expectedGeneration,
              viewState.status == .ready,
              viewState.isPresented,
              let snapshot,
              let store,
              let entry = snapshot.entries.first(where: {
                  Self.exactString($0.trip.id, tripID)
              }) else { return }
        let tripKey = Data(tripID.utf8)
        if let inputID {
            guard let header = entry.histories.first(where: {
                Self.exactString($0.inputId, inputID)
            }) else { return }
            let isNewSelection = selections[tripKey] == nil
            guard !isNewSelection || selections.count < SQLiteTripStore.maximumDailyTripReportSelections else {
                viewState.message = "한 번에 선택할 수 있는 계산 이력은 32개입니다."
                return
            }
            selections[tripKey] = DailyTripCalculationSelection(
                tripId: tripID,
                generation: entry.context.generation,
                deletionEpoch: entry.context.deletionEpoch,
                inputId: inputID,
                header: header
            )
        } else {
            selections[tripKey] = nil
        }
        generation &+= 1
        viewState.status = .loading
        viewState.result = nil
        viewState.message = nil
        viewState.hasRetainedSelections = !selections.isEmpty
        startLoad(
            generation: generation,
            date: snapshot.date,
            origin: snapshot.captureOrigin,
            store: store
        )
    }

    private func startLoad(
        generation: UInt64,
        date: String,
        origin: CaptureOrigin,
        store: any TripStore
    ) {
        let request = DailyTripCalculationSnapshotRequest(
            date: date,
            captureOrigin: origin,
            selections: selections.values.sorted {
                Data($0.tripId.utf8).lexicographicallyPrecedes(Data($1.tripId.utf8))
            }
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let loaded = try await store.fetchDailyTripCalculationSnapshot(request)
                guard self.generation == generation,
                      self.viewState.isPresented,
                      self.dateIdentifier(self.viewState.selectedDate) == date,
                      self.viewState.selectedOrigin == origin else { return }
                let processed = try await processor.process(loaded)
                guard self.generation == generation,
                      self.viewState.isPresented,
                      self.dateIdentifier(self.viewState.selectedDate) == date,
                      self.viewState.selectedOrigin == origin else { return }
                self.snapshot = processed.snapshot
                let invalidTripIDs = Set(
                    processed.snapshot.orphanedSelections.map { Data($0.tripId.utf8) }
                    + processed.snapshot.entries.compactMap {
                        switch $0.selectionStatus {
                        case .missing, .identityChanged: Data($0.trip.id.utf8)
                        default: nil
                        }
                    }
                )
                for id in invalidTripIDs { self.selections[id] = nil }
                self.viewState.status = .ready
                self.viewState.result = Self.presentation(
                    snapshot: processed.snapshot,
                    report: processed.report,
                    provenance: processed.provenance,
                    retainedSelections: self.selections
                )
                self.viewState.message = invalidTripIDs.isEmpty
                    ? "이 화면을 새로고침한 시점의 저장 자료입니다."
                    : "삭제되거나 바뀐 선택은 해제했습니다. 계산 이력을 다시 선택해 주세요."
                self.viewState.hasRetainedSelections = !self.selections.isEmpty
            } catch {
                guard self.generation == generation, self.viewState.isPresented else { return }
                self.snapshot = nil
                self.viewState.status = .failure
                self.viewState.result = nil
                self.viewState.message = Self.userMessage(error)
                self.viewState.hasRetainedSelections = !self.selections.isEmpty
            }
        }
    }

    private func clearSelections(expectedGeneration: UInt64) {
        guard interactionAllowed(),
              generation == expectedGeneration,
              viewState.isPresented,
              viewState.status != .loading,
              !selections.isEmpty,
              let store else { return }
        selections = [:]
        generation &+= 1
        viewState.status = .loading
        viewState.result = nil
        viewState.message = nil
        viewState.hasRetainedSelections = false
        startLoad(
            generation: generation,
            date: dateIdentifier(viewState.selectedDate),
            origin: viewState.selectedOrigin,
            store: store
        )
    }

    private func close(expectedGeneration: UInt64) {
        guard generation == expectedGeneration, viewState.isPresented else { return }
        generation &+= 1
        store = nil
        snapshot = nil
        selections = [:]
        viewState = TripDailyReportViewState()
    }

    private func dateIdentifier(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

private extension TripDailyReportCoordinator {
    static func exactString(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    static func presentation(
        snapshot: DailyTripCalculationSnapshot,
        report: DailyTripExposureReport,
        provenance: [Data: TripDailyReportProcessor.Provenance],
        retainedSelections: [Data: DailyTripCalculationSelection]
    ) -> TripDailyReportResultItem {
        let contributions = Dictionary(uniqueKeysWithValues: report.trips.map {
            (Data($0.id.utf8), $0)
        })
        let trips = snapshot.entries.compactMap { entry -> TripDailyReportTripItem? in
            guard let contribution = contributions[Data(entry.trip.id.utf8)] else { return nil }
            let histories = entry.histories.map { header in
                TripDailyReportHistoryItem(
                    id: header.inputId,
                    savedAtText: dateTimeText(header.createdAt),
                    revisionText: header.tripRevision == entry.trip.revision
                        && header.segmentRevision == entry.segmentRevision
                        ? "현재 구간"
                        : "구간 수정 전",
                    sourceText: header.isSynthetic ? "가상 계산" : "관측소 기반 계산"
                )
            }
            let selected = retainedSelections[Data(entry.trip.id.utf8)]
            let provenanceValue = provenance[Data(entry.trip.id.utf8)]
            return TripDailyReportTripItem(
                id: entry.trip.id,
                rangeText: rangeText(contribution.startedAt, contribution.endedAt),
                recordedText: "이동 기록 \(durationText(contribution.recordedSeconds))",
                overlapText: "겹침 제외 \(durationText(contribution.nonOverlappingSeconds)) · 겹침 \(durationText(contribution.overlappingSeconds))",
                statusText: statusText(contribution.status),
                selectedInputID: selected?.inputId,
                histories: histories,
                stationText: contribution.station.map { "참고 측정소: \($0.name)" },
                inputText: inputText(contribution),
                provenanceText: provenanceValue.map {
                    provenanceText($0, contribution: contribution)
                },
                fullInputIDText: contribution.selectedInputId.map { "계산 식별자: \($0)" },
                pm25: pollutant(
                    "PM2.5",
                    contribution.pollutants.pm25,
                    totalDose: report.pollutants.pm25.doseUg,
                    showContribution: true
                ),
                pm10: pollutant(
                    "PM10",
                    contribution.pollutants.pm10,
                    totalDose: report.pollutants.pm10.doseUg,
                    showContribution: true
                )
            )
        }
        return TripDailyReportResultItem(
            scopeText: "\(snapshot.date) · \(originText(snapshot.captureOrigin))",
            recordedText: "완료 이동 기록 \(durationText(report.recordedSeconds))",
            overlapText: "겹쳐서 미산정한 시간 \(durationText(report.overlappingSeconds))",
            virtualSourceText: snapshot.captureOrigin == .device
                ? nil
                : "가상 기록 범위입니다. 현장 정확도를 뜻하지 않습니다.",
            pm25: pollutant("PM2.5", report.pollutants.pm25),
            pm10: pollutant("PM10", report.pollutants.pm10),
            trips: trips,
            intervals: report.intervals.map {
                TripDailyReportIntervalItem(
                    id: $0.id,
                    rangeText: rangeText($0.startedAt, $0.endedAt),
                    statusText: intervalText($0)
                )
            }
        )
    }

    static func pollutant(
        _ title: String,
        _ value: PollutantExposure,
        totalDose: Double? = nil,
        showContribution: Bool = false
    ) -> TripDailyReportPollutantItem {
        let doseText: String
        if let dose = value.doseUg {
            let amount = "\(decimalText(dose)) µg"
            doseText = value.coverage == .partial
                ? "산정 가능한 구간의 소계 \(amount)"
                : "합계 \(amount)"
        } else {
            doseText = "산정 결과 없음"
        }
        return TripDailyReportPollutantItem(
            title: title,
            doseText: doseText,
            coverageText: coverageText(value),
            modeledText: "모델 농도 적용 \(durationText(value.modeledConcentrationSeconds))",
            sourceText: nil,
            contributionText: showContribution
                ? contributionText(value.doseUg, totalDose: totalDose)
                : nil
        )
    }

    static func contributionText(_ dose: Double?, totalDose: Double?) -> String? {
        guard totalDose != nil else { return dose == nil ? "전체 합계 기여도 미산정" : nil }
        guard let totalDose, totalDose > 0 else { return "전체 합계 기여도 없음" }
        guard let dose else { return "전체 합계 기여도 미산정" }
        return "전체 합계 기여도 \(decimalText(dose / totalDose * 100))%"
    }

    static func coverageText(_ value: PollutantExposure) -> String {
        let ratio = value.scopeSeconds > 0
            ? decimalText(value.calculatedSeconds / value.scopeSeconds * 100)
            : "0"
        return "산정 \(durationText(value.calculatedSeconds)) / 기록 \(durationText(value.scopeSeconds)) (\(ratio)%)"
    }

    static func sourceText(_ sources: [ConcentrationSourceReference]) -> String? {
        guard !sources.isEmpty else { return nil }
        return "농도 출처 " + sources.map {
            "\($0.sourceId) · \($0.sourceVersion)"
        }.joined(separator: ", ")
    }

    static func provenanceText(
        _ value: TripDailyReportProcessor.Provenance,
        contribution: DailyTripReportTripContribution
    ) -> String {
        let source = switch value.source {
        case .publicAirKorea: "AirKorea 공공 관측"
        case .syntheticFixture: "합성 시험 관측"
        }
        let collection = switch value.collectionStatus {
        case .never: "수집 전"
        case .started: "수집 중"
        case .succeeded: "수집 성공"
        case .failed: "최근 수집 실패·저장 자료 사용"
        }
        let references = sourceText(
            contribution.pollutants.pm25.sourceReferences
                + contribution.pollutants.pm10.sourceReferences
        )
        return [
            "\(source) · 원 관측 의미 검증 대기 · \(collection)",
            references,
            "정책 \(value.policyVersion) · 모델 \(value.modelVersion)",
        ].compactMap { $0 }.joined(separator: " · ")
    }

    static func statusText(_ status: DailyTripReportTripStatus) -> String {
        switch status {
        case .calculated: "선택한 저장 계산을 현재 이동에 적용"
        case .notSelected: "계산 이력을 선택하지 않아 미산정"
        case .selectionMissing: "선택한 계산이 삭제되어 다시 선택 필요"
        case .selectionIdentityChanged: "계산 이력 상태가 바뀌어 다시 선택 필요"
        case .archiveUnreadable: "저장한 계산을 읽을 수 없어 미산정"
        case .archiveUnsupported: "현재 앱에서 지원하지 않는 계산이라 미산정"
        case .tripRevisionChanged: "이동 수정 전 계산이라 미산정"
        case .segmentRevisionChanged: "구간 수정 전 계산이라 미산정"
        case .tripSnapshotMismatch: "저장 당시 이동 범위와 달라 미산정"
        case .syntheticArchiveExcluded: "실제 기기 범위에서 가상 계산을 제외"
        }
    }

    static func intervalText(_ interval: DailyTripReportInterval) -> String {
        switch interval.status {
        case .calculated: "산정"
        case .overlappingTrips: "이동 \(interval.activeTripIds.count)개가 겹쳐 미산정"
        case .unavailable: interval.tripStatus.map(statusText) ?? "미산정"
        }
    }

    static func inputText(_ value: DailyTripReportTripContribution) -> String? {
        guard let station = value.station, let age = value.ageYears, let intensity = value.intensity else {
            return nil
        }
        let ageText = age.rounded() == age ? String(Int(age)) : String(age)
        let intensityText: String = switch intensity {
        case .sedentaryPassive: "안정·수동"
        case .light: "가벼운 강도"
        case .moderate: "중간 강도"
        case .high: "높은 강도"
        }
        return "\(station.name) · 연령 \(ageText) · \(intensityText)"
    }

    static func durationText(_ raw: TimeInterval) -> String {
        if raw > 0, raw < 1 { return "1초 미만" }
        let seconds = max(0, Int(raw.rounded(.down)))
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let remainder = seconds % 60
        if hours > 0 { return "\(hours)시간 \(minutes)분 \(remainder)초" }
        if minutes > 0 { return "\(minutes)분 \(remainder)초" }
        return "\(remainder)초"
    }

    static func decimalText(_ value: Double) -> String {
        if value == 0 { return "0" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.numberStyle = .decimal
        formatter.maximumSignificantDigits = 8
        formatter.minimumSignificantDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func rangeText(_ start: Date, _ end: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "MM.dd HH:mm:ss"
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    static func dateTimeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: SQLiteTripStore.supportedTimeZone)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func originText(_ value: CaptureOrigin) -> String {
        switch value {
        case .device: "실제 기기 기록"
        case .simulator: "시뮬레이터 기록"
        case .uiTest: "UI 시험 기록"
        }
    }

    static func userMessage(_ error: Error) -> String {
        if let value = error as? TripStoreError {
            return switch value {
            case .tooManyDailyTripReportTrips: "해당 날짜의 이동이 너무 많아 리포트를 만들 수 없습니다."
            case .tooManyDailyTripReportHeaders: "저장한 계산 이력이 너무 많아 리포트를 만들 수 없습니다."
            case .tooManyDailyTripReportSelections: "선택한 계산 이력이 너무 많습니다."
            case .dailyTripReportArchiveLimitExceeded: "선택한 계산 자료가 너무 커서 한 번에 읽을 수 없습니다."
            default: "하루 이동 자료를 확인할 수 없습니다. 잠금 해제 후 다시 시도해 주세요."
            }
        }
        if error is DailyTripExposureReportError {
            return "저장한 계산 자료를 안전하게 합칠 수 없습니다. 각 이동의 계산 이력을 확인해 주세요."
        }
        return "하루 이동 리포트를 만들 수 없습니다."
    }
}
