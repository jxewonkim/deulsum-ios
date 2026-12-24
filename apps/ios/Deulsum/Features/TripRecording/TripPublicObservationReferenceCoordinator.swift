import Foundation

enum TripPublicObservationReferenceStatus: Equatable {
    case idle
    case notConfigured
    case invalidConfiguration
    case loading
    case available
    case empty
    case unavailable
    case failure
}

struct TripPublicObservationReferenceViewState: Equatable {
    var status: TripPublicObservationReferenceStatus = .idle
    var result: TripPublicObservationReferencePresentation?
    var message: String?
}

struct TripPublicObservationReferencePresentation: Equatable {
    let tripID: String
    let stationName: String
    let sourceText: String
    let rangeText: String
    let collectionText: String
    let items: [TripPublicObservationReferenceItem]
}

struct TripPublicObservationReferenceItem: Equatable, Identifiable {
    let id: String
    let pollutantText: String
    let valueText: String
    let rawTimeText: String
    let receivedAtText: String
    let qualityText: String
}

@MainActor
final class TripPublicObservationReferenceCoordinator: ObservableObject {
    @Published private(set) var viewState: TripPublicObservationReferenceViewState
    private(set) var acceptedResult: PublicObservationReferenceResult?

    private let configurationState: PublicObservationReferenceConfigurationState
    private let client: (any PublicObservationReferenceLoading)?
    private var generation: UInt64 = 0
    private var activeTripID: String?

    init(
        configurationState: PublicObservationReferenceConfigurationState = .notConfigured,
        client: (any PublicObservationReferenceLoading)? = nil
    ) {
        self.configurationState = configurationState
        switch configurationState {
        case .notConfigured:
            viewState = TripPublicObservationReferenceViewState(status: .notConfigured)
            self.client = nil
        case .invalid:
            viewState = TripPublicObservationReferenceViewState(status: .invalidConfiguration)
            self.client = nil
        case let .configured(configuration):
            viewState = TripPublicObservationReferenceViewState()
            self.client = client ?? AirDataObservationReferenceClient(configuration: configuration)
        }
    }

    func load(tripID: String, startedAt: Date, endedAt: Date) async {
        generation &+= 1
        let expectedGeneration = generation
        acceptedResult = nil
        guard let client else {
            activeTripID = nil
            publishConfigurationState()
            return
        }
        activeTripID = tripID
        viewState = TripPublicObservationReferenceViewState(status: .loading)
        do {
            let result = try await client.fetch(tripStartedAt: startedAt, tripEndedAt: endedAt)
            guard isCurrent(expectedGeneration, tripID: tripID) else { return }
            activeTripID = nil
            acceptedResult = result
            let presentation = Self.present(result, tripID: tripID)
            viewState = TripPublicObservationReferenceViewState(
                status: presentation.items.isEmpty ? .empty : .available,
                result: presentation,
                message: presentation.items.isEmpty
                    ? "이 조회 시간범위에 저장된 실외 관측 자료가 없습니다."
                    : nil
            )
        } catch is CancellationError {
            if isCurrent(expectedGeneration, tripID: tripID) {
                activeTripID = nil
                acceptedResult = nil
                publishConfigurationState()
            }
            return
        } catch let error as PublicObservationReferenceClientError {
            guard isCurrent(expectedGeneration, tripID: tripID) else { return }
            activeTripID = nil
            acceptedResult = nil
            switch error {
            case .invalidTimeRange, .timeRangeTooLong:
                viewState = TripPublicObservationReferenceViewState(
                    status: .unavailable,
                    message: "이 이동은 한 번에 조회할 수 있는 시간범위를 벗어납니다."
                )
            default:
                viewState = TripPublicObservationReferenceViewState(
                    status: .failure,
                    message: "실외 관측 참고 자료를 불러오지 못했습니다. 잠시 후 다시 시도해 주세요."
                )
            }
        } catch {
            guard isCurrent(expectedGeneration, tripID: tripID) else { return }
            activeTripID = nil
            acceptedResult = nil
            viewState = TripPublicObservationReferenceViewState(
                status: .failure,
                message: "실외 관측 참고 자료를 불러오지 못했습니다. 잠시 후 다시 시도해 주세요."
            )
        }
    }

