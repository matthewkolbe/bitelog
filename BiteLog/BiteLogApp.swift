import SwiftUI
import UIKit

@main
struct BiteLogApp: App {
    init() {
        // iOS may launch the app in the background just to hand over a watch recording
        WatchInbox.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

/// File names in Application Support. UI tests (launched with -uitest) get
/// their own files, emptied at launch, so they never touch the user's log or
/// model list.
enum AppFiles {
    static let uiTest = CommandLine.arguments.contains("-uitest")

    static func name(_ base: String, _ ext: String) -> String {
        uiTest ? "\(base)-uitest.\(ext)" : "\(base).\(ext)"
    }

    static func resetUITestFiles() throws {
        guard uiTest else { return }
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) where f.contains("-uitest") {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }
}

/// Everything the screens share, opened once at launch.
struct AppModel {
    let foods: FoodDB
    let log: LogDB
    let profiles: ProfileStore
    let client: LLMClient
    let logger: Logger

    private static var opened: Result<AppModel, Error>?

    /// The app's model, opened on first use: by the screen, or by a watch
    /// recording arriving while the app runs in the background.
    static func shared() -> Result<AppModel, Error> {
        if let opened { return opened }
        let m = Result { try open() }
        opened = m
        if case .success(let model) = m { WatchInbox.drain(into: model) }
        return m
    }

    private static func open() throws -> AppModel {
        try AppFiles.resetUITestFiles()
        let foods = try FoodDB.app()
        let log = try LogDB.app()
        // nutrients added since items were logged (recipes got theirs when the foods opened)
        try log.fillUnfilled(from: foods)
        let profiles = try ProfileStore.app()
        let client = LLMClient()
        let logger = Logger(foods: foods, log: log, brain: try Brain.bundled(), client: client, profiles: profiles)
        // entries keep going when the app leaves the screen, as long as iOS
        // allows; whatever it cuts off runs again when the app is back
        logger.keepAlive = { let t = BackgroundTime("Logging"); return t.end }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                               queue: .main) { _ in MainActor.assumeIsolated { logger.leftApp() } }
        return AppModel(foods: foods, log: log, profiles: profiles, client: client, logger: logger)
    }
}

/// Background running time from iOS, until `end` or iOS takes it back.
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

struct ContentView: View {
    @State private var model: Result<AppModel, Error>?

    var body: some View {
        switch model {
        case nil:
            ProgressView().task { model = AppModel.shared() }
        case .failure(let e):
            ContentUnavailableView("Bite Log didn't start", systemImage: "exclamationmark.triangle",
                                   description: Text(String(describing: e)))
        case .success(let m) where m.profiles.profiles.isEmpty:
            SetupView(store: m.profiles, client: m.client)
        case .success(let m):
            TabView {
                Tab("Today", systemImage: "fork.knife") {
                    NavigationStack { TodayView(model: m) }
                }
                Tab("Settings", systemImage: "gearshape") {
                    NavigationStack { SettingsView(model: m, store: m.profiles, client: m.client) }
                }
            }
        }
    }
}
