import Foundation
import Network

/// A minimal local HTTP/1.1 server for tests: binds an ephemeral loopback port
/// and answers every request with 200 OK and a small JSON body. Plain HTTP (no
/// TLS) so requests through the production `NetworkingClient` connect without a
/// server-trust challenge.
///
/// It keeps the head of every request it got (`requests`). With a `responder`,
/// that closure writes the whole raw answer for a request head; returning `nil`
/// falls back to the 200 answer.
final class MockHTTPServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock.http.server")
    private let body: String
    private let responder: ((String) -> String?)?
    private let lock = NSLock()
    private var receivedRequests: [String] = []
    private(set) var port: UInt16 = 0
    /// Called for every request once it is in `requests`. Set it before the first request.
    var onRequest: (() -> Void)?

    /// The head (request line and header fields) of every request so far.
    var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return receivedRequests
    }

    init(body: String = #"{"status":"ok"}"#, responder: ((String) -> String?)? = nil) throws {
        self.body = body
        self.responder = responder
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params, on: .any)
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, body, weak connection] data, _, _, _ in
            guard let connection else { return }
            let head = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if let self {
                self.lock.lock()
                self.receivedRequests.append(head)
                self.lock.unlock()
                self.onRequest?()
            }
            let response = self?.responder?(head) ?? "HTTP/1.1 200 OK\r\n"
                + "Content-Type: application/json\r\n"
                + "Content-Length: \(body.utf8.count)\r\n"
                + "Connection: close\r\n\r\n"
                + body
            connection.send(content: response.data(using: .utf8),
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
