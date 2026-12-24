import Foundation

enum PublicObservationReferenceConfigurationState: Equatable, Sendable {
    case notConfigured
    case invalid
    case configured(PublicObservationReferenceConfiguration)
}

struct PublicObservationReferenceConfiguration: Equatable, Sendable {
    static let baseURLEnvironmentKey = "DEULSUM_AIR_DATA_REFERENCE_BASE_URL"
    static let regionIDEnvironmentKey = "DEULSUM_AIR_DATA_REFERENCE_REGION_ID"
    static let baseURLInfoKey = "DeulsumAirDataReferenceBaseURL"
    static let regionIDInfoKey = "DeulsumAirDataReferenceRegionID"

    let baseURL: URL
    let regionID: String

    static func load(
        environment: [String: String],
        infoDictionary: [String: Any]
    ) -> PublicObservationReferenceConfigurationState {
        let environmentHasConfiguration = environment[baseURLEnvironmentKey] != nil
            || environment[regionIDEnvironmentKey] != nil
        let rawBaseURL = environmentHasConfiguration
            ? environment[baseURLEnvironmentKey]
            : infoDictionary[baseURLInfoKey] as? String
        let rawRegionID = environmentHasConfiguration
            ? environment[regionIDEnvironmentKey]
            : infoDictionary[regionIDInfoKey] as? String
        return validate(baseURL: rawBaseURL, regionID: rawRegionID)
    }

    static func validate(
        baseURL rawBaseURL: String?,
        regionID rawRegionID: String?,
        allowsLocalHTTP: Bool = debugAllowsLocalHTTP
    ) -> PublicObservationReferenceConfigurationState {
        let baseURLValue = nonEmpty(rawBaseURL)
        let regionIDValue = nonEmpty(rawRegionID)
        guard baseURLValue != nil || regionIDValue != nil else { return .notConfigured }
        guard let baseURLValue, let regionIDValue,
              !baseURLValue.unicodeScalars.contains(where: {
                CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0)
              }),
              isValidRegionID(regionIDValue),
              let components = URLComponents(string: baseURLValue),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              isAllowed(scheme: scheme, host: host, allowsLocalHTTP: allowsLocalHTTP),
              var canonicalComponents = URLComponents(string: baseURLValue)
        else {
            return .invalid
        }
        canonicalComponents.scheme = scheme
        canonicalComponents.host = host
        canonicalComponents.path = ""
        guard let canonicalURL = canonicalComponents.url else { return .invalid }
        return .configured(
            PublicObservationReferenceConfiguration(
                baseURL: canonicalURL,
                regionID: regionIDValue
            )
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func isValidRegionID(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard (1...64).contains(scalars.count), let first = scalars.first,
              isASCIIAlphaNumeric(first)
        else { return false }
        return scalars.dropFirst().allSatisfy {
            isASCIIAlphaNumeric($0) || $0 == "." || $0 == "_" || $0 == "-"
        }
    }

    private static func isASCIIAlphaNumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static var debugAllowsLocalHTTP: Bool {
#if DEBUG
        true
#else
        false
#endif
    }

    private static func isAllowed(
        scheme: String,
        host: String,
        allowsLocalHTTP: Bool
    ) -> Bool {
        if scheme == "https" { return true }
        return allowsLocalHTTP
            && scheme == "http"
            && (host == "localhost" || host == "127.0.0.1")
    }
}
