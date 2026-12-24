import Foundation

enum PublicObservationReferenceSource: Equatable, Sendable {
    case airKoreaServer
#if DEBUG
    case uiTestFixture
#endif
}

enum PublicObservationReferenceQuality: String, Equatable, Sendable {
    case valueUnverified = "value_unverified"
    case missing
    case invalidValue = "invalid_value"
    case flagged
}

struct PublicObservationReferenceItem: Equatable, Identifiable, Sendable {
    let id: String
    let revision: Int
    let sourceID: String
    let adapterVersion: String
    let stationID: String
    let rawTime: String
    let observedAt: Date
    let timeZoneAssumption: String
    let receivedAt: Date
    let lastReceivedAt: Date
    let pollutant: String
    let unit: String
    let stationNameOrigin: String
    let rawValuePresent: Bool
    let rawValue: String?
    let rawFlagPresent: Bool
    let rawFlag: String?
    let valueUgPerM3: Double?
    let quality: PublicObservationReferenceQuality
    let qualityReason: String
    let semanticValidationStatus: String
    let exposureEligible: Bool
    let intervalStartedAt: Date?
    let intervalEndedAt: Date?
}

struct PublicObservationReferenceResult: Equatable, Sendable {
    let source: PublicObservationReferenceSource
    let stationID: String
    let stationName: String
    let regionID: String
    let requestedFrom: Date
    let requestedTo: Date
    let requestedFromText: String
    let requestedToText: String
    let collectionStatus: String
    let items: [PublicObservationReferenceItem]
}

enum PublicObservationReferenceClientError: Error, Equatable, Sendable {
    case invalidTimeRange
    case timeRangeTooLong
    case invalidRequest
    case redirectRejected
    case responseTooLarge
    case timedOut
    case transportUnavailable
    case serverUnavailable
    case invalidResponse
}

protocol PublicObservationReferenceLoading: Sendable {
    func fetch(tripStartedAt: Date, tripEndedAt: Date) async throws -> PublicObservationReferenceResult
}

protocol PublicObservationHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct AirDataObservationReferenceClient: PublicObservationReferenceLoading, Sendable {
    static let maximumBodyBytes = 1_048_576
    static let maximumQueryDuration: TimeInterval = 7 * 24 * 60 * 60
    static let endTimeLookahead: TimeInterval = 60 * 60

    private let configuration: PublicObservationReferenceConfiguration
    private let transport: any PublicObservationHTTPTransport

    init(
        configuration: PublicObservationReferenceConfiguration,
        transport: (any PublicObservationHTTPTransport)? = nil
    ) {
        self.configuration = configuration
        self.transport = transport ?? BoundedEphemeralHTTPTransport(
            maximumBodyBytes: Self.maximumBodyBytes,
            timeout: 10
        )
    }

    func fetch(
        tripStartedAt: Date,
        tripEndedAt: Date
    ) async throws -> PublicObservationReferenceResult {
        let range = try Self.queryRange(startedAt: tripStartedAt, endedAt: tripEndedAt)
        let request = try makeRequest(from: range.fromText, to: range.toText)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as BoundedHTTPTransportError {
            switch error {
            case .redirectRejected: throw PublicObservationReferenceClientError.redirectRejected
            case .responseTooLarge: throw PublicObservationReferenceClientError.responseTooLarge
            case .timedOut: throw PublicObservationReferenceClientError.timedOut
            case .cancelled: throw CancellationError()
            case .unavailable: throw PublicObservationReferenceClientError.transportUnavailable
            }
        } catch let error as URLError where error.code == .timedOut {
            throw PublicObservationReferenceClientError.timedOut
        } catch {
            throw PublicObservationReferenceClientError.transportUnavailable
        }
        guard response.statusCode == 200 else {
            throw PublicObservationReferenceClientError.serverUnavailable
        }
        guard data.count <= Self.maximumBodyBytes,
              response.value(forHTTPHeaderField: "cache-control")?.lowercased() == "no-store",
              response.mimeType?.lowercased() == "application/json"
        else {
            throw PublicObservationReferenceClientError.invalidResponse
        }

        let payload: WireResponse
        do {
            payload = try JSONDecoder().decode(WireResponse.self, from: data)
        } catch {
            throw PublicObservationReferenceClientError.invalidResponse
        }
        return try validate(
            payload,
            requestedFrom: range.from,
            requestedTo: range.to,
            requestedFromText: range.fromText,
            requestedToText: range.toText
        )
    }
}

