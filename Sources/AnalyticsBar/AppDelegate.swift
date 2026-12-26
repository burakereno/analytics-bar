import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let environment = AppEnvironment.live()
        self.environment = environment
        statusBarController = StatusBarController(
            model: environment.model,
            preferences: environment.preferences,
            systemSettings: environment.systemSettings,
            updateChecker: environment.updateChecker,
            updateInstaller: environment.updateInstaller
        )
        confirmUpdateLaunch()
        Task {
            await environment.model.bootstrap()
            if environment.checksForUpdatesAutomatically {
                await environment.updateChecker.checkAutomatically()
            }
        }
    }

    private func confirmUpdateLaunch() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--analytics-update"), args.indices.contains(index + 1),
              let nonce = UUID(uuidString: args[index + 1]),
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AnalyticsBarInstaller." + nonce.uuidString)
        let fields = [nonce.uuidString, version, Bundle.main.bundleURL.resolvingSymlinksInPath().path, String(getpid())]
        let receipt = Data((fields.joined(separator: "\n") + "\n").utf8)
        try? receipt.write(to: directory.appendingPathComponent("started"), options: .withoutOverwriting)
    }
}