    func invalidate() {
        generation &+= 1
        activeTripID = nil
        acceptedResult = nil
        publishConfigurationState()
    }

    private func isCurrent(_ expectedGeneration: UInt64, tripID: String) -> Bool {
        generation == expectedGeneration && activeTripID == tripID
    }

    private func publishConfigurationState() {
        switch configurationState {
        case .notConfigured:
            viewState = TripPublicObservationReferenceViewState(status: .notConfigured)
        case .invalid:
            viewState = TripPublicObservationReferenceViewState(status: .invalidConfiguration)
        case .configured:
            viewState = TripPublicObservationReferenceViewState()
        }
    }
}

private extension TripPublicObservationReferenceCoordinator {
    static func present(
        _ result: PublicObservationReferenceResult,
        tripID: String
    ) -> TripPublicObservationReferencePresentation {
        TripPublicObservationReferencePresentation(
            tripID: tripID,
            stationName: result.stationName,
            sourceText: sourceText(result.source),
            rangeText: "\(result.requestedFromText) – \(result.requestedToText)",
            collectionText: collectionText(result.collectionStatus),
            items: result.items.map { item in
                TripPublicObservationReferenceItem(
                    id: "\(item.id):\(item.revision)",
                    pollutantText: item.pollutant == "pm25" ? "PM2.5" : "PM10",
                    valueText: valueText(item),
                    rawTimeText: item.rawTime,
                    receivedAtText: utcText(item.receivedAt),
                    qualityText: qualityText(item.quality)
                )
            }
        )
    }

    static func sourceText(_ source: PublicObservationReferenceSource) -> String {
        switch source {
        case .airKoreaServer: "AirKorea 공공 관측"
#if DEBUG
        case .uiTestFixture: "UI 시험용 합성 관측"
#endif
        }
    }

    static func valueText(_ item: PublicObservationReferenceItem) -> String {
        switch item.quality {
        case .valueUnverified:
            guard let value = item.valueUgPerM3 else { return "자료 없음" }
            return "\(decimalText(value)) µg/m³"
        case .missing:
            return "자료 없음"
        case .invalidValue:
            return "값 확인 필요"
        case .flagged:
            return "상태 확인 필요"
        }
    }

    static func qualityText(_ quality: PublicObservationReferenceQuality) -> String {
        switch quality {
        case .valueUnverified: "숫자 형식 확인 · 적용 검토 전"
        case .missing: "자료 없음"
        case .invalidValue: "원 자료 값 확인 필요"
        case .flagged: "원 자료 상태 확인 필요"
        }
    }

    static func collectionText(_ status: String) -> String {
        switch status {
        case "succeeded": "저장된 수집 자료"
        case "failed": "마지막 수집 실패 · 이전 저장 자료"
        case "started": "수집 진행 기록 있음"
        default: "수집 이력 없음"
        }
    }