extension AirDataObservationReferenceClient {
    struct QueryRange: Equatable, Sendable {
        let from: Date
        let to: Date
        let fromText: String
        let toText: String
    }

    static func queryRange(startedAt: Date, endedAt: Date) throws -> QueryRange {
        let start = startedAt.timeIntervalSince1970
        let end = endedAt.timeIntervalSince1970
        guard start.isFinite, end.isFinite, start < end else {
            throw PublicObservationReferenceClientError.invalidTimeRange
        }
        let extendedEnd = end + endTimeLookahead
        let fromMilliseconds = floor(start * 1_000)
        let toMilliseconds = ceil(extendedEnd * 1_000)
        guard fromMilliseconds.isFinite, toMilliseconds.isFinite else {
            throw PublicObservationReferenceClientError.invalidTimeRange
        }
        let from = Date(timeIntervalSince1970: fromMilliseconds / 1_000)
        let to = Date(timeIntervalSince1970: toMilliseconds / 1_000)
        let duration = to.timeIntervalSince(from)
        guard duration > 0 else { throw PublicObservationReferenceClientError.invalidTimeRange }
        guard duration <= maximumQueryDuration else {
            throw PublicObservationReferenceClientError.timeRangeTooLong
        }
        guard let fromText = strictUTCText(from), let toText = strictUTCText(to) else {
            throw PublicObservationReferenceClientError.invalidTimeRange
        }
        return QueryRange(from: from, to: to, fromText: fromText, toText: toText)
    }

    private static func strictUTCText(_ date: Date) -> String? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        let text = formatter.string(from: date)
        return text.count == 24 ? text : nil
    }
}

private extension AirDataObservationReferenceClient {
    struct LogicalIdentity: Hashable {
        let sourceID: String
        let stationID: String
        let pollutant: String
        let observedAt: Date
    }

    func makeRequest(from: String, to: String) throws -> URLRequest {
        let endpoint = configuration.baseURL.appendingPathComponent("v1/observations")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw PublicObservationReferenceClientError.invalidRequest
        }
        components.queryItems = [
            URLQueryItem(name: "regionId", value: configuration.regionID),
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
        ]
        guard let url = components.url else {
            throw PublicObservationReferenceClientError.invalidRequest
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 10
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return request
    }

