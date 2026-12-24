import Foundation
import Network
import XCTest
@testable import Deulsum

@MainActor
final class D16ObservationTransportTests: XCTestCase {
    func testLoopbackRoundTripsIgnoreCookiesCredentialsAndCache() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        try await server.start()

        let transport = BoundedEphemeralHTTPTransport(maximumBodyBytes: 1_024, timeout: 3)
        let request = URLRequest(url: try server.url(path: "/resource"))

        let first = try await transport.data(for: request)
        let second = try await transport.data(for: request)

        XCTAssertEqual(first.1.statusCode, 200)
        XCTAssertEqual(second.1.statusCode, 200)
        XCTAssertEqual(first.0, Data("synthetic".utf8))
        XCTAssertEqual(second.0, Data("synthetic".utf8))

        let requests = try await server.waitForRequests(count: 2)
        XCTAssertEqual(requests.map(\.path), ["/resource", "/resource"])
        XCTAssertTrue(requests.allSatisfy { $0.headers["cookie"] == nil })
        XCTAssertTrue(requests.allSatisfy { $0.headers["authorization"] == nil })
    }

    func testLoopbackRedirectIsRejectedBeforeTargetConnection() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        try await server.start()

        let transport = BoundedEphemeralHTTPTransport(maximumBodyBytes: 1_024, timeout: 3)
        do {
            _ = try await transport.data(for: URLRequest(url: try server.url(path: "/redirect")))
            XCTFail("Expected redirect rejection")
        } catch {
            XCTAssertEqual(error as? BoundedHTTPTransportError, .redirectRejected)
        }

        _ = try await server.waitForRequests(count: 1)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests().filter { $0.path == "/target" }.count, 0)
    }

    func testLoopbackOfflineFailureIsBoundedAndClassifiedUnavailable() async throws {
        let server = try LoopbackHTTPServer()
        try await server.start()
        let url = try server.url(path: "/offline")
        server.stop()

        let transport = BoundedEphemeralHTTPTransport(maximumBodyBytes: 1_024, timeout: 1)
        let startedAt = ContinuousClock.now
        do {
            _ = try await transport.data(for: URLRequest(url: url))
            XCTFail("Expected stopped loopback transport to be unavailable")
        } catch {
            XCTAssertEqual(error as? BoundedHTTPTransportError, .unavailable)
        }
        XCTAssertLessThan(ContinuousClock.now - startedAt, .seconds(2))
    }
}

private final class LoopbackHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let headers: [String: String]
    }

    private enum ServerError: Error {
        case startupTimedOut
        case unavailable
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "D16ObservationTransportTests.loopback")
    private let lock = NSLock()
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var startAttempted = false
    private var started = false
    private var recordedRequests: [Request] = []
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard !startAttempted else {
                let didStart = started
                lock.unlock()
                continuation.resume(with: didStart ? .success(()) : .failure(ServerError.unavailable))
                return
            }
            startAttempted = true
            startContinuation = continuation
            lock.unlock()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.finishStart(nil)
                case .failed:
                    self?.finishStart(ServerError.unavailable)
                default:
                    break
                }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.finishStart(ServerError.startupTimedOut)
            }
        }
    }

    func stop() {
        lock.lock()
        started = false
        let continuation = startContinuation
        startContinuation = nil
        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        lock.unlock()
        listener.cancel()
        for connection in connections { connection.cancel() }
        continuation?.resume(throwing: ServerError.unavailable)
    }

    func url(path: String) throws -> URL {
        lock.lock()
        let isStarted = started
        lock.unlock()
        guard isStarted, let port = listener.port else { throw ServerError.unavailable }
        guard let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(path)") else {
            throw ServerError.unavailable
        }
        return url
    }

    func requests() -> [Request] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    func waitForRequests(count: Int, timeout: TimeInterval = 3) async throws -> [Request] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let current = requests()
            if current.count >= count { return current }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw ServerError.startupTimedOut
    }

    private func finishStart(_ error: Error?) {
        lock.lock()
        guard let continuation = startContinuation else {
            lock.unlock()
            return
        }
        startContinuation = nil
        started = error == nil
        lock.unlock()
        if let error {
            listener.cancel()
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        activeConnections[ObjectIdentifier(connection)] = connection
        lock.unlock()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed, .cancelled:
                guard let self, let connection else { return }
                self.remove(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.finish(connection)
        }
        receiveRequest(on: connection, accumulated: Data())
    }

    private func receiveRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var requestData = accumulated
            if let data { requestData.append(data) }
            guard requestData.count <= 16_384 else {
                self.finish(connection)
                return
            }
            guard requestData.range(of: Data("\r\n\r\n".utf8)) != nil else {
                guard !isComplete, error == nil else {
                    self.finish(connection)
                    return
                }
                self.receiveRequest(on: connection, accumulated: requestData)
                return
            }
            guard let request = Self.parseRequest(requestData) else {
                self.finish(connection)
                return
            }
            self.lock.lock()
            self.recordedRequests.append(request)
            self.lock.unlock()
            let response: String
            switch request.path {
            case "/redirect":
                response = "HTTP/1.1 302 Found\r\nLocation: /target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            default:
                response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: max-age=3600\r\nSet-Cookie: d16synthetic=1\r\nContent-Length: 9\r\nConnection: close\r\n\r\nsynthetic"
            }
            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                self?.finish(connection)
            })
        }
    }

    private func finish(_ connection: NWConnection) {
        remove(connection)
        connection.cancel()
    }

    private func remove(_ connection: NWConnection) {
        lock.lock()
        activeConnections[ObjectIdentifier(connection)] = nil
        lock.unlock()
    }

    private static func parseRequest(_ data: Data) -> Request? {
        guard let text = String(data: data, encoding: .utf8),
              let firstLine = text.split(separator: "\r\n", maxSplits: 1).first
        else { return nil }
        let fields = firstLine.split(separator: " ")
        guard fields.count == 3, fields[0] == "GET" else { return nil }
        var headers: [String: String] = [:]
        for line in text.components(separatedBy: "\r\n").dropFirst() where !line.isEmpty {
            guard let separator = line.firstIndex(of: ":") else { continue }
            headers[line[..<separator].lowercased()] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        return Request(path: String(fields[1]), headers: headers)
    }
}
