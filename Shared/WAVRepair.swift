import Foundation

/// Finishes a WAV recording that was cut off. AVAudioRecorder writes the
/// file's RIFF and data sizes when it stops; a recording ended by the watch
/// dying or the app being killed keeps the placeholders, so readers see no
/// audio though the samples are all there.
nonisolated enum WAVRepair {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Sets the sizes from the file's length (the data chunk runs to the end,
    /// trimmed to whole 16-bit samples). Returns the audio's byte count.
    @discardableResult
    static func fix(_ url: URL) throws -> Int {
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        let total = Int(try h.seekToEnd())
        try h.seek(toOffset: 0)
        guard total >= 12, let head = try h.read(upToCount: 12),
              head.prefix(4) == Data("RIFF".utf8), head.suffix(4) == Data("WAVE".utf8) else {
            throw Failure(description: "not a WAV file")
        }
        // walk the chunks to "data"; Apple puts a padding chunk (FLLR) before it
        var at = 12
        while at + 8 <= total {
            try h.seek(toOffset: UInt64(at))
            guard let chunk = try h.read(upToCount: 8), chunk.count == 8 else { break }
            let id = String(decoding: chunk.prefix(4), as: UTF8.self)
            let size = Int(chunk.suffix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
            if id == "data" {
                let bytes = (total - at - 8) & ~1
                try write(UInt32(bytes), at: at + 4, h)
                try write(UInt32(at + 8 + bytes - 8), at: 4, h)
                try h.truncate(atOffset: UInt64(at + 8 + bytes))
                return bytes
            }
            at += 8 + size + (size & 1)
        }
        throw Failure(description: "no audio in the file")
    }

    private static func write(_ v: UInt32, at offset: Int, _ h: FileHandle) throws {
        try h.seek(toOffset: UInt64(offset))
        try h.write(contentsOf: withUnsafeBytes(of: v.littleEndian) { Data($0) })
    }
}
