import XCTest
@testable import Deulsum

@MainActor
final class PublicObservationReferenceTests: XCTestCase {
    func testConfigurationRequiresExactPairAndRestrictsLocalHTTPToDebugPolicy() throws {
        XCTAssertEqual(
            PublicObservationReferenceConfiguration.validate(baseURL: nil, regionID: nil),
            .notConfigured
        )
        XCTAssertEqual(
            PublicObservationReferenceConfiguration.validate(
                baseURL: "https://air.example.test",
                regionID: nil
            ),
            .invalid
        )
        XCTAssertEqual(
            PublicObservationReferenceConfiguration.validate(
                baseURL: "https://air.example.test",
                regionID: "seoul\n"
            ),
            .invalid
        )
        XCTAssertEqual(
            PublicObservationReferenceConfiguration.validate(
                baseURL: "http://127.0.0.1:8787",
                regionID: "seoul",
                allowsLocalHTTP: false
            ),
            .invalid
        )
        guard case let .configured(configuration) = PublicObservationReferenceConfiguration.validate(
            baseURL: "http://localhost:8787/",
            regionID: "seoul.jongno",
            allowsLocalHTTP: true
        ) else {
            return XCTFail("Expected explicit local DEBUG configuration")
        }
        XCTAssertEqual(configuration.baseURL.absoluteString, "http://localhost:8787")
        XCTAssertEqual(configuration.regionID, "seoul.jongno")
    }

    func testClientUsesOutwardMillisecondRangeAndPreservesZeroMissingRawAndFailedCache() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z").addingTimeInterval(0.1234)
        let end = Self.utc("2026-09-14T01:20:00Z").addingTimeInterval(0.5671)
        let range = try AirDataObservationReferenceClient.queryRange(startedAt: start, endedAt: end)
        XCTAssertEqual(range.fromText, "2026-09-14T00:30:00.123Z")
        XCTAssertEqual(range.toText, "2026-09-14T02:20:00.568Z")

