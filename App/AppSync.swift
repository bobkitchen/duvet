import DuvetSync
import Foundation
import Security

/// iCloud sync, as this app has it: off until the person turns it on.
enum AppSync {
    static let defaultsKey = "iCloudSync"

    /// Where to sync to, or nil if this copy wasn't signed for iCloud (asking
    /// CloudKit anyway would end the app).
    static func setup() -> CloudSync.Setup? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        func entitlement(_ key: String) -> Any? { SecTaskCopyValueForEntitlement(task, key as CFString, nil) }
        guard let services = entitlement("com.apple.developer.icloud-services") as? [String], services.contains("CloudKit"),
              let container = (entitlement("com.apple.developer.icloud-container-identifiers") as? [String])?.first
        else { return nil }
        // TestFlight and App Store copies use other data than development ones.
        let environment = entitlement("com.apple.developer.icloud-container-environment") as? String ?? "Development"
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Sync/\(environment)", isDirectory: true)
        return CloudSync.Setup(containerID: container, folder: folder, bringsAudio: true)
    }
}
