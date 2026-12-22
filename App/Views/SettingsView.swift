import AppKit
import DuvetCore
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
            Hairline()
            SettingsSection("Sound quality") {
                @Bindable var model = model
                FlatSegmentedPicker(label: "Sound quality", selection: $model.quality, options: CleanOptions.Style.allCases) { $0.title }
                Text("Best also takes out room echo. The first time, it needs a minute or two for each minute recorded, and you hear the Fast version until it's ready. This is for new recordings; the ones you have stay as they are.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
                if model.quality == .clean, !model.cleanModel.isReady { ModelRow(model: model.cleanModel) }
            }
            Hairline()
            ChatGPTSection()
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

// MARK: - ChatGPT

/// Sign in with ChatGPT, so Tidy Up reads the words with a ChatGPT model.
private struct ChatGPTSection: View {
    @State private var account = ChatGPTAccount.shared
    @State private var models: [ChatGPTReader.Model] = []
    @State private var model = ChatGPTReader.chosenModel ?? ""

    var body: some View {
        SettingsSection("Reading your words") {
            Text("Tidy Up reads what you said to find where you corrected yourself. Signed in with ChatGPT, it sends a recording's words (never the audio) to ChatGPT on your plan. Otherwise it uses Apple's on-device model.")
                .font(.flatMeta).foregroundStyle(Color.flatInk2)
                .fixedSize(horizontal: false, vertical: true)
            switch account.phase {
            case .signedOut:
                Button("Continue with ChatGPT") { Task { await account.signIn() } }
                    .buttonStyle(.flatProminent)
            case .signingIn:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…").font(.flatMeta).foregroundStyle(Color.flatInk2)
                    Spacer()
                    Button("Cancel") { account.cancelSignIn() }.buttonStyle(.flat)
                }
            case .signedIn(let email):
                HStack(spacing: 8) {
                    Circle().fill(account.canUsePlan ? Color.flatGood : Color.flatWarn).frame(width: 7, height: 7)
                    Text(account.canUsePlan
                         ? "Using ChatGPT plan" + (email.map { " · \($0)" } ?? "")
                         : "Signed in, but plan use wasn't allowed. Sign in again and allow it.")
                        .font(.flatMeta).foregroundStyle(Color.flatInk)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTAccount.manageUsageURL) }
                        .buttonStyle(.flat)
                    Button("Sign Out") { account.signOut(); models = [] }
                        .buttonStyle(.flat)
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

/// Connect Claude (or any MCP client) so it can see, hear and control
/// Duvet.
struct AssistantSettings: View {
    @Environment(AssistantHub.self) private var hub
    @State private var copied: String?
    @State private var installing = false
    @State private var installMessage: String?
    @State private var showsOther = false

    private var relay: String { AssistantHub.relayURL.path }

    var body: some View {
        @Bindable var hub = hub
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(nil) {
                Toggle(isOn: $hub.isEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Let assistants connect").font(.flatLabel).foregroundStyle(Color.flatInk)
                        Text("Claude, or any app that speaks MCP, can see what Duvet is doing, look at and listen to your recordings, and use the same controls you do.")
                            .font(.flatMeta).foregroundStyle(Color.flatInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.flatSwitch)
                status
            }
            Hairline()
            SettingsSection("Claude") {
                HStack(alignment: .center, spacing: 12) {
                    Text("Adds Duvet to Claude as an extension. It works in the Claude app's chats and its Code tab. Claude asks you to confirm, then it's ready.")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(installing ? "Opening Claude…" : "Connect to Claude") { connectDesktop() }
                        .buttonStyle(.flatProminent)
                        .disabled(installing || !hub.isEnabled)
                }
                if let installMessage {
                    Text(installMessage).font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Hairline()
            DisclosureGroup(isExpanded: $showsOther) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Any other app that speaks MCP can run Duvet's connector as a local (stdio) server:")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                    snippet(relay, id: "path")
                }
                .padding(.top, 8)
            } label: {
                Text("Other apps").font(.flatHeading).foregroundStyle(Color.flatInk)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 8) {
            if !hub.isEnabled {
                Circle().fill(Color.flatInk3).frame(width: 7, height: 7)
                Text("Off").font(.flatMeta).foregroundStyle(Color.flatInk2)
            } else if let error = hub.listenerError {
                Circle().fill(Color.flatWarn).frame(width: 7, height: 7)
                Text(error).font(.flatMeta).foregroundStyle(Color.flatWarn)
            } else if hub.clients.isEmpty {
                Circle().fill(Color.flatInk3).frame(width: 7, height: 7)
                Text("No assistant connected. Set one up below; it opens Duvet when it needs it.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Circle().fill(Color.flatGood).frame(width: 7, height: 7)
                Text("Connected: " + hub.connectedNames.joined(separator: ", ")
                     + (hub.activity.map { " · \($0)…" } ?? ""))
                    .font(.flatMeta).foregroundStyle(Color.flatInk)
            }
        }
    }

    private func connectDesktop() {
        installing = true
        installMessage = nil
        Task {
            do {
                try await ClaudeDesktopExtension.install()
                installMessage = "In Claude, choose Install. Then start a chat and ask it about your recordings."
            } catch {
                installMessage = error.localizedDescription
            }
            installing = false
        }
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
                Text(hub.activity ?? hub.connectedNames.first ?? "Assistant")
                    .lineLimit(1)
                    .frame(maxWidth: 220)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.flatInk)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.flatFill, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("\(hub.connectedNames.joined(separator: ", ")) connected. Click for Assistants settings.")
        .accessibilityLabel("Assistant connected: \(hub.connectedNames.joined(separator: ", "))")
    }
}