    func validate(
        _ response: WireResponse,
        requestedFrom: Date,
        requestedTo: Date,
        requestedFromText: String,
        requestedToText: String
    ) throws -> PublicObservationReferenceResult {
        guard response.status == (response.items.isEmpty ? "empty" : "available"),
              response.region.id == configuration.regionID,
              Self.validIdentity(response.region.stationId, maximum: 200),
              Self.validIdentity(response.region.stationName, maximum: 100),
              response.range.from == requestedFromText,
              response.range.to == requestedToText,
              response.range.semantics == "[from,to)",
              response.source.id == "airkorea",
              response.source.adapterVersion == "airkorea-outdoor-v1",
              response.semanticValidation == "pending",
              response.exposureEligible == false,
              response.intervalStart.isNull,
              response.intervalEnd.isNull,
              response.items.count <= 1_000,
              Self.isValidCollection(response.collection)
        else {
            throw PublicObservationReferenceClientError.invalidResponse
        }

        var seenIDs = Set<String>()
        var seenLogicalIdentities = Set<LogicalIdentity>()
        var items: [PublicObservationReferenceItem] = []
        for item in response.items {
            guard seenIDs.insert(item.id).inserted,
                  Self.validIdentity(item.id, maximum: 300),
                  item.revision > 0,
                  item.sourceId == response.source.id,
                  item.adapterVersion == response.source.adapterVersion,
                  item.stationId == response.region.stationId,
                  item.stationName == response.region.stationName,
                  item.stationNameOrigin == "response_match"
                    || item.stationNameOrigin == "request_scope",
                  item.regionId == response.region.id,
                  item.environment == "outdoor",
                  item.pollutant == "pm25" || item.pollutant == "pm10",
                  item.unit == "ug/m3",
                  Self.validRawTime(item.rawTime),
                  item.timeZoneAssumption == "Asia/Seoul",
                  item.semanticValidation == "pending",
                  item.exposureEligible == false,
                  item.intervalStart.isNull,
                  item.intervalEnd.isNull,
                  let observedAt = Self.strictUTCDate(item.observedAt),
                  Self.observedAt(forRawTime: item.rawTime) == observedAt,
                  observedAt >= requestedFrom,
                  observedAt < requestedTo,
                  let receivedAt = Self.strictUTCDate(item.receivedAt),
                  let lastReceivedAt = Self.strictUTCDate(item.lastReceivedAt),
                  receivedAt <= lastReceivedAt,
                  let quality = PublicObservationReferenceQuality(rawValue: item.quality.status),
                  Self.validSlug(item.quality.reason),
                  Self.isConsistent(item: item, quality: quality)
            else {
                throw PublicObservationReferenceClientError.invalidResponse
            }
            let logicalIdentity = LogicalIdentity(
                sourceID: item.sourceId,
                stationID: item.stationId,
                pollutant: item.pollutant,
                observedAt: observedAt
            )
            guard seenLogicalIdentities.insert(logicalIdentity).inserted else {
                throw PublicObservationReferenceClientError.invalidResponse
            }
            items.append(
                PublicObservationReferenceItem(
                    id: item.id,
                    revision: item.revision,
                    sourceID: item.sourceId,
                    adapterVersion: item.adapterVersion,
                    stationID: item.stationId,
                    rawTime: item.rawTime,
                    observedAt: observedAt,
                    timeZoneAssumption: item.timeZoneAssumption,
                    receivedAt: receivedAt,
                    lastReceivedAt: lastReceivedAt,
                    pollutant: item.pollutant,
                    unit: item.unit,
                    stationNameOrigin: item.stationNameOrigin,
                    rawValuePresent: item.rawValue.present,
                    rawValue: item.rawValue.value.value,
                    rawFlagPresent: item.rawFlag.present,
                    rawFlag: item.rawFlag.value.value,
                    valueUgPerM3: item.value.value,
                    quality: quality,
                    qualityReason: item.quality.reason,
                    semanticValidationStatus: item.semanticValidation,
                    exposureEligible: item.exposureEligible,
                    intervalStartedAt: nil,
                    intervalEndedAt: nil
                )
            )
        }
        items.sort {
            ($0.observedAt, $0.pollutant, $0.id) < ($1.observedAt, $1.pollutant, $1.id)
        }
        return PublicObservationReferenceResult(
            source: .airKoreaServer,
            stationID: response.region.stationId,
            stationName: response.region.stationName,
            regionID: response.region.id,
            requestedFrom: requestedFrom,
            requestedTo: requestedTo,
            requestedFromText: requestedFromText,
            requestedToText: requestedToText,
            collectionStatus: response.collection.lastStatus,
            items: items
        )
    }

    static func validIdentity(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.count <= maximum && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }

    static func validRawTime(_ value: String) -> Bool {
        observedAt(forRawTime: value) != nil
    }

    static func validSlug(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.first != "_", scalars.last != "_" else { return false }
        var previousWasUnderscore = false
        for scalar in scalars {
            if scalar == "_" {
                if previousWasUnderscore { return false }
                previousWasUnderscore = true
            } else {
                guard (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 97 && scalar.value <= 122)
                else { return false }
                previousWasUnderscore = false
            }
        }
        return true
    }

