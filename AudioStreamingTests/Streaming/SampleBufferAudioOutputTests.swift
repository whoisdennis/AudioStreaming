import AVFoundation
import CoreMedia
import XCTest
@testable import AudioStreaming

final class SampleBufferAudioOutputTests: XCTestCase {
    /// After an automatic flush the output enqueues its audio again from the flush time: a buffer
    /// that straddles it is trimmed (it failed with -12735 when the buffers had no sample sizes).
    func testRenderedBuffersCanBeTrimmedFromAFlushTime() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        buffer.frameLength = 4096
        var description: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: format.streamDescription, layoutSize: 0, layout: nil,
                                                      magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                      formatDescriptionOut: &description), noErr)
        let sampleBuffer = try XCTUnwrap(SampleBufferAudioOutput.makeSampleBuffer(
            audioBufferList: buffer.mutableAudioBufferList,
            frameCount: 4096,
            startFrame: 44100,
            formatDescription: try XCTUnwrap(description),
            sampleRate: 44100,
            bytesPerFrame: format.streamDescription.pointee.mBytesPerFrame
        ))

        let flushTime = CMTime(value: 44100 + 1000, timescale: 44100)
        let trimmed = try XCTUnwrap(SampleBufferAudioOutput.trimmed(sampleBuffer, from: flushTime, sampleRate: 44100))

        XCTAssertEqual(CMSampleBufferGetNumSamples(trimmed), 3096)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(trimmed), flushTime)
        XCTAssertEqual(CMSampleBufferGetTotalSampleSize(trimmed), 3096 * 8)
    }

    /// A stall with less than the resume amount left, then the end of the stream: what is left plays and
    /// the clock runs to the end, instead of staying stopped with the end never heard.
    func testEndOfStreamResumesAStallWithLessThanTheResumeAmountLeft() throws {
        try XCTSkipUnless(hasAudioOutputDevice(), "no audio output device")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: true))
        let source = FakeDecodedAudio(frames: 22050) // 0.5 s: five full renders, then 1570 frames short of one
        let output = try XCTUnwrap(SampleBufferAudioOutput(
            format: format,
            framesRequiredAfterStall: 4410,
            bufferFrameCount: 44100,
            render: { frameCount, _ in source.take(frameCount) },
            renderableAudio: { source.renderable() }
        ))
        defer { output.shutdown() }
        output.route.leadLimitOverride = .some(nil)
        let stalled = expectation(description: "stalled")
        let resumed = expectation(description: "resumed")
        output.onStall = { stalled.fulfill() }
        output.onResume = { resumed.fulfill() }

        try output.start()
        wait(for: [stalled], timeout: 3)
        // the item is decoded to its end: 1570 frames (36 ms) left, less than the 100 ms a resume waits for
        source.finishDecoding()
        output.endOfStream()
        wait(for: [resumed], timeout: 2)
    }
}

/// Decoded audio for `SampleBufferAudioOutput`, silence, counted in frames.
private final class FakeDecodedAudio {
    private let lock = NSLock()
    private var available: UInt32
    private var decodedToTheEnd = false

    init(frames: UInt32) {
        available = frames
    }

    func take(_ frameCount: UInt32) -> (rendered: UInt32, content: UInt32) {
        lock.withLock {
            let frames = min(frameCount, available)
            available -= frames
            return (frames, frames)
        }
    }

    func renderable() -> (availableFrames: UInt32, hasPlayingEntry: Bool, playingEntryFramesLeft: Int?) {
        lock.withLock { (available, true, decodedToTheEnd ? Int(available) : nil) }
    }

    func finishDecoding() {
        lock.withLock { decodedToTheEnd = true }
    }
}
