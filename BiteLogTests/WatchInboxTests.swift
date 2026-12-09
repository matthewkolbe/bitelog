import Foundation
import Testing
@testable import BiteLog

/// Recordings from the watch: kept from the transfer, then one entry each, on
/// the day and time they were recorded where the watch was.
@MainActor
struct WatchInboxTests {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID())")
    let log: LogDB

    init() throws {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        log = try LogDB(path: tmp.appendingPathComponent("log.db").path)
    }

    /// A delivered transfer: a file somewhere iOS put it.
    private func delivered(_ bytes: String = "RIFF") throws -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("delivered-\(UUID()).wav")
        try Data(bytes.utf8).write(to: f)
        return f
    }

    private func inbox() throws -> URL {
        let d = tmp.appendingPathComponent("watch-inbox")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func recordingBecomesOneEntryOnTheWatchsDay() throws {
        let id = UUID().uuidString.lowercased()
        // Dec 1 in UTC, Dec 2 in Tokyo: the day comes from the watch's zone
        let captured = try #require(ISO8601DateFormatter().date(from: "2026-12-01T15:30:00Z"))
        let md: [String: Any] = [WatchLink.idKey: id, WatchLink.capturedKey: captured.timeIntervalSince1970,
                                 WatchLink.tzKey: "Asia/Tokyo"]
        let dir = try inbox()
        try WatchInbox.keep(try delivered("words"), metadata: md, in: dir)
        try WatchInbox.drain(dir, into: log)
        defer { Media.remove("watch-\(id).wav") }

        let entries = try log.entries(day: "2026-12-02")  // 00:30 on Dec 2 in Tokyo
        #expect(entries.count == 1)
        let e = try #require(entries.first)
        #expect(e.audio == "watch-\(id).wav")
        #expect(e.tz == "Asia/Tokyo")
        #expect(e.createdAt == captured)
        #expect(try String(contentsOf: Media.url("watch-\(id).wav"), encoding: .utf8) == "words")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)

        // the watch delivered it again: still one entry
        try WatchInbox.keep(try delivered("words"), metadata: md, in: dir)
        try WatchInbox.drain(dir, into: log)
        #expect(try log.entries(day: "2026-12-02").count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func futureTimeIsClampedToNow() throws {
        let id = UUID().uuidString.lowercased()
        let dir = try inbox()
        try WatchInbox.keep(try delivered(), metadata: [WatchLink.idKey: id,
                                                        WatchLink.capturedKey: Date().timeIntervalSince1970 + 86_400 * 3,
                                                        WatchLink.tzKey: TimeZone.current.identifier], in: dir)
        try WatchInbox.drain(dir, into: log)
        defer { Media.remove("watch-\(id).wav") }
        let e = try #require(try log.entries(day: LogDB.day(Date(), .current)).first)
        #expect(e.createdAt <= Date())
    }

    @Test func badMetadataIsRefused() throws {
        let dir = try inbox()
        // an id that isn't a UUID could name a path outside the inbox
        #expect(throws: CocoaError.self) {
            try WatchInbox.keep(try delivered(), metadata: [WatchLink.idKey: "../log",
                                                            WatchLink.capturedKey: 0.0, WatchLink.tzKey: "UTC"], in: dir)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}
