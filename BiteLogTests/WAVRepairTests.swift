import AVFoundation
import Foundation
import Testing
@testable import BiteLog

/// A watch recording cut off mid-way (the watch died) has no sizes in its
/// header; repaired, every sample recorded is readable again.
struct WAVRepairTests {
    static let frames = 16_000 * 2  // two seconds at the watch's 16 kHz

    /// A finished 16 kHz mono 16-bit WAV, as the watch records.
    private func recording(padding: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID()).wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1,
                                                interleaved: true))
        do {
            let f = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16,
                                    interleaved: true)
            let buf = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.frames)))
            buf.frameLength = buf.frameCapacity
            for i in 0..<Self.frames { buf.int16ChannelData![0][i] = Int16(i % 2000) }
            try f.write(from: buf)
        }
        guard padding else { return url }
        // Apple's recorder puts a padding chunk before the data; insert one
        var d = try Data(contentsOf: url)
        let dataAt = try #require(d.range(of: Data("data".utf8))).lowerBound
        var fllr = Data("FLLR".utf8)
        fllr.append(contentsOf: withUnsafeBytes(of: UInt32(10).littleEndian) { Array($0) })
        fllr.append(Data(count: 10))
        d.insert(contentsOf: fllr, at: dataAt)
        try d.write(to: url)
        return url
    }

    /// What a recording cut off mid-way looks like: placeholder sizes.
    private func cutOff(_ url: URL) throws {
        var d = try Data(contentsOf: url)
        d.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        let dataAt = try #require(d.range(of: Data("data".utf8))).lowerBound
        d.replaceSubrange(dataAt + 4..<dataAt + 8, with: [0, 0, 0, 0])
        try d.write(to: url)
    }

    private func readableFrames(_ url: URL) -> Int64 {
        (try? AVAudioFile(forReading: url).length) ?? 0
    }

    @Test(arguments: [false, true])
    func cutOffRecordingReadsWhole(padding: Bool) throws {
        let url = try recording(padding: padding)
        defer { try? FileManager.default.removeItem(at: url) }
        try cutOff(url)
        #expect(readableFrames(url) < Int64(Self.frames))
        #expect(try WAVRepair.fix(url) == Self.frames * 2)
        #expect(readableFrames(url) == Int64(Self.frames))
    }

    @Test func finishedRecordingIsUnchanged() throws {
        let url = try recording()
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try Data(contentsOf: url)
        try WAVRepair.fix(url)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func halfASampleAtTheEndIsDropped() throws {
        let url = try recording()
        defer { try? FileManager.default.removeItem(at: url) }
        try cutOff(url)
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data([7]))  // the watch died mid-sample
        try h.close()
        #expect(try WAVRepair.fix(url) == Self.frames * 2)
        #expect(readableFrames(url) == Int64(Self.frames))
    }

    @Test func emptyOrHeaderlessFileIsNotAWAV() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        #expect(throws: WAVRepair.Failure.self) { try WAVRepair.fix(url) }
        try Data("RIFF\0\0\0\0WAVEfmt ".utf8).write(to: url)
        #expect(throws: WAVRepair.Failure.self) { try WAVRepair.fix(url) }
    }
}
