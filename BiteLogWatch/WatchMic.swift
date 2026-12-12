import AVFoundation
import Foundation
import Observation
import os
import WatchConnectivity

/// Records what the user says and hands it to WatchConnectivity, which
/// delivers it to the phone when it can (now, or once the phone is back in
/// range) even if the phone app isn't running. The phone makes the entry.
@Observable
final class WatchMic: NSObject, WCSessionDelegate {
    enum State: Equatable {
        case idle
        case recording(since: Date)
        case denied
    }

    /// A recording the phone hasn't confirmed yet.
    struct Pending: Identifiable, Equatable {
        let id: String
        let recorded: Date
        let seconds: Double
    }

    private(set) var state = State.idle
    /// The outbox: recordings the phone hasn't confirmed, oldest first. The
    /// files are the record, so this survives the app or the watch dying.
    private(set) var pending: [Pending] = []
    var waiting: Int { pending.count }
    /// A recording reached the phone since the app opened.
    private(set) var sent = false
    private(set) var error: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var finished: RecorderFinished?
    private static let log = os.Logger(subsystem: "app.bitelog.ios.watchkitapp", category: "transfer")

    /// A recording stops and sends itself after this long: tap to start, tap
    /// to stop, so one left running would otherwise go until the watch leaves
    /// the app (minutes of room noise). The recorder enforces it, not an app
    /// timer: with the wrist down, watchOS holds the app's timers while the
    /// microphone keeps going.
    static let maxSeconds = 20.0

    var isRecording: Bool { if case .recording = state { true } else { false } }