        let transport = ObservationTransport(
            data: Self.responseData(
                from: range.fromText,
                to: range.toText,
                collectionStatus: "failed",
                lastErrorCode: "upstream_timeout"
            )
        )
        let client = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: transport
        )
        let result = try await client.fetch(tripStartedAt: start, tripEndedAt: end)

        let requests = await transport.requests()
        let request = try XCTUnwrap(requests.first)
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/v1/observations")
        XCTAssertEqual(Self.query(components, "regionId"), "seoul-jongno")
        XCTAssertEqual(Self.query(components, "from"), range.fromText)
        XCTAssertEqual(Self.query(components, "to"), range.toText)
        XCTAssertNil(Self.query(components, "tripId"))
        XCTAssertEqual(result.collectionStatus, "failed")
        XCTAssertEqual(result.items.count, 2)
        let pm25 = try XCTUnwrap(result.items.first(where: { $0.pollutant == "pm25" }))
        let pm10 = try XCTUnwrap(result.items.first(where: { $0.pollutant == "pm10" }))
        XCTAssertEqual(pm25.valueUgPerM3, 0)
        XCTAssertEqual(pm25.rawFlagPresent, true)
        XCTAssertNil(pm25.rawFlag)
        XCTAssertEqual(pm25.stationNameOrigin, "request_scope")
        XCTAssertNil(pm10.valueUgPerM3)
        XCTAssertEqual(pm10.quality, .missing)

        let newlineError = Self.responseData(
            from: range.fromText,
            to: range.toText,
            collectionStatus: "failed",
            lastErrorCode: "upstream_timeout"
        ).replacingUTF8("upstream_timeout", with: "upstream_timeout\\n", once: true)
        let invalidCollectionClient = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(data: newlineError)
        )
        await XCTAssertThrowsErrorAsync {
            _ = try await invalidCollectionClient.fetch(tripStartedAt: start, tripEndedAt: end)
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .invalidResponse)
        }
    }

    func testClientAcceptsSucceededCollectionWithSuccessAfterAttempt() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")
        let range = try AirDataObservationReferenceClient.queryRange(startedAt: start, endedAt: end)
        let lastAttemptAt = Self.utc("2026-09-14T01:04:00.000Z")
        let lastSuccessAt = Self.utc("2026-09-14T01:05:00.000Z")
        XCTAssertGreaterThan(lastSuccessAt, lastAttemptAt)

        let client = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(
                data: Self.responseData(from: range.fromText, to: range.toText)
            )
        )
        let result = try await client.fetch(tripStartedAt: start, tripEndedAt: end)

        XCTAssertEqual(result.collectionStatus, "succeeded")
        XCTAssertEqual(result.items.count, 2)
    }

    func testSevenDayLimitAndInvalidTripNeverReachTransport() async throws {
        let transport = ObservationTransport(data: Data())
        let client = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: transport
        )
        let start = Self.utc("2026-09-01T00:00:00Z")

        await XCTAssertThrowsErrorAsync {
            _ = try await client.fetch(
                tripStartedAt: start,
                tripEndedAt: start.addingTimeInterval(7 * 24 * 60 * 60)
            )
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .timeRangeTooLong)
        }
        await XCTAssertThrowsErrorAsync {
            _ = try await client.fetch(tripStartedAt: start, tripEndedAt: start)
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .invalidTimeRange)
        }
        let requestCount = await transport.requests().count
        XCTAssertEqual(requestCount, 0)
    }

    func testClientRejectsRawTimeObservedAtMismatchAndLogicalIdentityDuplicate() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")
        let range = try AirDataObservationReferenceClient.queryRange(startedAt: start, endedAt: end)
        let mismatched = Self.responseData(from: range.fromText, to: range.toText)
            .replacingUTF8("2026-09-14T01:00:00.000Z", with: "2026-09-14T01:01:00.000Z", once: true)
        let mismatchClient = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(data: mismatched)
        )
        await XCTAssertThrowsErrorAsync {
            _ = try await mismatchClient.fetch(tripStartedAt: start, tripEndedAt: end)
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .invalidResponse)
        }

        let duplicated = Self.responseData(from: range.fromText, to: range.toText, duplicatePM25Identity: true)
        let duplicateClient = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(data: duplicated)
        )
        await XCTAssertThrowsErrorAsync {
            _ = try await duplicateClient.fetch(tripStartedAt: start, tripEndedAt: end)
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .invalidResponse)
        }
    }

    func testClientAcceptsOnlyExplicitEmptyStatusForAnEmptyWireResult() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")
        let range = try AirDataObservationReferenceClient.queryRange(startedAt: start, endedAt: end)
        let emptyData = Self.emptyResponseData(from: range.fromText, to: range.toText)
        let client = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(data: emptyData)
        )
        let result = try await client.fetch(tripStartedAt: start, tripEndedAt: end)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.collectionStatus, "never")

        let contradictory = emptyData.replacingUTF8(
            "\"status\":\"empty\"",
            with: "\"status\":\"available\"",
            once: true
        )
        let invalid = AirDataObservationReferenceClient(
            configuration: Self.configuration,
            transport: ObservationTransport(data: contradictory)
        )
        await XCTAssertThrowsErrorAsync {
            _ = try await invalid.fetch(tripStartedAt: start, tripEndedAt: end)
        } verify: { error in
            XCTAssertEqual(error as? PublicObservationReferenceClientError, .invalidResponse)
        }
    }

    func testCoordinatorSeparatesLocalReadyReportFromReferenceFailureAndDropsLateResult() async throws {
        let gate = ObservationGate()
        let coordinator = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(Self.configuration),
            client: gate
        )
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")

        let task = Task { await coordinator.load(tripID: "trip-a", startedAt: start, endedAt: end) }
        await gate.waitUntilRequested()
        XCTAssertEqual(coordinator.viewState.status, .loading)
        XCTAssertNil(coordinator.viewState.result)
        coordinator.invalidate()
        await gate.release(Self.referenceResult(start: start, end: end, value: 0.000_000_4))
        await task.value
        XCTAssertEqual(coordinator.viewState.status, .idle)
        XCTAssertNil(coordinator.viewState.result)

        let failing = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(Self.configuration),
            client: FailingObservationLoader()
        )
        await failing.load(tripID: "trip-b", startedAt: start, endedAt: end)
        XCTAssertEqual(failing.viewState.status, .failure)
        XCTAssertNil(failing.viewState.result)
    }

    func testCoordinatorKeepsNonzeroTinyValueDistinctFromZero() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")
        let coordinator = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(Self.configuration),
            client: ImmediateObservationLoader(result: Self.referenceResult(start: start, end: end, value: 0.000_000_4))
        )
        await coordinator.load(tripID: "trip", startedAt: start, endedAt: end)
        XCTAssertEqual(coordinator.viewState.status, .available)
        let valueText = try XCTUnwrap(coordinator.viewState.result?.items.first?.valueText)
        XCTAssertTrue(valueText.contains("µg/m³"))
        XCTAssertFalse(valueText.hasPrefix("0 "))
    }

    func testCoordinatorKeepsConfigurationAndEmptyStatesDistinctWithoutOldItems() async throws {
        let start = Self.utc("2026-09-14T00:30:00Z")
        let end = Self.utc("2026-09-14T01:20:00Z")
        let notConfigured = TripPublicObservationReferenceCoordinator()
        await notConfigured.load(tripID: "trip", startedAt: start, endedAt: end)
        XCTAssertEqual(notConfigured.viewState.status, .notConfigured)
        XCTAssertNil(notConfigured.viewState.result)

        var emptyResult = Self.referenceResult(start: start, end: end, value: 1)
        emptyResult = PublicObservationReferenceResult(
            source: emptyResult.source,
            stationID: emptyResult.stationID,
            stationName: emptyResult.stationName,
            regionID: emptyResult.regionID,
            requestedFrom: emptyResult.requestedFrom,
            requestedTo: emptyResult.requestedTo,
            requestedFromText: emptyResult.requestedFromText,
            requestedToText: emptyResult.requestedToText,
            collectionStatus: emptyResult.collectionStatus,
            items: []
        )
        let empty = TripPublicObservationReferenceCoordinator(
            configurationState: .configured(Self.configuration),
            client: ImmediateObservationLoader(result: emptyResult)
        )
        await empty.load(tripID: "trip", startedAt: start, endedAt: end)
        XCTAssertEqual(empty.viewState.status, .empty)
        XCTAssertEqual(empty.viewState.result?.items, [])
    }
}