    static func strictUTCDate(_ value: String) -> Date? {
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?Z$"#
        guard let parts = captures(pattern, value), parts.count == 7,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let hour = Int(parts[3]), let minute = Int(parts[4]), let second = Int(parts[5]),
              let millisecond = Int(parts[6].padding(toLength: 3, withPad: "0", startingAt: 0))
        else { return nil }
        return strictDate(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: millisecond * 1_000_000,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
    }

    static func observedAt(forRawTime value: String) -> Date? {
        let pattern = #"^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$"#
        guard let parts = captures(pattern, value), parts.count == 5,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let hour = Int(parts[3]), let minute = Int(parts[4]),
              (0...24).contains(hour), (0...59).contains(minute),
              hour != 24 || minute == 0,
              let seoul = TimeZone(secondsFromGMT: 9 * 60 * 60)
        else { return nil }
        guard let base = strictDate(
            year: year,
            month: month,
            day: day,
            hour: hour == 24 ? 0 : hour,
            minute: minute,
            second: 0,
            nanosecond: 0,
            timeZone: seoul
        ) else { return nil }
        if hour == 24 {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = seoul
            return calendar.date(byAdding: .day, value: 1, to: base)
        }
        return base
    }

    static func captures(_ pattern: String, _ value: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: value,
                range: NSRange(value.startIndex..<value.endIndex, in: value)
              ),
              match.range == NSRange(value.startIndex..<value.endIndex, in: value)
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            guard range.location != NSNotFound,
                  let swiftRange = Range(range, in: value)
            else { return "" }
            return String(value[swiftRange])
        }
    }

    static func strictDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        nanosecond: Int,
        timeZone: TimeZone
    ) -> Date? {
        guard (1...9_999).contains(year), (1...12).contains(month), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second),
              (0..<1_000_000_000).contains(nanosecond)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.nanosecond = nanosecond
        guard let date = calendar.date(from: components) else { return nil }
        let resolved = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        guard resolved.year == year, resolved.month == month, resolved.day == day,
              resolved.hour == hour, resolved.minute == minute, resolved.second == second
        else { return nil }
        return date
    }

    static func isValidCollection(_ collection: WireCollection) -> Bool {
        let attempt = collection.lastAttemptAt.value.flatMap(strictUTCDate)
        let success = collection.lastSuccessAt.value.flatMap(strictUTCDate)
        if collection.lastAttemptAt.value != nil && attempt == nil { return false }
        if collection.lastSuccessAt.value != nil && success == nil { return false }
        if let error = collection.lastErrorCode.value, !validSlug(error) { return false }
        switch collection.lastStatus {
        case "never":
            return attempt == nil && success == nil && collection.lastErrorCode.value == nil
        case "started":
            return attempt != nil
                && collection.lastErrorCode.value == nil
                && (success == nil || success! <= attempt!)
        case "succeeded":
            return attempt != nil
                && success != nil
                && success! >= attempt!
                && collection.lastErrorCode.value == nil
        case "failed":
            return attempt != nil
                && collection.lastErrorCode.value != nil
                && (success == nil || success! <= attempt!)
        default:
            return false
        }
    }

    static func isConsistent(
        item: WireItem,
        quality: PublicObservationReferenceQuality
    ) -> Bool {
        if !item.rawValue.present && item.rawValue.value.value != nil { return false }
        if !item.rawFlag.present && item.rawFlag.value.value != nil { return false }
        let flagIsPresent = item.rawFlag.value.value.map { !$0.isEmpty } == true
        let raw = item.rawValue.value.value
        let trimmedRaw = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decimalPattern = #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"#
        let parsedRaw = trimmedRaw.flatMap { text -> Double? in
            guard text.range(of: decimalPattern, options: .regularExpression) != nil,
                  let value = Double(text), value.isFinite, value >= 0
            else { return nil }
            return value
        }
        switch quality {
        case .valueUnverified:
            guard !flagIsPresent,
                  let parsedRaw,
                  let value = item.value.value,
                  value.isFinite, value >= 0, value == parsedRaw,
                  item.quality.reason == (item.rawFlag.present
                    ? "semantic_validation_pending"
                    : "flag_field_missing")
            else { return false }
        case .missing:
            guard !flagIsPresent, item.value.value == nil else { return false }
            if !item.rawValue.present {
                return raw == nil && item.quality.reason == "value_field_missing"
            }
            return (raw == nil || trimmedRaw?.isEmpty == true || trimmedRaw == "-")
                && item.quality.reason == "upstream_missing_value"
        case .invalidValue:
            guard !flagIsPresent,
                  item.rawValue.present,
                  raw != nil,
                  trimmedRaw?.isEmpty == false,
                  trimmedRaw != "-",
                  parsedRaw == nil,
                  item.value.value == nil,
                  item.quality.reason == "upstream_invalid_value"
            else { return false }
        case .flagged:
            guard flagIsPresent,
                  item.value.value == nil,
                  item.quality.reason == "upstream_flag_present"
            else { return false }
        }
        return true
    }
}

