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
}
