import SwiftUI

/// Something to tell the person: what happened, in a few words, and what it
/// means for them or what to do.
struct Notice: Equatable, Identifiable {
    enum Kind { case problem, info }

    let id = UUID()
    var title: String
    var detail: String?
    var kind: Kind = .problem
    /// A button on the notice, such as Undo.
    var actionTitle: String? = nil
    var action: (@MainActor () -> Void)? = nil

    static func == (lhs: Notice, rhs: Notice) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.detail == rhs.detail
    }
}

/// The notices, floating over the bottom of the window so nothing moves when
/// one appears. Information fades away by itself; problems stay until closed.
struct NoticeStack: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if model.permission == .denied {
                NoticeCard(
                    tint: .flatRecord,
                    title: "Duvet can't hear your microphone",
                    detail: "Allow it in System Settings, under Privacy & Security ▸ Microphone.",
                    actionTitle: "Open System Settings",
                    action: { model.openPrivacySettings() }
                )
            }
            if model.showsVoiceIsolationHint {
                NoticeCard(
                    tint: .flatWarn,
                    title: "Voice Isolation is on",
                    detail: "It changes how your voice sounds, and that can't be undone later. Choose Standard instead and let Duvet do the cleaning.",
                    actionTitle: "Change Mic Mode…",
                    action: { model.showMicModePicker() },
                    closeHelp: "Don't show this again",
                    onClose: { model.dismissVoiceIsolationHint() }
                )
            }
            if let notice = model.notice {
                NoticeCard(
                    tint: notice.kind == .info ? .flatInk3 : .flatWarn,
                    title: notice.title,
                    detail: notice.detail,
                    actionTitle: notice.actionTitle,
                    action: notice.action.map { act in { model.notice = nil; act() } },
                    closeHelp: "Close",
                    onClose: { model.notice = nil },
                    hidesAfter: notice.kind == .info ? 12 : nil
                )
                .id(notice.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 16)
        .padding(.bottom, 60)
        .animation(.easeOut(duration: 0.2), value: model.notice)
    }
}

struct NoticeCard: View {
    let tint: Color
    let title: String
    var detail: String?
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    var closeHelp = "Close"
    var onClose: (@MainActor () -> Void)?
    /// Seconds before it closes by itself, paused while the pointer is over it.
    var hidesAfter: Double?

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusDot(color: tint)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.flatLabel)
                    .foregroundStyle(Color.flatInk)
                if let detail {
                    Text(detail)
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                }
                if let actionTitle, let action {
                    Button(actionTitle) { action() }
                        .buttonStyle(.flat)
                        .controlSize(.small)
                        .padding(.top, 5)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onClose {
                Button(closeHelp, systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.flatQuiet)
                    .help(closeHelp)
            }
        }
        .padding(12)
        .background(Color.flatWindow, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.flatLine))
        .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        .onHover { hovering = $0 }
        .task(id: hovering) {
            guard let hidesAfter, !hovering, let onClose else { return }
            try? await Task.sleep(for: .seconds(hidesAfter))
            guard !Task.isCancelled else { return }
            onClose()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
    }
}
