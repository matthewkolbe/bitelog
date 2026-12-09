import Foundation

/// What the watch and the phone agree on: the watch sends each recording as a
/// WatchConnectivity file transfer with this metadata, and the complication
/// opens the watch app with `recordURL`.
nonisolated enum WatchLink {
    /// Names the recording; a transfer delivered twice makes one entry.
    static let idKey = "id"
    /// When the recording started, seconds since 1970: a recording that waits
    /// on the watch still lands on the day and time it was eaten.
    static let capturedKey = "captured"
    /// The watch's time zone identifier at recording time.
    static let tzKey = "tz"

    static let recordURL = URL(string: "bitelog://record")!
}
