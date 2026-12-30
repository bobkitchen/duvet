import AppKit
import DuvetCore
import DuvetSync
import SwiftUI

/// Duvet ▸ Settings… (⌘,): General, Appearance and Assistants.
struct SettingsView: View {
    enum Pane: String { case general, appearance, assistants }

    @AppStorage("settingsTab") private var tab: Pane = .general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: .general) {
                GeneralSettings()
            }
            Tab("Appearance", systemImage: "paintbrush", value: .appearance) {
                AppearanceSettings()
            }
            Tab("Assistants", systemImage: "sparkles", value: .assistants) {
                AssistantSettings()
            }
        }
        .frame(width: 540)
        .tint(.flatInk)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(RecorderModel.self) private var model
    @Environment(Updater.self) private var updater

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection("Recordings") {
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(Color.flatInk2)
                    Text(model.store.folder.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Show in Finder") { model.openTakesFolder() }
                        .buttonStyle(.flat)
                }
                Text("Your recordings, the finished versions and exports live here. Originals are never changed.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sync = model.sync {
                Hairline()
                SyncSettings(sync: sync)
            }
            Hairline()
            SettingsSection("Updates") {
                if updater.isAvailable {
                    @Bindable var updater = updater
                    Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                        .toggleStyle(.flatSwitch)
                        .font(.flatLabel)
                        .foregroundStyle(Color.flatInk)
                    HStack {
                        Text("Version \(Bundle.main.shortVersion)").font(.flatMeta).foregroundStyle(Color.flatInk2)
                        Spacer()
                        Button("Check Now") { updater.checkForUpdates() }.buttonStyle(.flat)
                    }
                } else {
                    Text("Version \(Bundle.main.shortVersion). This build doesn't update itself.")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

private struct SyncSettings: View {
    @Environment(RecorderModel.self) private var model
    @AppStorage(AppSync.defaultsKey) private var isOn = false
    let sync: CloudSync

    var body: some View {
        SettingsSection("iCloud") {
            Toggle("Sync recordings and the script", isOn: Binding(get: { isOn }, set: { model.setSync($0) }))
                .toggleStyle(.flatSwitch)
                .font(.flatLabel)
                .foregroundStyle(Color.flatInk)
            if let status {
                HStack(spacing: 10) {
                    Text(status)
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if isOn { Button("Sync Now") { sync.syncNow() }.buttonStyle(.flat) }
                }
            }
            Text("Keeps the originals, your edits and the teleprompter's script the same on every device signed in to your iCloud account. Deleting a recording in Duvet deletes it on all of them.")
                .font(.flatMeta).foregroundStyle(Color.flatInk2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String? {
        switch sync.status {
        case .off: nil
        case .starting: "Connecting to iCloud…"
        case .working:
            if sync.sendingCount > 0 {
                "Sending \(count(sync.sendingCount))…"
            } else if !sync.elsewhere.isEmpty {
                "Downloading \(count(sync.elsewhere.count))…"
            } else {
                "Syncing…"
            }
        case .upToDate(let date): "Up to date. Checked at \(date.formatted(date: .omitted, time: .shortened))."
        case .waiting(let reason), .stopped(let reason): reason
        }
    }

    private func count(_ number: Int) -> String { number == 1 ? "1 recording" : "\(number) recordings" }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @AppStorage(AppIconChoice.defaultsKey) private var icon: AppIconChoice = .littleGhost

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection("App icon") {
                HStack(spacing: 12) {
                    ForEach(AppIconChoice.allCases) { choice in
                        IconTile(choice: choice, isSelected: icon == choice) {
                            icon = choice
                            choice.apply()
                        }
                    }
                }
                .padding(.vertical, 4)
                Text("Changes the icon in the Dock while Duvet is open. Finder and Launchpad keep Little Ghost.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct IconTile: View {
    let choice: AppIconChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(nsImage: choice.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 84, height: 84)
                Text(choice.name)
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(isSelected ? Color.flatFill : .clear, in: .rect(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.flatInk : Color.flatFieldLine, lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(choice.name) icon")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Assistants

/// Claude and ChatGPT, side by side: what each one does, whether it's
/// connected, and the one button that changes that.
struct AssistantSettings: View {
    @Environment(AssistantHub.self) private var hub
    @State private var copied: String?
    @State private var showsOther = false

    private var relay: String { AssistantHub.relayURL.path }

    var body: some View {
        @Bindable var hub = hub
        VStack(alignment: .leading, spacing: 0) {
            ClaudeSection()
            Hairline()
            ChatGPTSection()
            Hairline()
            SettingsSection(nil) {
                Toggle(isOn: $hub.isEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Let apps control Duvet").font(.flatLabel).foregroundStyle(Color.flatInk)
                        SettingsNote("For Claude, and any other app that speaks MCP. They can open and listen to your recordings. ChatGPT only reads words, so this doesn't affect it.")
                    }
                }
                .toggleStyle(.flatSwitch)
                DisclosureGroup(isExpanded: $showsOther) {
                    VStack(alignment: .leading, spacing: 8) {
                        SettingsNote("Add this to the other app as a local (stdio) MCP server:")
                        snippet(relay, id: "path")
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Connect another app").font(.flatLabel).foregroundStyle(Color.flatInk)
                }
                let others = hub.connectedNames.filter { $0 != "Claude" }
                if !others.isEmpty {
                    ConnectionRow(.on, "Connected: " + others.joined(separator: ", ")) {}
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func snippet(_ text: String, id: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color.flatInk)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(copied == id ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = id
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if copied == id { copied = nil }
                }
            }
            .buttonStyle(.flat)
        }
        .padding(10)
        .background(Color.flatField, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.flatFieldLine))
    }
}

/// Claude works Duvet from its own window.
private struct ClaudeSection: View {
    @Environment(AssistantHub.self) private var hub

    var body: some View {
        SettingsSection("Claude") {
            SettingsNote("Works Duvet for you. Ask Claude to clean, trim or export a recording, and it uses the same controls you do. To do that, Claude can get a recording\u{2019}s sound, its words, and pictures of Duvet\u{2019}s window. It asks you before it records.")
            if !hub.isEnabled {
                if hub.claudeLastConnected == nil {
                    ConnectionRow(.off, "Not connected") { connect("Connect to Claude") }
                } else {
                    ConnectionRow(.off, "Off, because apps can't control Duvet.") {
                        Button("Turn On") { hub.isEnabled = true }.buttonStyle(.flat)
                    }
                }
            } else if let error = hub.listenerError {
                ConnectionRow(.warning, error) {}
            } else if hub.isClaudeConnected {
                ConnectionRow(.on, "Connected" + (hub.activity.map { " · \($0)…" } ?? "")) {
                    Button("Open Claude") { ClaudeDesktopExtension.openClaude() }.buttonStyle(.flat)
                }
            } else {
                switch hub.claudeSetup {
                case .opening:
                    ConnectionRow(.busy, "Opening Claude…") {}
                case .waiting:
                    ConnectionRow(.busy, "In Claude, choose Install. This changes when it connects.") {
                        Button("Cancel") { hub.cancelClaudeSetup() }.buttonStyle(.flat)
                    }
                case .failed(let problem):
                    ConnectionRow(.warning, problem) { connect("Try Again") }
                case .idle:
                    if let last = hub.claudeLastConnected {
                        ConnectionRow(.off, "Not connected now. Last connected \(last.formatted(.relative(presentation: .named))). Restarting Claude reconnects it.") {
                            Button("Set Up Again") { hub.setUpClaude() }.buttonStyle(.flat)
                        }
                    } else {
                        ConnectionRow(.off, "Not connected") { connect("Connect to Claude") }
                    }
                }
            }
        }
    }

    private func connect(_ title: String) -> some View {
        Button(title) { hub.setUpClaude() }.buttonStyle(.flatProminent)
    }
}

/// Sign in with ChatGPT, so Tidy Up reads the words with a ChatGPT model.
private struct ChatGPTSection: View {
    @State private var account = ChatGPTAccount.shared
    @State private var models: [ChatGPTReader.Model] = []
    @State private var model = ChatGPTReader.chosenModel ?? ""

    var body: some View {
        SettingsSection("ChatGPT") {
            SettingsNote("Helps Tidy Up find where you corrected yourself. It gets a recording's words, never the audio, and uses your ChatGPT plan. Without it, Tidy Up uses Apple's model on this Mac.")
            switch account.phase {
            case .signedOut:
                ConnectionRow(.off, "Not connected") {
                    Button("Continue with ChatGPT") { signIn() }.buttonStyle(.flatProminent)
                }
            case .signingIn:
                ConnectionRow(.busy, "Finish signing in in your browser. This changes when you're done.") {
                    Button("Cancel") { account.cancelSignIn() }.buttonStyle(.flat)
                }
            case .signedIn(let email):
                if account.canUsePlan {
                    ConnectionRow(.on, "Connected" + (email.map { " · \($0)" } ?? "")) {
                        Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTAccount.manageUsageURL) }
                            .buttonStyle(.flat)
                        signOut
                    }
                } else {
                    ConnectionRow(.warning, "Signed in, but plan use wasn't allowed. Sign in again and allow it.") {
                        Button("Sign In Again") { signIn() }.buttonStyle(.flatProminent)
                        signOut
                    }
                }
                if account.canUsePlan, !models.isEmpty {
                    Picker("Model", selection: $model) {
                        ForEach(models) { Text($0.displayName).tag($0.slug) }
                    }
                    .font(.flatLabel)
                    .fixedSize()
                    .onChange(of: model) { _, new in ChatGPTReader.chosenModel = new }
                }
            }
            if let problem = account.problem {
                Text(problem).font(.flatMeta).foregroundStyle(Color.flatWarn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: account.phase) { await loadModels() }
    }

    private var signOut: some View {
        Button("Sign Out") { account.signOut(); models = [] }.buttonStyle(.flat)
    }

    private func signIn() { Task { await account.signIn() } }

    private func loadModels() async {
        guard account.canUsePlan else { return }
        do {
            models = try await ChatGPTReader.models()
            if !models.contains(where: { $0.slug == model }), let first = models.first {
                model = first.slug
                ChatGPTReader.chosenModel = first.slug
            }
        } catch {
            account.report(error.localizedDescription)
        }
    }
}

/// Whether something is connected, and the buttons that change it.
private struct ConnectionRow<Buttons: View>: View {
    enum State { case off, busy, on, warning }

    let state: State
    let text: String
    @ViewBuilder let buttons: Buttons

    init(_ state: State, _ text: String, @ViewBuilder buttons: () -> Buttons) {
        self.state = state
        self.text = text
        self.buttons = buttons()
    }

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .busy: ProgressView().controlSize(.small)
            case .on: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.flatGood)
            case .off: Circle().fill(Color.flatInk3).frame(width: 7, height: 7)
            case .warning: Circle().fill(Color.flatWarn).frame(width: 7, height: 7)
            }
            Text(text)
                .font(.flatMeta)
                .foregroundStyle(state == .warning ? Color.flatWarn : state == .on ? Color.flatInk : Color.flatInk2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            buttons
        }
        .frame(minHeight: 28)
    }
}

/// A short explanation under a setting.
private struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.flatMeta).foregroundStyle(Color.flatInk2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.flatHeading).foregroundStyle(Color.flatInk) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

/// In the toolbar while an assistant is connected: who, and what it's doing.
struct AssistantChip: View {
    /// Just the dot, for narrow windows.
    var compact = false
    @State private var isHovered = false
    @Environment(AssistantHub.self) private var hub
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var tab: SettingsView.Pane = .general

    var body: some View {
        Button {
            tab = .assistants
            openSettings()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.flatGood).frame(width: 7, height: 7)
                if !compact {
                    Text(hub.activity ?? hub.connectedNames.first ?? "Assistant")
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isHovered ? Color.flatInk : Color.flatInk2)
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(isHovered ? Color.flatFill : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(hub.connectedNames.joined(separator: ", ")) connected. Click for Assistants settings.")
        .accessibilityLabel("Assistant connected: \(hub.connectedNames.joined(separator: ", "))")
    }
}
