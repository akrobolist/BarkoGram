import Foundation
import XCTest

private final class RGNotificationBackendURLProtocol: URLProtocol {
    static var statusCode = 200
    static var responseBody = Data("ok".utf8)
    static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool {
        // The test uses a reserved host and must never make a real network request.
        return request.url?.host == "bark.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        Self.lastRequest = request
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: Self.statusCode,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/plain"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseBody)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class RGNotificationBackendTests: XCTestCase {
    override func setUp() {
        super.setUp()
        RGNotificationBackendURLProtocol.statusCode = 200
        RGNotificationBackendURLProtocol.responseBody = Data("ok".utf8)
        RGNotificationBackendURLProtocol.lastRequest = nil
        URLProtocol.registerClass(RGNotificationBackendURLProtocol.self)
        RGNotificationBackend.backendURL = ""
    }

    override func tearDown() {
        RGNotificationBackend.backendURL = ""
        URLProtocol.unregisterClass(RGNotificationBackendURLProtocol.self)
        super.tearDown()
    }

    func testNormalizedURLAllowsHTTPSAndLoopbackHTTPOnly() {
        XCTAssertEqual(
            RGNotificationBackend.normalizedURL("  https://bark.test///  ")?.absoluteString,
            "https://bark.test"
        )
        XCTAssertEqual(
            RGNotificationBackend.normalizedURL("http://localhost:8080/")?.absoluteString,
            "http://localhost:8080"
        )
        XCTAssertEqual(
            RGNotificationBackend.normalizedURL("http://127.0.0.1:8080")?.absoluteString,
            "http://127.0.0.1:8080"
        )
    }

    func testNormalizedURLRejectsUnsafeOrAmbiguousURLs() {
        let rejected = [
            "http://bark.test",
            "ftp://bark.test",
            "https://user:password@bark.test",
            "https://bark.test?token=secret",
            "https://bark.test/#fragment",
            "bark.test"
        ]
        for value in rejected {
            XCTAssertNil(RGNotificationBackend.normalizedURL(value), value)
        }
    }

    func testInvalidTokenFailsBeforeAnyTransportIsStarted() {
        let expectation = expectation(description: "invalid token completion")
        RGNotificationBackend.syncDevice(tokenHex: "not-a-token", sandbox: false) { result in
            guard case .failure(let error) = result else {
                return XCTFail("An invalid token must be rejected")
            }
            guard case RGNotificationBackendError.invalidToken = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            expectation.fulfill()
        }
        waitForExpectations(timeout: 2)
        XCTAssertNil(RGNotificationBackendURLProtocol.lastRequest)
    }

    func testTestBackendUsesHealthEndpointAndReturnsBody() {
        RGNotificationBackend.backendURL = "https://bark.test/"
        let expectation = expectation(description: "health completion")

        RGNotificationBackend.testBackend { result in
            guard case .success(let body) = result else {
                return XCTFail("Expected mocked health response: \(result)")
            }
            XCTAssertEqual(body, "ok")
            expectation.fulfill()
        }

        waitForExpectations(timeout: 2)
        XCTAssertEqual(RGNotificationBackendURLProtocol.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(RGNotificationBackendURLProtocol.lastRequest?.url?.path, "/v1/health")
    }

    func testTestBackendSurfacesMockedHTTPErrorWithoutRealServer() {
        RGNotificationBackend.backendURL = "https://bark.test"
        RGNotificationBackendURLProtocol.statusCode = 503
        RGNotificationBackendURLProtocol.responseBody = Data("maintenance".utf8)
        let expectation = expectation(description: "health failure completion")

        RGNotificationBackend.testBackend { result in
            guard case .failure(let error) = result else {
                return XCTFail("Expected mocked HTTP failure")
            }
            guard case let RGNotificationBackendError.http(status, message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(status, 503)
            XCTAssertEqual(message, "maintenance")
            expectation.fulfill()
        }

        waitForExpectations(timeout: 2)
    }
}
