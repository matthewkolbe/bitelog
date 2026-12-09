import Foundation
import os
import WatchConnectivity

/// Recordings from the watch. Each arrives as a file transfer, which iOS
/// delivers even when it has to launch the app in the background to do it; the
/// file is kept in an inbox folder at once (iOS deletes it when the delegate
/// call returns), then becomes a voice entry like one recorded on the phone.
final class WatchInbox: NSObject, WCSessionDelegate {
    static let shared = WatchInbox()
    nonisolated private static let log = os.Logger(subsystem: "app.bitelog.ios", category: "watch")

    func start() {
        guard WCSession.isSupported(), !AppFiles.uiTest else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated private static func dir() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let d = base.appendingPathComponent("watch-inbox")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// What the watch said about a recording, kept beside it.
    nonisolated private struct Meta: Codable {
        let captured: Double
        let tz: String
    }

    /// Makes entries of what's in the inbox and starts the model on them.
    static func drain(into model: AppModel) {
        do {
            try drain(try dir(), into: model.log)
        } catch {
            log.error("watch inbox: \(String(describing: error), privacy: .public)")
        }
        model.logger.kick()
    }

    /// Makes an entry of each recording in `dir`. Safe to call again: the media
    /// name is the watch's id, so a recording whose entry was made before a
    /// crash (or that the watch delivered twice) isn't logged twice.
    static func drain(_ dir: URL, into log: LogDB) throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        for json in files.sorted() {
            let id = String(json.dropLast(".json".count))
            let wav = dir.appendingPathComponent("\(id).wav"), metaURL = dir.appendingPathComponent(json)
            let meta = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: metaURL))
            let name = "watch-\(id).wav"
            if try !log.hasEntry(audio: name) {
                let dest = try Media.url(name)
                try? FileManager.default.removeItem(at: dest)  // copied before a crash, entry never made
                try FileManager.default.copyItem(at: wav, to: dest)
                // a watch clock running fast can't log the future
                let when = min(Date(timeIntervalSince1970: meta.captured), Date())
                guard let tz = TimeZone(identifier: meta.tz) else {
                    throw CocoaError(.coderInvalidValue, userInfo: [NSDebugDescriptionErrorKey: "unknown time zone \(meta.tz)"])
                }
                _ = try log.addEntry(audio: name, at: when, tz: tz)
            }
            try FileManager.default.removeItem(at: wav)
            try FileManager.default.removeItem(at: metaURL)
        }
    }

    /// Moves a delivered recording into `dir` with what the watch said about it.
    nonisolated static func keep(_ file: URL, metadata md: [String: Any], in dir: URL) throws {
        guard let id = md[WatchLink.idKey] as? String, UUID(uuidString: id) != nil,
              let captured = md[WatchLink.capturedKey] as? Double, let tz = md[WatchLink.tzKey] as? String else {
            throw CocoaError(.coderInvalidValue, userInfo: [NSDebugDescriptionErrorKey: "bad metadata \(md)"])
        }
        let wav = dir.appendingPathComponent("\(id).wav")
        try? FileManager.default.removeItem(at: wav)  // the same transfer delivered twice
        try FileManager.default.moveItem(at: file, to: wav)
        // the metadata last: drain only takes recordings that have it
        try JSONEncoder().encode(Meta(captured: captured, tz: tz))
            .write(to: dir.appendingPathComponent("\(id).json"), options: .atomic)
    }

    // MARK: - WCSessionDelegate (called off the main thread)

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            // iOS deletes the file when this returns
            try Self.keep(file.fileURL, metadata: file.metadata ?? [:], in: Self.dir())
        } catch {
            Self.log.error("watch recording not kept: \(String(describing: error), privacy: .public)")
            return
        }
        Task { @MainActor in
            if case .success(let m) = AppModel.shared() { WatchInbox.drain(into: m) }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        if let error { Self.log.error("watch session: \(String(describing: error), privacy: .public)") }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The user switched to another watch: talk to that one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
