import Foundation

/// Validates the JSON syntax and structural shape of a persisted calculation archive.
///
/// This deliberately does not compare scalar values or serialized spelling.  The archive
/// codec owns semantic validation and canonical-byte validation after decoding.
enum StrictArchiveJSON {
    static let maximumByteCount = 4 * 1_024 * 1_024
    static let maximumNestingDepth = 64

    enum ValidationError: Error, Sendable {
        case dataTooLarge
        case canonicalDataTooLarge
        case invalidData
        case invalidCanonicalData
        case duplicateKey
        case canonicalDuplicateKey
        case nestingTooDeep
        case canonicalNestingTooDeep
        case shapeMismatch
    }

    /// Runs the archive's raw-data checks without requiring a canonical comparison value.
    static func validateSyntaxAndBounds(_ data: Data) throws {
        _ = try shape(of: data, isCanonical: false)
    }

    static func validate(_ data: Data, matchingShapeOf canonicalData: Data) throws {
        let actual = try shape(of: data, isCanonical: false)
        let canonical = try shape(of: canonicalData, isCanonical: true)

        guard actual == canonical else {
            throw ValidationError.shapeMismatch
        }
    }

    private static func shape(of data: Data, isCanonical: Bool) throws -> Shape {
        guard data.count <= maximumByteCount else {
            throw isCanonical ? ValidationError.canonicalDataTooLarge : ValidationError.dataTooLarge
        }

        // Foundation remains the syntax authority.  The small scanner below only records
        // structure and catches duplicate object keys before JSONSerialization overwrites one.
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw isCanonical ? ValidationError.invalidCanonicalData : ValidationError.invalidData
        }

        var scanner = Scanner(data: data, isCanonical: isCanonical)
        return try scanner.scanDocument()
    }

    private indirect enum Shape: Equatable, Sendable {
        case object([DecodedKey: Shape])
        case array([Shape])
        case string
        case number
        case boolean
        case null
    }

    /// JSON member names are identified by their decoded Unicode scalar sequence, represented
    /// as UTF-8. Swift `String` equality uses canonical equivalence, which JSON does not.
    private struct DecodedKey: Hashable, Sendable {
        let utf8: [UInt8]
    }

    private struct Scanner {
        private let bytes: [UInt8]
        private let isCanonical: Bool
        private var offset = 0

        init(data: Data, isCanonical: Bool) {
            bytes = Array(data)
            self.isCanonical = isCanonical
        }

        mutating func scanDocument() throws -> Shape {
            skipWhitespace()
            let shape = try scanValue(depth: 0)
            skipWhitespace()
            guard offset == bytes.count else { throw invalidJSON }
            return shape
        }

        private var invalidJSON: ValidationError {
            isCanonical ? .invalidCanonicalData : .invalidData
        }

        private var duplicateKey: ValidationError {
            isCanonical ? .canonicalDuplicateKey : .duplicateKey
        }

        private var nestingTooDeep: ValidationError {
            isCanonical ? .canonicalNestingTooDeep : .nestingTooDeep
        }

        private mutating func scanValue(depth: Int) throws -> Shape {
            skipWhitespace()
            guard let byte = peek() else { throw invalidJSON }

            switch byte {
            case 123: // {
                return try scanObject(depth: depth)
            case 91: // [
                return try scanArray(depth: depth)
            case 34: // "
                _ = try scanString()
                return .string
            case 116, 102: // true, false
                try scanLiteral()
                return .boolean
            case 110: // null
                try scanLiteral()
                return .null
            default:
                try scanNumber()
                return .number
            }
        }

        private mutating func scanObject(depth: Int) throws -> Shape {
            guard depth < StrictArchiveJSON.maximumNestingDepth else { throw nestingTooDeep }
            try consume(123)
            skipWhitespace()
            if consumeIf(125) { return .object([:]) }

            var members: [DecodedKey: Shape] = [:]
            while true {
                skipWhitespace()
                guard peek() == 34 else { throw invalidJSON }
                let key = try scanString()
                guard members[key] == nil else { throw duplicateKey }
                skipWhitespace()
                try consume(58)
                let value = try scanValue(depth: depth + 1)
                members[key] = value
                skipWhitespace()
                if consumeIf(125) { return .object(members) }
                try consume(44)
            }
        }

        private mutating func scanArray(depth: Int) throws -> Shape {
            guard depth < StrictArchiveJSON.maximumNestingDepth else { throw nestingTooDeep }
            try consume(91)
            skipWhitespace()
            if consumeIf(93) { return .array([]) }

            var elements: [Shape] = []
            while true {
                elements.append(try scanValue(depth: depth + 1))
                skipWhitespace()
                if consumeIf(93) { return .array(elements) }
                try consume(44)
            }
        }

        private mutating func scanString() throws -> DecodedKey {
            let start = offset
            try consume(34)
            while let byte = peek() {
                offset += 1
                if byte == 34 { break }
                if byte == 92 {
                    guard peek() != nil else { throw invalidJSON }
                    offset += 1
                }
            }
            guard offset > start + 1, bytes[offset - 1] == 34 else { throw invalidJSON }

            let token = Data(bytes[start..<offset])
            let wrapped = Data([91]) + token + Data([93])
            guard let strings = try? JSONSerialization.jsonObject(with: wrapped) as? [String],
                  let value = strings.first else {
                throw invalidJSON
            }
            return DecodedKey(utf8: Array(value.utf8))
        }

        private mutating func scanLiteral() throws {
            while let byte = peek(), !isDelimiter(byte) {
                offset += 1
            }
        }

        private mutating func scanNumber() throws {
            let start = offset
            while let byte = peek(), !isDelimiter(byte) {
                offset += 1
            }
            guard offset > start else { throw invalidJSON }
        }

        private mutating func skipWhitespace() {
            while let byte = peek(), byte == 32 || byte == 9 || byte == 10 || byte == 13 {
                offset += 1
            }
        }

        private func isDelimiter(_ byte: UInt8) -> Bool {
            byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 44 || byte == 93 || byte == 125
        }

        private func peek() -> UInt8? {
            offset < bytes.count ? bytes[offset] : nil
        }

        private mutating func consume(_ byte: UInt8) throws {
            guard consumeIf(byte) else { throw invalidJSON }
        }

        private mutating func consumeIf(_ byte: UInt8) -> Bool {
            guard peek() == byte else { return false }
            offset += 1
            return true
        }
    }
}