    override init() {
        super.init()
        refresh()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Recordings stay here until the phone has them: the transfer reads the
    /// file while it runs.
    private static func outbox() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let d = base.appendingPathComponent("outbox")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func start() async {
        guard !isRecording else { return }
        error = nil
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .denied: state = .denied; return
        default:
            guard await AVAudioApplication.requestRecordPermission() else { state = .denied; return }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            let id = UUID().uuidString.lowercased()
            let url = try Self.outbox().appendingPathComponent("\(id).wav")
            // the phone's own recording format, which its speech model reads
            let r = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ])
            // the recorder stopped itself at the limit (or the system ended
            // it): send what it has. A stop the user made has already cleared
            // `recorder`, so this does nothing then.
            let done = RecorderFinished { [weak self] in
                Task { @MainActor in
                    guard let self, let recorder = self.recorder, recorder === r else { return }
                    self.stop()
                }
            }
            r.delegate = done
            finished = done
            guard r.record(forDuration: Self.maxSeconds) else {
                error = "The microphone didn't start."
                return
            }
            recorder = r
            file = url
            state = .recording(since: Date())
        } catch {
            self.error = "The microphone didn't start: \(error.localizedDescription)"
        }
    }

    /// Ends the recording and sends it. Under half a second is a tap, not words.
    func stop() {
        guard case .recording(let since) = state, let r = recorder, let url = file else { return }
        r.stop()
        recorder = nil
        finished = nil
        file = nil
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard Date().timeIntervalSince(since) >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        send(url, captured: since)
    }

    private func send(_ url: URL, captured: Date) {
        sent = false
        refresh()
        // before the session is up, the recording waits in the outbox and
        // goes out when activation completes
        guard WCSession.default.activationState == .activated else { return }
        transfer(url, captured: captured)
    }

    private func transfer(_ url: URL, captured: Date) {
        let id = url.deletingPathExtension().lastPathComponent
        Self.log.info("sending \(id, privacy: .public)")
        WCSession.default.transferFile(url, metadata: [
            WatchLink.idKey: id,
            WatchLink.capturedKey: captured.timeIntervalSince1970,
            WatchLink.tzKey: TimeZone.current.identifier,
        ])
    }

    /// The recording's id, as its transfer's metadata carries it.
    private nonisolated static func id(_ t: WCSessionFileTransfer) -> String? {
        t.file.metadata?[WatchLink.idKey] as? String
    }

    /// Reads the outbox into `pending`. A recording cut off mid-way (the watch
    /// died, the app was killed) is finished first, so what was said still
    /// goes; one too short to hold words is a tap, and goes away.
    private func refresh() {
        do {
            let dir = try Self.outbox()
            var found: [Pending] = []
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".wav") {
                let url = dir.appendingPathComponent(name)
                if url == file { continue }  // being recorded
                let bytes: Int
                do {
                    bytes = try WAVRepair.fix(url)
                } catch is WAVRepair.Failure {
                    bytes = 0  // no WAV header or data: it died before anything was recorded
                }
                let seconds = Double(bytes) / 32_000  // 16 kHz, 16-bit mono
                if seconds < 0.5 {
                    Self.log.info("dropping \(name, privacy: .public): \(seconds) s")
                    for t in WCSession.default.outstandingFileTransfers where Self.id(t) == String(name.dropLast(4)) {
                        t.cancel()
                    }
                    try FileManager.default.removeItem(at: url)
                    continue
                }
                let made = try url.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date()
                found.append(Pending(id: String(name.dropLast(4)), recorded: made, seconds: seconds))
            }
            pending = found.sorted { $0.recorded < $1.recorded }
        } catch {
            self.error = "Couldn't read the unsent recordings: \(error.localizedDescription)"
        }
    }

    /// Sends each waiting recording no transfer is carrying: made before the
    /// session was up, or one whose transfer failed. `again` cancels the
    /// transfers already queued and starts them over.
    func resend(again: Bool = false) {
        guard WCSession.default.activationState == .activated else { return }
        error = nil
        refresh()
        var inFlight = Set<String>()
        for t in WCSession.default.outstandingFileTransfers {
            if again { t.cancel() } else if let id = Self.id(t) { inFlight.insert(id) }
        }
        guard let dir = try? Self.outbox() else { return }
        for p in pending where !inFlight.contains(p.id) {
            transfer(dir.appendingPathComponent("\(p.id).wav"), captured: p.recorded)
        }
    }

    /// Deletes a waiting recording; it won't be logged.
    func discard(_ p: Pending) {
        for t in WCSession.default.outstandingFileTransfers where Self.id(t) == p.id { t.cancel() }
        do {
            try FileManager.default.removeItem(at: try Self.outbox().appendingPathComponent("\(p.id).wav"))
        } catch {
            self.error = "Couldn't delete it: \(error.localizedDescription)"
        }
        refresh()
    }

    // MARK: - WCSessionDelegate (called off the main thread)

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            if let error {
                Self.log.error("activation: \(String(describing: error), privacy: .public)")
                self.error = "Couldn't connect to your iPhone: \(error.localizedDescription)"
            } else if state == .activated {
                resend()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        // by id: the transfer's file URL can be the system's copy, not the outbox's
        let id = Self.id(fileTransfer)
        Task { @MainActor in
            if let error {
                Self.log.error("\(id ?? "?", privacy: .public) failed: \(String(describing: error), privacy: .public)")
                // a transfer cancelled by Delete or Send again isn't news: the
                // recording is gone, or a new transfer carries it
                let carried = WCSession.default.outstandingFileTransfers.contains { Self.id($0) == id }
                if !carried, pending.contains(where: { $0.id == id }) {
                    self.error = "Didn't reach your iPhone: \(error.localizedDescription)"
                }
            } else if let id {
                Self.log.info("\(id, privacy: .public) delivered")
                if let dir = try? Self.outbox() {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).wav"))
                }
                sent = true
            }
            refresh()
        }
    }
}

/// AVAudioRecorder's delegate (it holds it weakly; WatchMic keeps it).
private final class RecorderFinished: NSObject, AVAudioRecorderDelegate {
    let done: @Sendable () -> Void

    init(_ done: @escaping @Sendable () -> Void) { self.done = done }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        done()
    }
}
