import SwiftUI
import DuvetCore

/// After a take read from a script: which lines were skipped or changed.
struct ScriptCheckSection: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.checkingScript.contains(take.id) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Comparing the recording with the script…")
                }
                .font(.flatMeta)
                .foregroundStyle(Color.flatInk2)
            } else if let check = take.scriptCheck {
                if check.issues.isEmpty {
                    Label(check.lineCount == 1 ? "The line was read" : "All \(check.lineCount) lines were read", systemImage: "checkmark.circle.fill")
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatGood)
                } else {
                    Text(summary(check))
                        .font(.flatMeta)
                        .foregroundStyle(Color.flatInk2)
                    ForEach(Array(check.issues.enumerated()), id: \.offset) { _, issue in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: issue.kind == .skipped ? "arrow.uturn.right" : "pencil")
                                .foregroundStyle(Color.flatWarn)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(issue.text)
                                    .font(.flatLabel)
                                    .foregroundStyle(Color.flatInk)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(detail(issue))
                                    .font(.flatMeta)
                                    .foregroundStyle(Color.flatInk2)
                            }
                        }
                    }
                }
            }
        }
    }

    private func summary(_ check: ScriptCheck.Result) -> String {
        let skipped = check.issues.filter { $0.kind == .skipped }.count
        let changed = check.issues.count - skipped
        var parts: [String] = []
        if skipped > 0 { parts.append(skipped == 1 ? "1 line skipped" : "\(skipped) lines skipped") }
        if changed > 0 { parts.append(changed == 1 ? "1 line changed" : "\(changed) lines changed") }
        return parts.joined(separator: ", ") + " of \(check.lineCount)"
    }

    private func detail(_ issue: ScriptCheck.Issue) -> String {
        switch issue.kind {
        case .skipped: return "Line \(issue.line + 1): not heard"
        case .changed:
            let words = issue.missing.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
            return "Line \(issue.line + 1): missed \(words)\(issue.missing.count > 4 ? "…" : "")"
        }
    }
}
