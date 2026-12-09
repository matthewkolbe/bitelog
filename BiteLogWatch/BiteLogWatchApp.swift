import SwiftUI

@main
struct BiteLogWatchApp: App {
    @State private var mic = WatchMic()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack { RecordView(mic: mic) }
                .onOpenURL { url in
                    // the complication: open recording
                    if url == WatchLink.recordURL { Task { await mic.start() } }
                }
                .onChange(of: phase) { _, now in
                    // the wrist went down mid-sentence: keep what was said
                    if now == .background { mic.stop() }
                }
        }
    }
}

struct RecordView: View {
    let mic: WatchMic

    var body: some View {
        // the button is the app: it takes the screen, less one status line
        VStack(spacing: 4) {
            Button {
                if mic.isRecording { mic.stop() } else { Task { await mic.start() } }
            } label: {
                GeometryReader { g in
                    let d = min(g.size.width, g.size.height)
                    Circle().fill(mic.isRecording ? Color.red : Color.accentColor)
                        .overlay {
                            Image(systemName: mic.isRecording ? "stop.fill" : "mic.fill")
                                .font(.system(size: d * 0.38, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: d, height: d)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mic.isRecording ? "Stop and send" : "Record what you ate")

            Group {
                // anything waiting: the line opens the list, to resend or delete
                if !mic.isRecording && mic.waiting > 0 {
                    NavigationLink { WaitingView(mic: mic) } label: {
                        HStack(spacing: 2) { status; Image(systemName: "chevron.right").imageScale(.small) }
                    }
                    .buttonStyle(.plain)
                } else {
                    status
                }
            }
            .font(.footnote)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        if case .recording(let since) = mic.state {
            // time left before it sends itself
            Text(timerInterval: since...since.addingTimeInterval(WatchMic.maxSeconds), countsDown: true)
                .monospacedDigit().foregroundStyle(.red)
        } else if mic.state == .denied {
            Text("Bite Log needs the microphone: allow it in Settings › Privacy & Security › Microphone.")
        } else if let e = mic.error {
            Text(e).foregroundStyle(.red)
        } else if mic.waiting > 0 {
            Text(mic.waiting == 1 ? "1 entry waiting for your iPhone" : "\(mic.waiting) entries waiting for your iPhone")
        } else if mic.sent {
            Text("Sent to your iPhone")
        } else {
            Text("Say what you ate")
        }
    }
}

/// Recordings the phone hasn't received: send them again, or delete one.
struct WaitingView: View {
    let mic: WatchMic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(mic.pending) { p in
                    VStack(alignment: .leading) {
                        Text(p.recorded, format: .dateTime.weekday().hour().minute())
                        Text("\(Int(p.seconds.rounded())) s").font(.footnote).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { mic.discard(p) }
                    }
                }
            } footer: {
                Text("These go to your iPhone when it's nearby. Swipe one to delete it.")
            }
            Button("Send again", systemImage: "arrow.clockwise") { mic.resend(again: true) }
        }
        .navigationTitle("Waiting")
        .onChange(of: mic.waiting) { _, n in if n == 0 { dismiss() } }
    }
}
