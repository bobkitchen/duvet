import SwiftUI

@main
struct VoiceoverApp: App {
    @State private var model = RecorderModel()

    var body: some Scene {
        Window("Voiceover", id: "main") {
            ContentView()
                .environment(model)
        }
        .defaultSize(width: 520, height: 680)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("Open Takes Folder") { model.openTakesFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}
