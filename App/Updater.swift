import Foundation
#if !APP_STORE
import Sparkle
#endif

/// Software updates through Sparkle, from the appcast attached to the
/// latest GitHub release. Off in builds without an update key, so a
/// development build never offers to replace itself.
@MainActor @Observable
final class Updater {
    #if APP_STORE
    // The App Store build updates through the App Store.
    var isAvailable: Bool { false }
    func checkForUpdates() {}
    var automaticallyChecks = false
    #else
    @ObservationIgnored private let controller: SPUStandardUpdaterController?

    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        guard !key.isEmpty, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var automaticallyChecks: Bool {
        get {
            access(keyPath: \.automaticallyChecks)
            return controller?.updater.automaticallyChecksForUpdates ?? false
        }
        set {
            withMutation(keyPath: \.automaticallyChecks) {
                controller?.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }
    #endif
}