private extension PublicObservationReferenceTests {
    static let configuration = PublicObservationReferenceConfiguration(
        baseURL: URL(string: "https://air.example.test")!,
        regionID: "seoul-jongno"
    )

    static func query(_ components: URLComponents, _ name: String) -> String? {
        components.queryItems?.first(where: { $0.name == name })?.value
    }

    static func utc(_ value: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".")
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter.date(from: value)!
    }

    static func responseData(
        from: String,
        to: String,
        collectionStatus: String = "succeeded",
        lastErrorCode: String? = nil,
        duplicatePM25Identity: Bool = false
    ) -> Data {
        let collectionError = lastErrorCode.map { "\"\($0)\"" } ?? "null"
        let lastSuccessAt = collectionStatus == "succeeded"
            ? "2026-09-14T01:05:00.000Z"
            : "2026-09-14T00:05:00.000Z"
        let duplicate = duplicatePM25Identity ? """
        ,{
          "id":"duplicate-id","revision":2,"sourceId":"airkorea","stationId":"station-1",
          "stationName":"종로구","stationNameOrigin":"response_match","regionId":"seoul-jongno",
          "environment":"outdoor","pollutant":"pm25","unit":"ug/m3","rawTime":"2026-09-14 10:00",
          "observedAt":"2026-09-14T01:00:00.000Z","timeZoneAssumption":"Asia/Seoul",
          "rawValue":{"present":true,"value":"0"},"rawFlag":{"present":true,"value":null},
          "value":0,"quality":{"status":"value_unverified","reason":"semantic_validation_pending"},
          "receivedAt":"2026-09-14T01:02:00.000Z","lastReceivedAt":"2026-09-14T01:03:00.000Z",
          "adapterVersion":"airkorea-outdoor-v1","semanticValidation":"pending","exposureEligible":false,
          "intervalStart":null,"intervalEnd":null
        }
        """ : ""
        return Data("""
        {
          "status":"available","region":{"id":"seoul-jongno","stationId":"station-1","stationName":"종로구"},
          "range":{"from":"\(from)","to":"\(to)","semantics":"[from,to)"},
          "source":{"id":"airkorea","adapterVersion":"airkorea-outdoor-v1"},
          "semanticValidation":"pending","exposureEligible":false,"intervalStart":null,"intervalEnd":null,
          "collection":{"lastAttemptAt":"2026-09-14T01:04:00.000Z","lastSuccessAt":"\(lastSuccessAt)","lastStatus":"\(collectionStatus)","lastErrorCode":\(collectionError)},
          "items":[
            {
              "id":"pm25-id","revision":1,"sourceId":"airkorea","stationId":"station-1",
              "stationName":"종로구","stationNameOrigin":"request_scope","regionId":"seoul-jongno",
              "environment":"outdoor","pollutant":"pm25","unit":"ug/m3","rawTime":"2026-09-14 10:00",
              "observedAt":"2026-09-14T01:00:00.000Z","timeZoneAssumption":"Asia/Seoul",
              "rawValue":{"present":true,"value":"0"},"rawFlag":{"present":true,"value":null},
              "value":0,"quality":{"status":"value_unverified","reason":"semantic_validation_pending"},
              "receivedAt":"2026-09-14T01:02:00.000Z","lastReceivedAt":"2026-09-14T01:03:00.000Z",
              "adapterVersion":"airkorea-outdoor-v1","semanticValidation":"pending","exposureEligible":false,
              "intervalStart":null,"intervalEnd":null
            },
            {
              "id":"pm10-id","revision":1,"sourceId":"airkorea","stationId":"station-1",
              "stationName":"종로구","stationNameOrigin":"response_match","regionId":"seoul-jongno",
              "environment":"outdoor","pollutant":"pm10","unit":"ug/m3","rawTime":"2026-09-14 10:00",
              "observedAt":"2026-09-14T01:00:00.000Z","timeZoneAssumption":"Asia/Seoul",
              "rawValue":{"present":true,"value":null},"rawFlag":{"present":true,"value":null},
              "value":null,"quality":{"status":"missing","reason":"upstream_missing_value"},
              "receivedAt":"2026-09-14T01:02:00.000Z","lastReceivedAt":"2026-09-14T01:03:00.000Z",
              "adapterVersion":"airkorea-outdoor-v1","semanticValidation":"pending","exposureEligible":false,
              "intervalStart":null,"intervalEnd":null
            }
            \(duplicate)
          ]
        }
        """.utf8)
    }

    static func emptyResponseData(from: String, to: String) -> Data {
        Data("""
        {
          "status":"empty","region":{"id":"seoul-jongno","stationId":"station-1","stationName":"종로구"},
          "range":{"from":"\(from)","to":"\(to)","semantics":"[from,to)"},
          "source":{"id":"airkorea","adapterVersion":"airkorea-outdoor-v1"},
          "semanticValidation":"pending","exposureEligible":false,"intervalStart":null,"intervalEnd":null,
          "collection":{"lastAttemptAt":null,"lastSuccessAt":null,"lastStatus":"never","lastErrorCode":null},
          "items":[]
        }
        """.utf8)
    }

    static func referenceResult(start: Date, end: Date, value: Double) -> PublicObservationReferenceResult {
        let range = try! AirDataObservationReferenceClient.queryRange(startedAt: start, endedAt: end)
        return PublicObservationReferenceResult(
            source: .uiTestFixture,
            stationID: "station",
            stationName: "합성 관측소",
            regionID: "region",
            requestedFrom: range.from,
            requestedTo: range.to,
            requestedFromText: range.fromText,
            requestedToText: range.toText,
            collectionStatus: "succeeded",
            items: [
                PublicObservationReferenceItem(
                    id: "item",
                    revision: 1,
                    sourceID: "synthetic_airkorea",
                    adapterVersion: "synthetic-airkorea-outdoor-v1",
                    stationID: "station",
                    rawTime: "2026-09-14 10:00",
                    observedAt: utc("2026-09-14T01:00:00Z"),
                    timeZoneAssumption: "Asia/Seoul",
                    receivedAt: utc("2026-09-14T01:01:00Z"),
                    lastReceivedAt: utc("2026-09-14T01:01:00Z"),
                    pollutant: "pm25",
                    unit: "ug/m3",
                    stationNameOrigin: "request_scope",
                    rawValuePresent: true,
                    rawValue: String(value),
                    rawFlagPresent: true,
                    rawFlag: nil,
                    valueUgPerM3: value,
                    quality: .valueUnverified,
                    qualityReason: "semantic_validation_pending",
                    semanticValidationStatus: "pending",
                    exposureEligible: false,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                ),
            ]
        )
    }
}

