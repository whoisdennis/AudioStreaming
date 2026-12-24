import XCTest
@testable import AudioStreaming

/// The requests of the MP4 restructure go to the same server as the stream's, so they carry its headers too.
final class RemoteMp4RestructureHeadersTests: XCTestCase {
    func testTheRestructureRequestCarriesTheHeaders() throws {
        let server = try MockHTTPServer()
        let arrived = expectation(description: "the server got the restructure request")
        arrived.assertForOverFulfill = false
        server.onRequest = { arrived.fulfill() }
        try server.start()
        defer { server.stop() }
        let restructure = RemoteMp4Restructure(url: URL(string: "http://127.0.0.1:\(server.port)/track.m4a")!,
                                               networking: NetworkingClient(),
                                               httpHeaders: ["X-Test-Secret": "s-1"])

        restructure.optimizeIfNeeded { _ in }

        wait(for: [arrived], timeout: 10)
        restructure.clear()
        XCTAssertTrue(server.requests.first?.contains("X-Test-Secret: s-1") ?? false)
        XCTAssertTrue(server.requests.first?.contains("bytes=0-") ?? false)
    }

    /// Both restructure requests run in the player's session, so its redirect handler holds them back as well.
    func testARefusedRedirectOfTheRestructureRequestsReachesNoOtherServerAndFails() throws {
        let other = try MockHTTPServer()
        try other.start()
        defer { other.stop() }
        let otherPort = other.port
        let server = try MockHTTPServer { _ in
            "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(otherPort)/track.m4a?t=token\r\n"
                + "Content-Length: 0\r\nConnection: close\r\n\r\n"
        }
        try server.start()
        defer { server.stop() }
        let networking = NetworkingClient(redirectHandler: { _, _, _ in nil })
        let restructure = RemoteMp4Restructure(url: URL(string: "http://127.0.0.1:\(server.port)/track.m4a")!,
                                               networking: networking,
                                               httpHeaders: ["X-Test-Secret": "s-1"])
        let failed = expectation(description: "the search for the moov atom failed")
        let fetchFailed = expectation(description: "the moov fetch failed")

        restructure.optimizeIfNeeded { result in
            if case .failure = result { failed.fulfill() }
        }
        restructure.fetchAndRestructureMoovAtom(offset: 100) { result in
            if case .failure = result { fetchFailed.fulfill() }
        }

        wait(for: [failed, fetchFailed], timeout: 10)
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertTrue(server.requests.allSatisfy { $0.contains("X-Test-Secret: s-1") })
        XCTAssertTrue(other.requests.isEmpty)
    }
}