    static func decimalText(_ value: Double) -> String {
        if value != 0, abs(value) < 0.000_001 {
            return String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.numberStyle = .decimal
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = 15
        formatter.minimumSignificantDigits = 1
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func utcText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss 'UTC'"
        return formatter.string(from: date)
    }
}

#if DEBUG
struct UITestPublicObservationReferenceClient: PublicObservationReferenceLoading {
    func fetch(
        tripStartedAt: Date,
        tripEndedAt: Date
    ) async throws -> PublicObservationReferenceResult {
        let range = try AirDataObservationReferenceClient.queryRange(
            startedAt: tripStartedAt,
            endedAt: tripEndedAt
        )
        let observedAt = min(
            range.to.addingTimeInterval(-0.001),
            tripStartedAt.addingTimeInterval(600)
        )
        let receivedAt = observedAt.addingTimeInterval(120)
        return PublicObservationReferenceResult(
            source: .uiTestFixture,
            stationID: "ui-test-airkorea-station",
            stationName: "UI 시험용 합성 관측소",
            regionID: "ui-test-region",
            requestedFrom: range.from,
            requestedTo: range.to,
            requestedFromText: range.fromText,
            requestedToText: range.toText,
            collectionStatus: "succeeded",
            items: [
                PublicObservationReferenceItem(
                    id: "ui-test-pm25",
                    revision: 1,
                    sourceID: "synthetic_airkorea",
                    adapterVersion: "synthetic-airkorea-outdoor-v1",
                    stationID: "ui-test-airkorea-station",
                    rawTime: "2026-09-11 00:00",
                    observedAt: observedAt,
                    timeZoneAssumption: "Asia/Seoul",
                    receivedAt: receivedAt,
                    lastReceivedAt: receivedAt,
                    pollutant: "pm25",
                    unit: "ug/m3",
                    stationNameOrigin: "request_scope",
                    rawValuePresent: true,
                    rawValue: "0",
                    rawFlagPresent: true,
                    rawFlag: nil,
                    valueUgPerM3: 0,
                    quality: .valueUnverified,
                    qualityReason: "semantic_validation_pending",
                    semanticValidationStatus: "pending",
                    exposureEligible: false,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                ),
                PublicObservationReferenceItem(
                    id: "ui-test-pm10",
                    revision: 1,
                    sourceID: "synthetic_airkorea",
                    adapterVersion: "synthetic-airkorea-outdoor-v1",
                    stationID: "ui-test-airkorea-station",
                    rawTime: "2026-09-11 00:00",
                    observedAt: observedAt,
                    timeZoneAssumption: "Asia/Seoul",
                    receivedAt: receivedAt,
                    lastReceivedAt: receivedAt,
                    pollutant: "pm10",
                    unit: "ug/m3",
                    stationNameOrigin: "request_scope",
                    rawValuePresent: true,
                    rawValue: nil,
                    rawFlagPresent: true,
                    rawFlag: nil,
                    valueUgPerM3: nil,
                    quality: .missing,
                    qualityReason: "upstream_missing_value",
                    semanticValidationStatus: "pending",
                    exposureEligible: false,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                ),
                PublicObservationReferenceItem(
                    id: "ui-test-pm25-next-hour",
                    revision: 1,
                    sourceID: "synthetic_airkorea",
                    adapterVersion: "synthetic-airkorea-outdoor-v1",
                    stationID: "ui-test-airkorea-station",
                    rawTime: "2026-09-11 01:00",
                    observedAt: observedAt.addingTimeInterval(3_600),
                    timeZoneAssumption: "Asia/Seoul",
                    receivedAt: receivedAt.addingTimeInterval(3_600),
                    lastReceivedAt: receivedAt.addingTimeInterval(3_600),
                    pollutant: "pm25",
                    unit: "ug/m3",
                    stationNameOrigin: "request_scope",
                    rawValuePresent: true,
                    rawValue: "10",
                    rawFlagPresent: true,
                    rawFlag: nil,
                    valueUgPerM3: 10,
                    quality: .valueUnverified,
                    qualityReason: "semantic_validation_pending",
                    semanticValidationStatus: "pending",
                    exposureEligible: false,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                ),
                PublicObservationReferenceItem(
                    id: "ui-test-pm10-next-hour",
                    revision: 1,
                    sourceID: "synthetic_airkorea",
                    adapterVersion: "synthetic-airkorea-outdoor-v1",
                    stationID: "ui-test-airkorea-station",
                    rawTime: "2026-09-11 01:00",
                    observedAt: observedAt.addingTimeInterval(3_600),
                    timeZoneAssumption: "Asia/Seoul",
                    receivedAt: receivedAt.addingTimeInterval(3_600),
                    lastReceivedAt: receivedAt.addingTimeInterval(3_600),
                    pollutant: "pm10",
                    unit: "ug/m3",
                    stationNameOrigin: "request_scope",
                    rawValuePresent: true,
                    rawValue: nil,
                    rawFlagPresent: true,
                    rawFlag: nil,
                    valueUgPerM3: nil,
                    quality: .missing,
                    qualityReason: "upstream_missing_value",
                    semanticValidationStatus: "pending",
                    exposureEligible: false,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                ),
            ]
        )
    }
}
#endif
