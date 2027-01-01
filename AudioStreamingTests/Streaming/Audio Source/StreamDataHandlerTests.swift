import Network
import XCTest
@testable import AudioStreaming

/// The stream's bytes as they come from the server, and what becomes of a failed look for an MP4's atoms.
final class StreamDataHandlerTests: XCTestCase {
    private var server: RangeServer!
    private var source: RemoteAudioSource!
    private var delegate: SourceSpy!

    override func tearDown() {
        source?.close()
        source = nil
        server?.stop()
        server = nil
        super.tearDown()
    }

    func testAStreamReportsEveryByteOnceAndItsEnd() throws {
        let file = try fixture("join-a", "mp3")
        let collector = try play(file, as: "track.mp3")

        wait(for: [delegate.ended], timeout: 10)

        XCTAssertEqual(collector.bytes, file)
        XCTAssertEqual(collector.received, file.count)
        XCTAssertEqual(collector.finished, [file.count])
        XCTAssertEqual(collector.urls, [server.url("track.mp3")])
    }

    /// The player reads this file in another order than it lies on the server; the bytes reported are the server's.
    func testAnMp4WithItsIndexAtTheEndIsReportedAsItLiesOnTheServer() throws {
        let file = try fixtureWithItsIndexAtTheEnd()
        let collector = try play(file, as: "track.m4a")

        wait(for: [delegate.ended], timeout: 10)

        XCTAssertEqual(collector.bytes, file)
        XCTAssertEqual(collector.finished.last, file.count)
    }

    func testASeekReportsItsBytesWhereTheyBelong() throws {
        let file = try fixture("join-a", "mp3")
        let collector = try play(file, as: "track.mp3")
        wait(for: [delegate.ended], timeout: 10)
        delegate.ended = XCTestExpectation(description: "the end after the seek")

        source.seek(at: 4000)

        wait(for: [delegate.ended], timeout: 10)
        XCTAssertEqual(collector.offsets.last, 4000)
        XCTAssertEqual(collector.bytes, file)
        XCTAssertEqual(collector.received, file.count + file.count - 4000)
    }

    func testAnErrorAnswerReportsNothing() throws {
        let collector = try play(Data("<html>".utf8), as: "track.mp3", status: "404 Not Found")
        wait(for: [delegate.failed], timeout: 10)
        XCTAssertEqual(collector.received, 0)
        XCTAssertTrue(collector.offsets.isEmpty)
    }

    func testAnAnswerThatIgnoresTheRangeStartsAtTheFirstByte() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1/a"))
        func answer(_ status: Int, _ fields: [String: String] = [:]) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields))
        }
        XCTAssertEqual(StreamDataEvent.offset(of: try answer(200), requested: 500), 0)
        XCTAssertEqual(StreamDataEvent.offset(of: try answer(206), requested: 500), 500)
        XCTAssertEqual(StreamDataEvent.offset(of: try answer(206, ["Content-Range": "bytes 480-999/1000"]), requested: 500), 480)
        for range in ["bytes \(Int.max)-\(Int.max)/*", "bytes -5-9/10", "bytes 501-999/1000", "bytes */1000", "none"] {
            XCTAssertNil(StreamDataEvent.offset(of: try answer(206, ["Content-Range": range]), requested: 500), range)
        }
    }

    // MARK: The look for the MP4 atoms

    func testALostConnectionWhileLookingForTheAtomsIsTriedAgain() throws {
        let file = try fixtureWithItsIndexAtTheEnd()
        let collector = try play(file, as: "track.m4a", droppedProbes: 1)
        wait(for: [delegate.ended], timeout: 10)
        XCTAssertEqual(collector.bytes, file)
        XCTAssertTrue(delegate.errors.isEmpty)
    }

    func testASecondLostConnectionIsReported() throws {
        // URLSession itself sends a GET again whose connection was lost, so every probe is dropped here.
        _ = try play(try fixture("aac-ffmpeg", "m4a"), as: "track.m4a", droppedProbes: .max)
        wait(for: [delegate.failed], timeout: 10)
        guard case let .networkError(.failure(inner))? = delegate.errors.first.map(AudioPlayerError.init(sourceError:)) else {
            return XCTFail("\(delegate.errors)")
        }
        XCTAssertTrue(inner is URLError, "\(inner)")
    }

    func testTheInnerErrorDecidesWhatIsReported() {
        func networkError(_ error: Error) -> NetworkError? {
            if case let .networkError(inner) = AudioPlayerError(sourceError: error) { return inner }
            return nil
        }
        XCTAssertEqual(networkError(NetworkError.serverError), .serverError)
        XCTAssertEqual(networkError(Mp4RestructureError.networkError(NetworkError.serverError)), .serverError)
        XCTAssertEqual(networkError(NetworkError.missingData), .missingData)
        let lost = networkError(Mp4RestructureError.networkError(Mp4RestructureError.networkError(URLError(.timedOut))))
        guard case let .failure(inner)? = lost else { return XCTFail("\(String(describing: lost))") }
        XCTAssertEqual((inner as? URLError)?.code, .timedOut)
        XCTAssertEqual(lost?.localizedDescription, URLError(.timedOut).localizedDescription)

        for error in [Mp4RestructureError.invalidAtomSize, .networkError(Mp4RestructureError.missingMoovAtom)] {
            guard case .streamParseBytesFailure = AudioPlayerError(sourceError: error) else {
                return XCTFail("\(error) is no trouble of the network")
            }
        }
    }

    // MARK: Helpers

    private func fixture(_ name: String, _ type: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "fixtures")))
    }

    /// The ffmpeg fixture with `moov` moved behind the audio, and its chunk offsets with it.
    private func fixtureWithItsIndexAtTheEnd() throws -> Data {
        var file = try fixture("aac-ffmpeg", "m4a")
        func number(at offset: Int, in data: Data) -> Int { data[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        let start = try XCTUnwrap(file.range(of: Data("moov".utf8))).lowerBound - 4
        let size = number(at: start, in: file)
        var moov = Data(file[start ..< start + size])
        file.removeSubrange(start ..< start + size)
        let table = try XCTUnwrap(moov.range(of: Data("stco".utf8))).upperBound + 4
        for entry in 0 ..< number(at: table, in: moov) {
            let position = table + 4 + entry * 4
            let moved = UInt32(number(at: position, in: moov) - size)
            moov.replaceSubrange(position ..< position + 4, with: withUnsafeBytes(of: moved.bigEndian) { Data($0) })
        }
        return file + moov
    }

    private func play(_ file: Data, as name: String, status: String? = nil, droppedProbes: Int = 0) throws -> StreamCollector {
        server = try RangeServer(file: file, type: name.hasSuffix("m4a") ? "audio/mp4" : "audio/mpeg",
                                 status: status, droppedProbes: droppedProbes)
        try server.start()
        delegate = SourceSpy()
        let collector = StreamCollector()
        source = RemoteAudioSource(networking: NetworkingClient(),
                                   metadataStreamSource: MetadataStreamProcessor(parser: MetadataParser().eraseToAnyParser()),
                                   icycastHeadersProcessor: IcycastHeadersProcessor(),
                                   netStatusProvider: OnlineStatusProvider(),
                                   retrier: Retrier(interval: .milliseconds(10), maxInterval: 1, underlyingQueue: nil),
                                   url: server.url(name),
                                   httpMethod: nil,
                                   httpBody: nil,
                                   underlyingQueue: DispatchQueue(label: "stream.data.tests"),
                                   httpHeaders: [:],
                                   streamDataHandler: { url, event in collector.add(url, event) })
        source.delegate = delegate
        source.seek(at: 0)
        return collector
    }
}

private final class StreamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _bytes = Data()
    private var _received = 0
    private var _offsets: [Int] = []
    private var _finished: [Int] = []
    private var _urls: Set<URL> = []

    var bytes: Data { lock.withLock { _bytes } }
    var received: Int { lock.withLock { _received } }
    var offsets: [Int] { lock.withLock { _offsets } }
    var finished: [Int] { lock.withLock { _finished } }
    var urls: Set<URL> { lock.withLock { _urls } }

    func add(_ url: URL, _ event: StreamDataEvent) {
        lock.withLock {
            _urls.insert(url)
            switch event {
            case let .response(_, offset):
                _offsets.append(offset)
            case let .data(data, offset):
                _received += data.count
                if _bytes.count < offset + data.count { _bytes.append(Data(count: offset + data.count - _bytes.count)) }
                _bytes.replaceSubrange(offset ..< offset + data.count, with: data)
            case let .finished(offset):
                _finished.append(offset)
            }
        }
    }
}

