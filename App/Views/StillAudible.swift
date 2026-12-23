import SwiftUI
import DuvetCore

/// Says when a sound Tidy Up removed can still be heard. Nothing otherwise.
struct StillAudible: View {
    @Environment(RecorderModel.self) private var model
    let take: Take

    var body: some View {
        if !model.stillAudible(in: take).isEmpty { warning }
    }

    private var warning: some View {
        let heard = model.stillAudible(in: take)
        let names = heard.map { "the \($0.title.lowercased()) at \(TrimSection.format($0.startSeconds - take.hiddenLeadSeconds))" }
        let list = ListFormatter.localizedString(byJoining: names)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.flatWarn)
            Text("\(list.prefix(1).uppercased() + list.dropFirst()) \(heard.count == 1 ? "is" : "are") over your words and still audible. Recording it again may be best.")
                .foregroundStyle(Color.flatInk)
        }
        .font(.flatMeta)
        .fixedSize(horizontal: false, vertical: true)
    }
}
