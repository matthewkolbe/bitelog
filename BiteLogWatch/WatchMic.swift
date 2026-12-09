import AVFoundation
import Foundation
import Observation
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

    private(set) var state = State.idle
    /// Recordings handed off that the phone hasn't received yet.
    private(set) var waiting = 0
    /// A recording reached the phone since the app opened.
    private(set) var sent = false
    private(set) var error: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var file: URL?

    /// A recording stops and sends itself after this long: tap to start, tap
    /// to stop, so one left running would otherwise go until the watch leaves
    /// the app (minutes of room noise).
    static let maxSeconds = 20.0

    var isRecording: Bool { if case .recording = state { true } else { false } }

    override init() {
        super.init()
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
            guard r.record() else {
                error = "The microphone didn't start."
                return
            }
            recorder = r
            file = url
            let since = Date()
            state = .recording(since: since)
            Task {
                try? await Task.sleep(for: .seconds(Self.maxSeconds))
                // still this recording: not stopped and started again meanwhile
                if state == .recording(since: since) { stop() }
            }
        } catch {
            self.error = "The microphone didn't start: \(error.localizedDescription)"
        }
    }

    /// Ends the recording and sends it. Under half a second is a tap, not words.
    func stop() {
        guard case .recording(let since) = state, let r = recorder, let url = file else { return }
        r.stop()
        recorder = nil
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
        // before the session is up, the recording waits in the outbox and
        // goes out when activation completes
        guard WCSession.default.activationState == .activated else { return }
        transfer(url, captured: captured)
    }

    private func transfer(_ url: URL, captured: Date) {
        WCSession.default.transferFile(url, metadata: [
            WatchLink.idKey: url.deletingPathExtension().lastPathComponent,
            WatchLink.capturedKey: captured.timeIntervalSince1970,
            WatchLink.tzKey: TimeZone.current.identifier,
        ])
        waiting = WCSession.default.outstandingFileTransfers.count
    }

    /// Sends each outbox recording no transfer is carrying: made before the
    /// session was up, or one whose transfer failed.
    private func resendOutbox() {
        let inFlight = Set(WCSession.default.outstandingFileTransfers.map { $0.file.fileURL.lastPathComponent })
        do {
            let dir = try Self.outbox()
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path)
            where name.hasSuffix(".wav") && !inFlight.contains(name) {
                let url = dir.appendingPathComponent(name)
                // the file was made when recording started
                let made = try url.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date()
                transfer(url, captured: made)
            }
        } catch {
            self.error = "Couldn't read the unsent recordings: \(error.localizedDescription)"
        }
        waiting = WCSession.default.outstandingFileTransfers.count
    }

    // MARK: - WCSessionDelegate (called off the main thread)

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            if let error {
                self.error = "Couldn't connect to your iPhone: \(error.localizedDescription)"
            } else if state == .activated {
                resendOutbox()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        Task { @MainActor in
            if let error {
                // stays in the outbox; the next launch sends it again
                self.error = "Didn't reach your iPhone: \(error.localizedDescription)"
            } else {
                try? FileManager.default.removeItem(at: url)
                sent = true
            }
            waiting = WCSession.default.outstandingFileTransfers.count
        }
    }
}