private final class OnlineStatusProvider: NetStatusProvider {
    var isConnected: Bool { true }
    var connectionType: NetConnectionType { .wifi(connected: true) }
    func start(connectionChange _: @escaping (NetConnectionType) -> Void) {}
    func stop() {}
}

private final class SourceSpy: AudioStreamSourceDelegate {
    var ended = XCTestExpectation(description: "end")
    let failed = XCTestExpectation(description: "error")
    private(set) var errors: [Error] = []

    func dataAvailable(source _: CoreAudioStreamSource, data _: Data) {}
    func errorOccurred(source _: CoreAudioStreamSource, error: Error) {
        errors.append(error)
        failed.fulfill()
    }

    func endOfFileOccurred(source _: CoreAudioStreamSource) { ended.fulfill() }
    func metadataReceived(data _: [String: String]) {}
}

/// Serves one file with byte ranges. The first `droppedProbes` requests for the range from byte 0 to the end, which is
/// how the MP4 atoms are looked for, lose their connection after the answer's head.
private final class RangeServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "range.server")
    private let file: Data
    private let type: String
    private let status: String?
    private var droppedProbes: Int
    private var connections: [NWConnection] = []

    init(file: Data, type: String, status: String?, droppedProbes: Int) throws {
        self.file = file
        self.type = type
        self.status = status
        self.droppedProbes = droppedProbes
        listener = try NWListener(using: .tcp, on: .any)
    }

    func url(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/\(name)")! }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    func stop() {
        listener.cancel()
        queue.sync { connections.forEach { $0.cancel() } }
    }

    private func serve(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let head = data.flatMap({ String(data: $0, encoding: .utf8) }) else { return }
            let range = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
                .map { $0.dropFirst("range: bytes=".count).split(separator: "-").compactMap { Int($0) } }
            let start = range?.first ?? 0
            let end = min(range.flatMap { $0.count > 1 ? $0[1] : nil } ?? .max, self.file.count - 1)
            var answer = "HTTP/1.1 \(self.status ?? (range == nil ? "200 OK" : "206 Partial Content"))\r\nContent-Type: \(self.type)\r\n"
                + "Content-Length: \(end - start + 1)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
            if range != nil { answer += "Content-Range: bytes \(start)-\(end)/\(self.file.count)\r\n" }
            var body = self.file[start ... end]
            if range == [0], self.droppedProbes > 0 {
                self.droppedProbes -= 1
                body = body.prefix(4)
            }
            connection.send(content: Data((answer + "\r\n").utf8) + body,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
