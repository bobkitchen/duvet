import AppKit
import SwiftUI

/// Connect an Assistant: how to let Claude (or another MCP client) see and
/// control Voiceover, and who is connected now.
struct AssistantWindow: View {
    static let id = "assistant"

    @Environment(AssistantHub.self) private var hub
    @State private var copied: String?

    private var relay: String { AssistantHub.relayURL.path }
    private var claudeCode: String { "claude mcp add --scope user voiceover -- \"\(relay)\"" }
    private var desktopJSON: String {
        """
        "voiceover": {
          "command": "\(relay)"
        }
        """
    }

    var body: some View {
        @Bindable var hub = hub
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect an Assistant").font(.flatTitle).foregroundStyle(Color.flatInk)
                    Text("Let Claude, or any app that speaks MCP, see what Voiceover is doing, look at and listen to your takes, and use the same controls you do: cleaning, trim, sounds, playback and export.")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("Allow", isOn: $hub.isEnabled)
                    .toggleStyle(.flatSwitch)
                    .labelsHidden()
                    .help(hub.isEnabled ? "Assistants can connect" : "Assistants can't connect")
            }
            .padding(20)

            Hairline()

            section("Connected") {
                if !hub.isEnabled {
                    Text("Off. Turn it on to let assistants connect.").font(.flatMeta).foregroundStyle(Color.flatInk2)
                } else if let error = hub.listenerError {
                    Text(error).font(.flatMeta).foregroundStyle(Color.flatWarn)
                } else if hub.clients.isEmpty {
                    Text("No assistant is connected. Set one up below; it starts Voiceover itself when it needs it.")
                        .font(.flatMeta).foregroundStyle(Color.flatInk2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(hub.clients) { client in
                            HStack(spacing: 8) {
                                Circle().fill(Color.flatGood).frame(width: 7, height: 7)
                                Text(client.name).font(.flatLabel).foregroundStyle(Color.flatInk)
                            }
                        }
                        if let activity = hub.activity {
                            Text(activity + "…").font(.flatMeta).foregroundStyle(Color.flatInk2)
                        }
                    }
                }
            }

            Hairline()

            section("Claude Code") {
                Text("Run this once in Terminal. Then ask Claude to, say, “clean my latest take and check how it sounds”.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
                snippet(claudeCode, id: "code")
            }

            Hairline()

            section("Claude Desktop") {
                Text("In Claude, open Settings › Developer › Edit Config and add this inside \"mcpServers\", then restart Claude.")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
                snippet(desktopJSON, id: "desktop")
            }

            Hairline()

            section("Other apps") {
                Text("Any MCP client can run Voiceover's connector as a local (stdio) server:")
                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                snippet(relay, id: "path")
            }
        }
        .frame(width: 520)
        .background(Color.flatWindow)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.flatHeading).foregroundStyle(Color.flatInk)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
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

/// In the toolbar while an assistant is connected: who, and what it's doing.
struct AssistantChip: View {
    @Environment(AssistantHub.self) private var hub
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: AssistantWindow.id)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.flatGood).frame(width: 7, height: 7)
                Text(hub.activity ?? hub.clients.first?.name ?? "Assistant")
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
        .help("\(hub.clients.map(\.name).joined(separator: ", ")) connected. Click for details.")
        .accessibilityLabel("Assistant connected: \(hub.clients.map(\.name).joined(separator: ", "))")
    }
}
