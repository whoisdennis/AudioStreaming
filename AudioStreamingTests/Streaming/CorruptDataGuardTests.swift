import AudioToolbox
import XCTest
@testable import AudioStreaming

/// Broken audio data ends in a parser error or no gapless info, never in a huge allocation or an overflow trap
/// (seqwit-musik#49).
final class CorruptDataGuardTests: XCTestCase {
    private func uint32(_ value: UInt32) -> Data {
        Data(withUnsafeBytes(of: value.bigEndian, Array.init))
    }

    private func uint64(_ value: UInt64) -> Data {
        Data(withUnsafeBytes(of: value.bigEndian, Array.init))
    }

    private func atom(_ type: String, payload: Data) -> Data {
        uint32(UInt32(8 + payload.count)) + type.data(using: .ascii)! + payload
    }

    func testATruncatedMoovWithAHugeExtendedSizeIsAParserError() throws {
        let ftyp = atom("ftyp", payload: Data("M4A \0\0\u{2}\0M4A isom".utf8))
        let mdat = atom("mdat", payload: Data(repeating: 0xAB, count: 64))
        let restructure = Mp4Restructure()
        _ = try restructure.checkIsOptimized(data: ftyp + mdat)
        // size32 = 1, type moov, extendedSize 1 TiB, then only a few bytes of the atom.
        let header = uint32(1) + "moov".data(using: .ascii)! + uint64(1 << 40) + Data(repeating: 0, count: 16)

        XCTAssertThrowsError(try restructure.restructureMoov(data: header)) { error in
            guard case .invalidMoovAtom? = error as? Mp4RestructureError else { return XCTFail("\(error)") }
        }
    }

    func testAPacketTableNearIntMaxGivesNoGaplessInfo() {
        var format = AudioStreamBasicDescription()
        format.mFormatID = kAudioFormatMPEG4AAC
        format.mSampleRate = 44_100
        format.mFramesPerPacket = 1024
        let table = AudioFilePacketTableInfo(mNumberValidFrames: Int64.max, mPrimingFrames: 2112, mRemainderFrames: 100)

        XCTAssertNil(GaplessInfoResolver.resolve(format: format, packetCount: 10, packetTable: table))
    }

    func testAnHEAACTableThatOverflowsWhenScaledGivesNoGaplessInfo() {
        var format = AudioStreamBasicDescription()
        format.mFormatID = kAudioFormatMPEG4AAC_HE
        format.mSampleRate = 44_100
        format.mFramesPerPacket = 2048
        let table = AudioFilePacketTableInfo(mNumberValidFrames: Int64.max / 2 + 1, mPrimingFrames: 0, mRemainderFrames: 0)

        XCTAssertNil(GaplessInfoResolver.resolve(format: format, packetCount: nil, packetTable: table))
    }
}