private actor ObservationTransport: PublicObservationHTTPTransport {
    private let data: Data
    private var capturedRequests: [URLRequest] = []

    init(data: Data) { self.data = data }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        capturedRequests.append(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["content-type": "application/json", "cache-control": "no-store"]
        )!
        return (data, response)
    }

    func requests() -> [URLRequest] { capturedRequests }
}

private actor ObservationGate: PublicObservationReferenceLoading {
    private var continuation: CheckedContinuation<PublicObservationReferenceResult, Error>?
    private var waiter: CheckedContinuation<Void, Never>?

    func fetch(tripStartedAt: Date, tripEndedAt: Date) async throws -> PublicObservationReferenceResult {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            waiter?.resume()
            waiter = nil
        }
    }

    func waitUntilRequested() async {
        if continuation != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release(_ result: PublicObservationReferenceResult) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

private struct ImmediateObservationLoader: PublicObservationReferenceLoading {
    let result: PublicObservationReferenceResult
    func fetch(tripStartedAt: Date, tripEndedAt: Date) async throws -> PublicObservationReferenceResult {
        result
    }
}

private struct FailingObservationLoader: PublicObservationReferenceLoading {
    func fetch(tripStartedAt: Date, tripEndedAt: Date) async throws -> PublicObservationReferenceResult {
        throw PublicObservationReferenceClientError.transportUnavailable
    }
}

private extension Data {
    func replacingUTF8(_ original: String, with replacement: String, once: Bool) -> Data {
        let text = String(decoding: self, as: UTF8.self)
        if once, let range = text.range(of: original) {
            var changed = text
            changed.replaceSubrange(range, with: replacement)
            return Data(changed.utf8)
        }
        return Data(text.replacingOccurrences(of: original, with: replacement).utf8)
    }
}

@MainActor
private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    verify: (Error) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {
        verify(error)
    }
}
