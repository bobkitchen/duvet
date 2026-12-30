import AppKit
import SwiftUI

@main
struct DuvetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Duvet", id: "main") {
            ContentView()
                .environment(appDelegate.model)
                .environment(appDelegate.assistants)
        }
        .defaultSize(width: 1000, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutCommand()
                if appDelegate.updater.isAvailable {
                    Button("Check for Updates…") { appDelegate.updater.checkForUpdates() }
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("Open Recordings Folder") { appDelegate.model.openTakesFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .importExport) {
                Button("Import…") { appDelegate.model.chooseFilesToImport() }
                    .keyboardShortcut("i")
                    .disabled(appDelegate.model.isTakeInProgress)
                Button("Export…") { appDelegate.model.exporting = appDelegate.model.selectedTake }
                    .keyboardShortcut("e")
                    .disabled(appDelegate.model.selectedTake == nil || appDelegate.model.isTakeInProgress)
            }
        }

        Settings {
            SettingsView()
                .environment(appDelegate.model)
                .environment(appDelegate.assistants)
                .environment(appDelegate.updater)
        }

        Window("About Duvet", id: AboutWindow.id) {
            AboutWindow()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultPosition(.center)

        // The teleprompter, to place near the microphone.
        Window("Teleprompter", id: ScriptWindow.id) {
            ScriptWindow()
                .environment(appDelegate.model)
        }
        .defaultSize(width: 720, height: 560)
        .keyboardShortcut("t", modifiers: [.command, .shift])

        // A window rather than a sheet, so it never blocks quitting and the
        // main window stays usable beside it.
        Window("Compare", id: CompareWindow.id) {
            CompareWindow()
                .environment(appDelegate.model)
                .tint(.flatInk)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultPosition(.center)
    }
}

/// Owns the model so launch arguments and quitting can reach it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = RecorderModel()
    let updater = Updater()
    lazy var assistants = AssistantHub(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconChoice.current.apply()
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--") && $0.hasSuffix("test") }) {
            assistants.start()
            model.startSync()
        }
        if CommandLine.arguments.contains(SelfTest.signInArgument) {
            SelfTest.runSignIn()
        } else if CommandLine.arguments.contains(SelfTest.scriptArgument) {
            Task { await SelfTest.runScript(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.soundsArgument) {
            Task { await SelfTest.runSounds(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.splitArgument) {
            Task { await SelfTest.runSplit(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.importArgument) {
            Task { await SelfTest.runImport(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.listenArgument) {
            Task { await SelfTest.runListen(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.exportArgument) {
            Task { await SelfTest.runExport(model: model) }
        } else if CommandLine.arguments.contains(SelfTest.argument) {
            Task { await SelfTest.run(model: model) }
        }
    }

    /// iCloud: something changed on another device.
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        model.sync?.syncNow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        assistants.stop()
        model.finishForQuit()
    }
}

struct AboutCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About Duvet") { openWindow(id: AboutWindow.id) }
    }
}
