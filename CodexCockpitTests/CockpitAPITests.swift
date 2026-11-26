import Foundation
import XCTest
@testable import CodexCockpit

final class CockpitAPITests: XCTestCase {
    private var credentialStore: CockpitCredentialStore!
    private var session: URLSession!

    override func setUpWithError() throws {
        try super.setUpWithError()
        credentialStore = CockpitCredentialStore(
            service: "CockpitAPITests.\(UUID().uuidString)",
            account: "test-token"
        )
        try credentialStore.save(String(repeating: "t", count: 36))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        URLProtocolStub.reset()
        try? credentialStore.clear()
        credentialStore = nil
        session = nil
        super.tearDown()
    }

    func testStatusPostsTokenInBodyAndDecodesResponse() async throws {
        let stateLock = NSLock()
        var observedBodies: [String] = []
        URLProtocolStub.setHandler { request in
            if let bodyData = Self.bodyData(for: request),
               let body = String(data: bodyData, encoding: .utf8) {
                stateLock.lock()
                observedBodies.append(body)
                stateLock.unlock()
            }
            let json = """
            {
              "generated_at": 100,
              "updated_at": 100,
              "poll_seconds": 300,
              "capabilities": {
                "reauthorize": true,
                "refresh_usage": true,
                "reset_credit": false,
                "dynamic_profiles": true
              },
              "tibo_reset": null,
              "accounts": []
            }
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(json.utf8))
        }

        let api = CockpitAPI(credentials: credentialStore, session: session)
        let status = try await api.status()

        stateLock.lock()
        let bodies = observedBodies
        stateLock.unlock()

        XCTAssertEqual(status.pollSeconds, 300)
        XCTAssertEqual(bodies.count, 1)
        XCTAssertTrue(bodies[0].contains("k=\(String(repeating: "t", count: 36))"))
    }

    func testStatusRetriesOnceOnTransientNetworkError() async throws {
        let stateLock = NSLock()
        var attempts = 0
        URLProtocolStub.setHandler { request in
            stateLock.lock()
            attempts += 1
            let currentAttempt = attempts
            stateLock.unlock()

            if currentAttempt == 1 {
                throw URLError(.timedOut)
            }
            let json = """
            {
              "generated_at": 200,
              "updated_at": 200,
              "poll_seconds": 600,
              "capabilities": {
                "reauthorize": true,
                "refresh_usage": true,
                "reset_credit": true,
                "dynamic_profiles": true
              },
              "tibo_reset": null,
              "accounts": []
            }
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(json.utf8))
        }

        let api = CockpitAPI(credentials: credentialStore, session: session)
        let status = try await api.status()

        stateLock.lock()
        let finalAttempts = attempts
        stateLock.unlock()

        XCTAssertEqual(finalAttempts, 2)
        XCTAssertEqual(status.updatedAt, 200)
    }

    func testStartAuthorizationDoesNotRetryOnTransientError() async {
        let stateLock = NSLock()
        var attempts = 0
        URLProtocolStub.setHandler { _ in
            stateLock.lock()
            attempts += 1
            stateLock.unlock()
            throw URLError(.timedOut)
        }

        let api = CockpitAPI(credentials: credentialStore, session: session)
        do {
            _ = try await api.startAuthorization(accountID: "1")
            XCTFail("Expected startAuthorization to fail without retrying")
        } catch let error as URLError {
            stateLock.lock()
            let finalAttempts = attempts
            stateLock.unlock()
            XCTAssertEqual(error.code, .timedOut)
            XCTAssertEqual(finalAttempts, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUnauthorizedResponseMapsToUnauthorizedError() async {
        URLProtocolStub.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"error":"Token hết hạn"}"#.utf8))
        }

        let api = CockpitAPI(credentials: credentialStore, session: session)
        do {
            _ = try await api.status()
            XCTFail("Expected unauthorized error")
        } catch let error as CockpitAPIError {
            XCTAssertEqual(error, .unauthorized("Token hết hạn"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private static func bodyData(for request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class URLProtocolStub: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handler: Handler?

    static func setHandler(_ newHandler: @escaping Handler) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
