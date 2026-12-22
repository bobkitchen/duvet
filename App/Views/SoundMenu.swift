import SwiftUI
import DuvetCore

/// The name of the sound a take uses, and everything to do with named
/// sounds: using one, saving the settings as one, and giving them to other
/// takes.
struct SoundMenu: View {
    @Environment(RecorderModel.self) private var model
    let take: Take
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case save, otherTakes, manage
        var id: String { rawValue }
    }

    var body: some View {
        let options = model.options(for: take)
        let current = model.sounds.sound(matching: options)
        let name = current?.name ?? "\(model.sounds.closest(to: options).name), adjusted"
        Menu {
            Picker("Sound", selection: Binding(
                get: { current?.id },
                set: { id in
                    if let sound = model.sounds.all.first(where: { $0.id == id }) { model.useSound(sound, for: take) }
                }
            )) {
                ForEach(model.sounds.all) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Save as a Sound…") { sheet = .save }
                .disabled(current != nil)
            if current == nil, !model.sounds.sounds.isEmpty {
                Menu("Replace") {
                    ForEach(model.sounds.sounds) { sound in
                        Button(sound.name) { model.sounds.save(options, as: sound.name) }
                    }
                }
            }
            Button("Use on Other Recordings…") { sheet = .otherTakes }
                .disabled(model.takes.count < 2)
            Divider()
            Button("Manage Sounds…") { sheet = .manage }
        } label: {
            HStack(spacing: 5) {
                Text(name).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.flat)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 180, alignment: .trailing)
        .help("Use a saved sound, or save these settings to use again")
        .accessibilityLabel("Sound: \(name)")
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .save: SaveSoundSheet(options: options)
            case .otherTakes: OtherTakesSheet(take: take, options: options)
            case .manage: ManageSoundsSheet()
            }
        }
    }
}

/// Names the settings, and offers them to new takes.
private struct SaveSoundSheet: View {
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let options: CleanOptions
    @State private var name = ""
    @State private var startsNewTakes = true

    var body: some View {
        let problem = model.sounds.problem(with: name)
        SoundSheet(title: "Save This Sound", detail: "Every setting under Sound is saved, to use on any recording.") {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if let text = problem?.saving { Text(text).font(.flatMeta).foregroundStyle(Color.flatInk2) }
            Toggle("Start new recordings with it", isOn: $startsNewTakes)
                .toggleStyle(.checkbox)
        } buttons: {
            Button("Cancel") { dismiss() }
                .buttonStyle(.flat)
                .keyboardShortcut(.cancelAction)
            Button(problem == .taken ? "Replace" : "Save", action: save)
                .buttonStyle(.flatProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(problem == .empty || problem == .reserved)
        }
        .onAppear { name = model.sounds.suggestedName }
    }

    private func save() {
        guard model.sounds.save(options, as: name, startsNewTakes: startsNewTakes) != nil else { return }
        dismiss()
    }
}

/// Picks the takes to give the settings to.
private struct OtherTakesSheet: View {
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let take: Take
    let options: CleanOptions
    @State private var chosen: Set<UUID> = []

    private var others: [Take] { model.takes.filter { $0.id != take.id } }

    var body: some View {
        let all = Set(others.map(\.id))
        SoundSheet(
            title: "Use This Sound on Other Recordings",
            detail: "They get the sound settings of \u{201C}\(take.name)\u{201D}. Their edits stay."
        ) {
            Toggle("All recordings", isOn: Binding(get: { chosen == all }, set: { chosen = $0 ? all : [] }))
                .toggleStyle(.checkbox)
                .font(.flatLabel)
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(others) { other in
                        let same = model.options(for: other) == options
                        Toggle(isOn: Binding(
                            get: { chosen.contains(other.id) },
                            set: { if $0 { chosen.insert(other.id) } else { chosen.remove(other.id) } }
                        )) {
                            HStack {
                                Text(other.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(same ? "Has it already" : other.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.flatMeta).foregroundStyle(Color.flatInk2)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: others.count < 9)
        } buttons: {
            Button("Cancel") { dismiss() }
                .buttonStyle(.flat)
                .keyboardShortcut(.cancelAction)
            Button(chosen.count > 1 ? "Use on \(chosen.count) Recordings" : "Use on Recording") {
                model.useOptions(options, for: chosen)
                dismiss()
            }
            .buttonStyle(.flatProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(chosen.isEmpty)
        }
    }
}

/// Which sound new takes start with, and renaming and deleting saved ones.
private struct ManageSoundsSheet: View {
    @Environment(RecorderModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: NamedSound?

    var body: some View {
        SoundSheet(title: "Sounds", detail: "New recordings start with the one that\u{2019}s ticked. Recordings you already have don\u{2019}t change.") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.sounds.all) { sound in
                    HStack(spacing: 10) {
                        let isStarting = model.sounds.starting.id == sound.id
                        Button { model.sounds.setStarting(sound.id) } label: {
                            Image(systemName: isStarting ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isStarting ? Color.flatInk : Color.flatInk3)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Start new recordings with \u{201C}\(sound.name)\u{201D}")
                        .accessibilityLabel("Start new recordings with \(sound.name)")
                        .accessibilityAddTraits(isStarting ? [.isSelected] : [])
                        if sound.id == SoundLibrary.standard.id {
                            Text(sound.name).font(.flatLabel)
                            Spacer(minLength: 0)
                            Text("Comes with Duvet").font(.flatMeta).foregroundStyle(Color.flatInk2)
                        } else {
                            SoundNameField(sound: sound)
                            Button { deleting = sound } label: { Image(systemName: "trash").imageScale(.small) }
                                .buttonStyle(.flatQuiet)
                                .help("Delete \u{201C}\(sound.name)\u{201D}")
                                .accessibilityLabel("Delete \(sound.name)")
                        }
                    }
                    .frame(minHeight: 24)
                }
            }
        } buttons: {
            Button("Done") { dismiss() }
                .buttonStyle(.flatProminent)
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog(
            "Delete \u{201C}\(deleting?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { sound in
            Button("Delete", role: .destructive) { model.sounds.remove(sound.id) }
        } message: { _ in
            Text("Recordings that use it keep sounding the same.")
        }
    }
}

/// Renames as it's typed, once the name can be used.
private struct SoundNameField: View {
    @Environment(RecorderModel.self) private var model
    let sound: NamedSound
    @State private var name: String

    init(sound: NamedSound) {
        self.sound = sound
        _name = State(initialValue: sound.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { model.sounds.rename(sound.id, to: name) }
            if let text = model.sounds.problem(with: name, renaming: sound.id)?.renaming {
                Text(text).font(.flatMeta).foregroundStyle(Color.flatRecord)
            }
        }
    }
}

/// How the three sheets are laid out.
private struct SoundSheet<Content: View, Buttons: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.flatTitle)
                Text(detail).font(.flatMeta).foregroundStyle(Color.flatInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack(spacing: 8) {
                Spacer()
                buttons
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .foregroundStyle(Color.flatInk)
        .padding(20)
        .frame(width: 380)
        .background(Color.flatWindow)
        .tint(.flatInk)
    }
}

private extension SoundLibrary.NameProblem {
    var saving: String? {
        switch self {
        case .empty: nil
        case .reserved: "Standard comes with Duvet. Choose another name."
        case .taken: "You have a sound with this name. Saving replaces it."
        }
    }

    var renaming: String {
        switch self {
        case .empty: "A sound needs a name."
        case .reserved: "Standard comes with Duvet. Choose another name."
        case .taken: "Another sound has this name."
        }
    }
}
