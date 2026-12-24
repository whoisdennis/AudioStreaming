import XCTest
@testable import AudioStreaming

/// The redirect handler an `AudioPlayer` is created with decides about every redirect of the player's session.
/// Two local servers on ports of their own: `origin` sends `/moved` on to `target`.
final class RedirectHandlerTests: XCTestCase {
    private static let secret = "X-Test-Secret"

    private var origin: MockHTTPServer!
    private var target: MockHTTPServer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        target = try MockHTTPServer()
        try target.start()
        let targetPort = target.port
        origin = try MockHTTPServer { head in
            if head.hasPrefix("GET /moved") {
                return Self.redirect(to: "http://127.0.0.1:\(targetPort)/landed")
            }
            // A stream whose first answer (the two-byte probe) is fine and whose next request is sent elsewhere.
            if head.hasPrefix("GET /stream"), !head.contains("bytes=0-1") {
                return Self.redirect(to: "http://127.0.0.1:\(targetPort)/stream?u=user&t=token&s=salt")
            }
            if head.hasPrefix("GET /stream") {
                return "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nContent-Range: bytes 0-1/1000\r\n"
                    + "Content-Length: 2\r\nConnection: close\r\n\r\nID"
            }
            return nil
        }
        try origin.start()
        XCTAssertGreaterThan(origin.port, 0, "server failed to bind a port")
        XCTAssertGreaterThan(target.port, 0, "server failed to bind a port")
    }

    override func tearDownWithError() throws {
        origin?.stop()
        target?.stop()
        origin = nil
        target = nil
        try super.tearDownWithError()
    }

    private static func redirect(to location: String) -> String {
        "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(origin.port)\(path)")!)
        request.addValue("s-1", forHTTPHeaderField: Self.secret)
        return request
    }

    /// The status the stream of `request` ends with.
    private func status(of request: URLRequest, with networking: NetworkingClient) -> Int? {
        let done = expectation(description: "stream completed")
        var status: Int?
        networking.stream(request: request)
            .responseStream { event in
                if case let .complete(completion) = event {
                    status = completion.response?.statusCode
                    done.fulfill()
                }
            }
            .resume()
        wait(for: [done], timeout: 10)
        return status
    }

    func testWithoutAHandlerARedirectIsFollowed() {
        let networking = NetworkingClient()

        XCTAssertEqual(status(of: request("/moved"), with: networking), 200)
        XCTAssertEqual(target.requests.count, 1)
        XCTAssertTrue(target.requests.first?.hasPrefix("GET /landed") ?? false)
        XCTAssertTrue(target.requests.first?.contains(Self.secret) ?? false,
                      "the default carries the request's headers to the other server")
    }

    func testAHandlerReturningNilStopsTheRedirect() {
        let proposed = Recorder<URL?>()
        let networking = NetworkingClient(redirectHandler: { task, response, newRequest in
            XCTAssertEqual(task.originalRequest?.url?.path, "/moved")
            XCTAssertEqual(response.statusCode, 302)
            proposed.append(newRequest.url)
            return nil
        })

        XCTAssertEqual(status(of: request("/moved"), with: networking), 302)
        XCTAssertEqual(proposed.values, [URL(string: "http://127.0.0.1:\(target.port)/landed")])
        XCTAssertTrue(target.requests.isEmpty)
    }

    func testTheRequestTheHandlerReturnsIsTheOneSent() {
        let networking = NetworkingClient(redirectHandler: { _, _, newRequest in
            var request = newRequest
            request.url = newRequest.url?.deletingLastPathComponent().appendingPathComponent("other")
            request.setValue(nil, forHTTPHeaderField: Self.secret)
            return request
        })

        XCTAssertEqual(status(of: request("/moved"), with: networking), 200)
        XCTAssertTrue(origin.requests.first?.contains(Self.secret) ?? false)
        XCTAssertEqual(target.requests.count, 1)
        XCTAssertTrue(target.requests.first?.hasPrefix("GET /other") ?? false)
        XCTAssertFalse(target.requests.first?.contains(Self.secret) ?? true)
    }

    /// `task(request:completion:)` serves the moov fetch of the MP4 restructure.
    func testARequestWithACompletionHandlerAsksTheHandlerToo() {
        let asked = Recorder<URL?>()
        let networking = NetworkingClient(redirectHandler: { _, _, newRequest in
            asked.append(newRequest.url)
            return nil
        })
        let done = expectation(description: "task completed")

        networking.task(request: request("/moved")) { _ in done.fulfill() }

        wait(for: [done], timeout: 10)
        XCTAssertEqual(asked.values.count, 1)
        XCTAssertTrue(target.requests.isEmpty)
    }

    func testARefusedRedirectOfALaterStreamRequestEndsAsAServerError() {
        let networking = NetworkingClient(redirectHandler: { task, _, newRequest in
            newRequest.url?.port == task.originalRequest?.url?.port ? newRequest : nil
        })
        let failed = expectation(description: "the source reported an error")
        failed.assertForOverFulfill = false
        let delegate = SourceDelegateSpy { failed.fulfill() }
        let source = RemoteAudioSource(networking: networking,
                                       url: request("/stream").url!,
                                       underlyingQueue: DispatchQueue(label: "redirect.handler.tests.source"),
                                       httpHeaders: [Self.secret: "s-1"])
        source.delegate = delegate

        source.seek(at: 0)

        wait(for: [failed], timeout: 10)
        source.close()
        XCTAssertEqual(delegate.errors.first as? NetworkError, .serverError)
        XCTAssertTrue(target.requests.isEmpty)
        XCTAssertGreaterThanOrEqual(origin.requests.count, 2, "the probe and the stream request")
        XCTAssertTrue(origin.requests.allSatisfy { $0.contains(Self.secret) })
    }

    func testWithoutAHandlerALaterStreamRequestTakesItsHeadersAlong() {
        let arrived = expectation(description: "the other server got the stream request")
        arrived.assertForOverFulfill = false
        target.onRequest = { arrived.fulfill() }
        let delegate = SourceDelegateSpy {}
        let source = RemoteAudioSource(networking: NetworkingClient(),
                                       url: request("/stream").url!,
                                       underlyingQueue: DispatchQueue(label: "redirect.handler.tests.source"),
                                       httpHeaders: [Self.secret: "s-1"])
        source.delegate = delegate

        source.seek(at: 0)

        wait(for: [arrived], timeout: 10)
        source.close()
        XCTAssertTrue(target.requests.first?.contains(Self.secret) ?? false)
        XCTAssertTrue(target.requests.first?.contains("t=token") ?? false)
    }

    func testThePlayerHandsItsHandlerToItsSession() {
        let asked = expectation(description: "the player's handler was asked")
        asked.assertForOverFulfill = false
        let player = AudioPlayer(redirectHandler: { _, _, _ in
            asked.fulfill()
            return nil
        })

        player.play(url: request("/moved").url!)

        wait(for: [asked], timeout: 10)
        player.stop()
        XCTAssertTrue(target.requests.isEmpty)
    }
}

private final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Value] = []

    var values: [Value] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func append(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        recorded.append(value)
    }
}

private final class SourceDelegateSpy: AudioStreamSourceDelegate {
    private let recorder = Recorder<Error>()
    private let onError: () -> Void

    var errors: [Error] { recorder.values }

    init(onError: @escaping () -> Void) {
        self.onError = onError
    }

    func dataAvailable(source _: CoreAudioStreamSource, data _: Data) {}

    func errorOccurred(source _: CoreAudioStreamSource, error: Error) {
        recorder.append(error)
        onError()
    }

    func endOfFileOccurred(source _: CoreAudioStreamSource) {}

    func metadataReceived(data _: [String: String]) {}
}