private struct WireResponse: Decodable {
    let status: String
    let region: WireRegion
    let range: WireRange
    let source: WireSource
    let semanticValidation: String
    let exposureEligible: Bool
    let intervalStart: RequiredNull
    let intervalEnd: RequiredNull
    let collection: WireCollection
    let items: [WireItem]
}

private struct WireRegion: Decodable {
    let id: String
    let stationId: String
    let stationName: String
}

private struct WireRange: Decodable {
    let from: String
    let to: String
    let semantics: String
}

private struct WireSource: Decodable {
    let id: String
    let adapterVersion: String
}

private struct WireCollection: Decodable {
    let lastAttemptAt: RequiredNullableString
    let lastSuccessAt: RequiredNullableString
    let lastStatus: String
    let lastErrorCode: RequiredNullableString
}

private struct WireItem: Decodable {
    let id: String
    let revision: Int
    let sourceId: String
    let stationId: String
    let stationName: String
    let stationNameOrigin: String
    let regionId: String
    let environment: String
    let pollutant: String
    let unit: String
    let rawTime: String
    let observedAt: String
    let timeZoneAssumption: String
    let rawValue: WireRawScalar
    let rawFlag: WireRawScalar
    let value: RequiredNullableDouble
    let quality: WireQuality
    let receivedAt: String
    let lastReceivedAt: String
    let adapterVersion: String
    let semanticValidation: String
    let exposureEligible: Bool
    let intervalStart: RequiredNull
    let intervalEnd: RequiredNull
}

private struct WireRawScalar: Decodable {
    let present: Bool
    let value: RequiredNullableString
}

private struct WireQuality: Decodable {
    let status: String
    let reason: String
}

private struct RequiredNull: Decodable {
    let isNull: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard container.decodeNil() else {
            throw DecodingError.typeMismatch(
                RequiredNull.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected null")
            )
        }
        isNull = true
    }
}

private struct RequiredNullableString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = container.decodeNil() ? nil : try container.decode(String.self)
    }
}

private struct RequiredNullableDouble: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = container.decodeNil() ? nil : try container.decode(Double.self)
    }
}

enum BoundedHTTPTransportError: Error, Equatable, Sendable {
    case redirectRejected
    case responseTooLarge
    case timedOut
    case cancelled
    case unavailable
}

final class BoundedEphemeralHTTPTransport: PublicObservationHTTPTransport, @unchecked Sendable {
    private let maximumBodyBytes: Int
    private let timeout: TimeInterval

    init(maximumBodyBytes: Int, timeout: TimeInterval) {
        self.maximumBodyBytes = maximumBodyBytes
        self.timeout = timeout
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delegate = BoundedDataDelegate(maximumBodyBytes: maximumBodyBytes)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try await delegate.load(request: request, session: session)
        } onCancel: {
            delegate.cancel()
        }
    }
}

private final class BoundedDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maximumBodyBytes: Int
    private let lock = NSLock()
    private var data = Data()
    private var response: HTTPURLResponse?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var failure: BoundedHTTPTransportError?

    init(maximumBodyBytes: Int) {
        self.maximumBodyBytes = maximumBodyBytes
    }

    func load(request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if failure == .cancelled {
                lock.unlock()
                continuation.resume(throwing: BoundedHTTPTransportError.cancelled)
                return
            }
            self.continuation = continuation
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        if failure == nil { failure = .cancelled }
        let task = task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection newResponse: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        failure = .redirectRejected
        lock.unlock()
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else {
            lock.lock()
            failure = .unavailable
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(maximumBodyBytes) {
            lock.lock()
            failure = .responseTooLarge
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = response
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        if data.count + chunk.count > maximumBodyBytes {
            failure = .responseTooLarge
            lock.unlock()
            dataTask.cancel()
            return
        }
        data.append(chunk)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = self.failure
        let response = self.response
        let data = self.data
        lock.unlock()
        guard let continuation else { return }
        if let failure {
            continuation.resume(throwing: failure)
        } else if let urlError = error as? URLError, urlError.code == .timedOut {
            continuation.resume(throwing: BoundedHTTPTransportError.timedOut)
        } else if error != nil {
            continuation.resume(throwing: BoundedHTTPTransportError.unavailable)
        } else if let response {
            continuation.resume(returning: (data, response))
        } else {
            continuation.resume(throwing: BoundedHTTPTransportError.unavailable)
        }
    }
}
