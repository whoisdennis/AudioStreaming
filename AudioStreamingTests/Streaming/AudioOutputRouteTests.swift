import XCTest
@testable import AudioStreaming

final class AudioOutputRouteTests: XCTestCase {
    /// A player made while the app is in the background (a launch by a remote command): no limit at once.
    func testMadeInTheBackgroundHasNoLeadLimit() {
        let route = AudioOutputRoute(readBackgroundState: { true })
        XCTAssertTrue(route.isInBackground)
        XCTAssertNil(route.leadLimit())
    }

    func testMadeInTheForegroundKeepsTheRouteLimit() {
        let route = AudioOutputRoute(readBackgroundState: { false })
        XCTAssertFalse(route.isInBackground)
        XCTAssertEqual(route.leadLimit(), AudioOutputRoute(readBackgroundState: { nil }).leadLimit())
    }

    /// Made off the main thread, the state is read on the main thread.
    func testMadeOffTheMainThreadReadsTheStateOnIt() {
        let read = expectation(description: "read")
        let kept = expectation(description: "kept")
        var route: AudioOutputRoute?
        var readOnMain = false
        // a global queue's `sync` from the main thread runs on the main thread: use `async`
        DispatchQueue.global().async {
            let made = AudioOutputRoute(readBackgroundState: {
                readOnMain = Thread.isMainThread
                read.fulfill()
                return true
            })
            // after the read, which the route queued on the main queue when it was made
            DispatchQueue.main.async {
                route = made
                kept.fulfill()
            }
        }
        wait(for: [read, kept], timeout: 2, enforceOrder: true)
        XCTAssertTrue(readOnMain)
        XCTAssertEqual(route?.isInBackground, true)
        XCTAssertNil(route?.leadLimit())
    }

    func testFollowsTheBackgroundState() {
        let route = AudioOutputRoute(readBackgroundState: { false })
        var changes = 0
        route.onChange = { changes += 1 }
        route.isInBackground = true
        XCTAssertNil(route.leadLimit())
        route.isInBackground = false
        XCTAssertEqual(changes, 2)
    }
}
