import Foundation

/// What a request of the player's stream brought, as the server sent it: before the MP4 restructure, before the
/// metadata of a live stream is taken out, and as fast as it arrives, which is usually far ahead of playback.
///
/// The player asks for a track's bytes more than once (an MP4 is looked through for its atoms first, a seek and a
/// reconnect open a new range), so ranges overlap and may leave gaps. Every event says where in the resource it
/// belongs. A request the player gives up reports no `finished`.
public enum StreamDataEvent: @unchecked Sendable {
    /// A request was answered with success; its bytes follow from `offset` on.
    case response(HTTPURLResponse, offset: Int)
    case data(Data, offset: Int)
    /// The answer came to its end, at `offset`.
    case finished(offset: Int)
}

/// Receives the stream data of every remote entry, with the URL the entry was made for. Called on the player's
/// network queue, in order for each entry: hand the data on, do not work on it there.
public typealias StreamDataHandler = @Sendable (URL, StreamDataEvent) -> Void

extension StreamDataEvent {
    /// Where the answer's first byte belongs: a server that ignores the range sends the resource from its start.
    /// `nil` for a range that cannot be the one asked for, as its bytes belong nowhere.
    static func offset(of response: HTTPURLResponse, requested: Int) -> Int? {
        guard response.statusCode == 206 else { return 0 }
        guard let field = response.value(forHTTPHeaderField: "Content-Range") else { return requested }
        guard let range = field.split(separator: " ").last,
              let start = range.split(separator: "-", omittingEmptySubsequences: false).first.flatMap({ Int($0) }),
              (0 ... max(0, requested)).contains(start)
        else { return nil }
        return start
    }
}

/// Counts one request's bytes and reports them.
final class StreamDataReporter {
    private let handler: (StreamDataEvent) -> Void
    private let requested: Int
    /// Set once a successful answer came; nothing of a refused request is reported.
    private var offset: Int?

    init(requested: Int, handler: @escaping (StreamDataEvent) -> Void) {
        self.requested = requested
        self.handler = handler
    }

    func report(_ event: NetworkDataStream.ResponseEvent) {
        switch event {
        case let .response(response):
            guard let response, (200 ..< 300).contains(response.statusCode),
                  let start = StreamDataEvent.offset(of: response, requested: requested)
            else { return }
            offset = start
            handler(.response(response, offset: start))
        case let .stream(.success(response)):
            guard let data = response.data, let start = offset else { return }
            let (end, overflow) = start.addingReportingOverflow(data.count)
            guard !overflow else {
                offset = nil
                return
            }
            offset = end
            handler(.data(data, offset: start))
        case let .complete(completion):
            guard completion.error == nil, let end = offset else { return }
            handler(.finished(offset: end))
        case .stream(.failure):
            break
        }
    }
}
