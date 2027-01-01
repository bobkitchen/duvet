import AppKit
import Foundation
import MCP
import DuvetCore

/// The tools and resources assistants use. Every handler runs on the main
/// actor and goes through `RecorderModel`, like the window's own controls.
@MainActor
final class AssistantTools {
    unowned let hub: AssistantHub
    let model: RecorderModel

    init(hub: AssistantHub, model: RecorderModel) {
        self.hub = hub
        self.model = model
    }

    enum ToolError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): text }
        }
    }

    // MARK: Registration

    nonisolated func register(on server: Server, connectionID: UUID) async {
        func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: Value] = [:],
                  required: [String] = [], _ hints: [Tool.Annotations.Hint] = []) -> Tool {
            Tool(name: name, description: description,
                 inputSchema: ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) })],
                 title: title, annotations: Tool.Annotations(hints))
        }
        let take: Value = ["type": "string", "description": "The recording's id or name. Default: the selected recording, else the newest."]
        let version: Value = ["type": "string", "enum": ["original", "cleaned"], "description": "The original as recorded, or its cleaned copy. Default: cleaned if there is one."]
        let span: [String: Value] = [
            "start": ["type": "number", "description": "Seconds from the start of the recording. Default 0."],
            "end": ["type": "number", "description": "Seconds from the start of the recording. Default: the end."],
        ]

        // Reading

        await server.addTool(tool("get_state", "App state",
            "What the app is doing right now: recording or not, input level, selected recording, playback, jobs running, models installed, any message shown, and the change counter for watch.",
            [:], [.readOnly]), arguments: NoArguments.self) { [self] _, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(state())
        }

        await server.addTool(tool("list_takes", "List recordings",
            "Every recording, newest first, with its length, whether it is cleaned and how, its trim, and what is running on it.",
            [:], [.readOnly]), arguments: NoArguments.self) { [self] _, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(takeList())
        }

        await server.addTool(tool("get_take", "Recording details",
            "Everything about one recording: files, the cleaning settings now set and the ones its cleaned copy was made with, the cleaning report (loudness, peak, noise before and after), trim, room tone, one-off sounds, word and script checks.",
            ["take": take], [.readOnly]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(takeDetail(args.take))
        }

        await server.addTool(tool("watch", "Watch for changes",
            "Waits until something changes in the app, then says what changed: a recording starting or stopping, a new recording, settings, trim, cleaning starting or finishing, playback, selection, messages. Pass the version from your last get_state or watch to get only newer changes. Returns at once if there already are some.",
            ["since": ["type": "integer", "description": "The version you last saw."],
             "timeout": ["type": "number", "description": "Seconds to wait, up to 120. Default 30."]],
            [.readOnly]), arguments: WatchArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(watch(since: args.since, timeout: args.timeout))
        }

        // Seeing and hearing

        await server.addTool(tool("look_at_app", "Look at the app",
            "A picture of Duvet's main window as the person sees it now.",
            [:], [.readOnly]), arguments: NoArguments.self) { [self] _, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await lookAtApp()
        }

        await server.addTool(tool("view_audio", "View the audio",
            "Pictures of a recording you can read: a waveform with a time axis and a spectrogram (frequency against time, louder is brighter) that shows noise, hum, echo tails, clicks and breaths. Use start and end to zoom in.",
            ["take": take, "version": version].merging(span) { $1 }.merging(
                ["kind": ["type": "string", "enum": ["both", "waveform", "spectrogram"], "description": "Default both."]]) { $1 },
            [.readOnly]), arguments: ViewArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await viewAudio(args)
        }

        await server.addTool(tool("listen", "Listen",
            "The sound of a recording or part of it as an audio clip (AAC, at most 60 seconds), for clients that accept audio. Also gives the file path.",
            ["take": take, "version": version].merging(span) { $1 }, [.readOnly]),
            arguments: SpanArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await listen(args)
        }

        await server.addTool(tool("measure", "Measure",
            "Exact numbers for a recording or part of it: integrated loudness (LUFS), true peak, RMS, the noise floor (the quietest 10% of 50 ms blocks), how much is speech, and clipped samples.",
            ["take": take, "version": version].merging(span) { $1 }, [.readOnly]),
            arguments: SpanArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(measure(args))
        }

        // Changing

        await server.addTool(tool("select_take", "Select a recording",
            "Shows a recording in the window, so the person sees what you're working on.",
            ["take": take], required: ["take"], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(select(args.take))
        }

        await server.addTool(tool("set_cleaning", "Set cleaning",
            "Changes how a recording sounds. Only the values you pass change. The app itself shows four sliders, Noise and echo (noise_db and echo_db together), Bass (bass), Treble (tone) and Even out volume (evenness), and works the rest out; anything else you set is listed there as set by hand, with a button back to automatic. The cleaned copy updates itself, and playback follows; call clean to wait until it's done.",
            ["take": take,
             "style": ["type": "string", "enum": ["natural", "clean"], "description": "clean is what the app uses: it also takes out room echo, but needs a minute or two per minute of audio the first time, and a model the person downloads. natural is quicker."],
             "strength": ["type": "string", "enum": ["off", "light", "medium", "strong"], "description": "Even out volume in steps; evenness sets it exactly. off is usual."],
             "evenness": ["type": "number", "minimum": 0, "maximum": 1, "description": "The Even out volume slider: how far loud and quiet words are brought together (compression), from 0 off (the usual) to 1 strong."],
             "bass": ["type": "number", "minimum": -1, "maximum": 1, "description": "The Bass slider: -1 takes 10 dB off where this voice's lows stand out most, 0 as it was recorded (the usual), 1 adds 4 dB of low warmth."],
             "reduce_boom": ["type": "string", "enum": ["automatic", "off", "low", "medium", "high"], "description": "Low rumble and proximity boom. off is usual: a cut takes the body of the voice with it. For a room that booms badly, automatic cuts as much as levels it. Separate from the Bass slider, and adds to it."],
             "reduce_noise": ["type": "string", "enum": ["off", "low", "medium", "high"], "description": "Background noise in steps; noise_db sets it exactly."],
             "tame_esses": ["type": "boolean", "description": "Turns softening of sharp s sounds off, or on at a medium amount."],
             "esses": ["type": "number", "minimum": 0, "maximum": 1, "description": "How much to soften sharp s sounds: 0 off (the usual), 0.5 medium, 1 most (up to 12 dB off the s band)."],
             "remove_clicks": ["type": "boolean", "description": "Soften mouth clicks."],
             "soften_breaths": ["type": "boolean", "description": "Turns down breaths between phrases; words are left alone. On is usual."],
             "tone": ["type": "number", "minimum": -1, "maximum": 1, "description": "The Treble slider: -1 least (softer), 0 as it was recorded (the usual), 1 most (clearer). The s sounds move with it unless esses was set."],
             "soften_tone": ["type": "boolean", "description": "Softens a voice that measures harsher than usual (3-6 kHz), only as far as it needs, whatever tone is. Off is usual."],
             "loudness": ["type": "string", "enum": ["broadcast", "standard", "loud"], "description": "-23, -16 or -14 LUFS."],
             "voice_db": ["type": "number", "description": "Style clean only: the voice's level, -60 (off) to 0. The app has no slider for it; leave it at 0."],
             "echo_db": ["type": "number", "description": "Style clean only: the level room echo is left at, -60 (all removed) to 0 (untouched)."],
             "noise_db": ["type": "number", "description": "The level background noise is left at, -60 (all removed) to 0 (untouched)."]],
            [.idempotent]), arguments: CleaningArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(setCleaning(args))
        }

        await server.addTool(tool("revert_cleaning", "Reset sound settings",
            "Puts a recording's sound settings back to how they start. Its cuts stay.",
            ["take": take], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(revertCleaning(args.take))
        }

        await server.addTool(tool("clean", "Clean",
            "Waits until the recording's cleaned copy matches its settings and edits, in its full quality (a few seconds for natural, a minute or more the first time for clean), and returns the report. The app does this by itself; call it to be sure before you listen or export. The original is never changed.",
            ["take": take], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await clean(args.take, context: context)
        }

        await server.addTool(tool("set_trim", "Set trim",
            "Sets the part of the recording that's kept, in seconds. The recording isn't cut: the trim applies to the cleaned copy and exports. Pass clear to keep the whole recording.",
            ["take": take,
             "start": ["type": "number"], "end": ["type": "number"],
             "clear": ["type": "boolean"]], [.idempotent]), arguments: TrimArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(setTrim(args))
        }

        await server.addTool(tool("trim_silence", "Trim silence",
            "Sets the trim to cut the quiet before the first word and after the last, keeping a moment either side.",
            ["take": take], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(trimSilence(args.take))
        }

        await server.addTool(tool("find_sounds", "Find one-off sounds",
            "Looks for one-off sounds in the recording (coughs, clicks, knocks, doors…) and lists them with times and how sure it is. Marking one for removal is a separate step.",
            ["take": take], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(findSounds(args.take))
        }

        await server.addTool(tool("set_sound_removal", "Remove or keep a sound",
            "Marks one-off sounds found by find_sounds to be removed (or kept) when the recording is next cleaned.",
            ["take": take,
             "sounds": ["type": "array", "items": ["type": "integer"], "description": "Numbers of the sounds, as listed by get_take or find_sounds. Omit for all."],
             "remove": ["type": "boolean"]], required: ["remove"], [.idempotent]),
            arguments: SoundArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(setSoundRemoval(args))
        }

        await server.addTool(tool("check_words", "Check the words",
            "Transcribes the original and the cleaned copy and lists words that differ, to catch a word the cleaning changed or lost.",
            ["take": take], [.idempotent]), arguments: TakeArgument.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(checkWords(args.take))
        }

        await server.addTool(tool("play", "Play",
            "Plays a recording on the Mac's speakers or headphones: the original, the cleaned result, or only the noise and room sound being taken out. Playing something else stops what was playing.",
            ["take": take,
             "what": ["type": "string", "enum": ["original", "edited", "cleaned", "removed"], "description": "Default: the recording as it stands now, with its edits taken out: the cleaned copy if it is up to date, else the edited recording."]]),
            arguments: PlayArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(play(args))
        }

        await server.addTool(tool("stop", "Stop playback", "Stops anything playing.", [:], [.idempotent]),
                             arguments: NoArguments.self) { [self] _, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(stopPlayback())
        }

        await server.addTool(tool("record", "Start or stop recording",
            "Starts a recording (3 seconds of room tone first, so the person should stay quiet) or stops the one being made. Only when the person asks.",
            ["action": ["type": "string", "enum": ["start", "stop"]]], required: ["action"]),
            arguments: RecordArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(record(args.action, by: connectionID))
        }

        await server.addTool(tool("rename_take", "Rename a recording", "Renames a recording and its files.",
            ["take": take, "name": ["type": "string"]], required: ["name"], [.idempotent]),
            arguments: RenameArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(rename(args))
        }

        await server.addTool(tool("export", "Export",
            "Writes the recording's export files into Music/Duvet/Exports, as the Export window would, and returns their paths. Presets: send (an M4A to send someone), editor (a WAV at broadcast loudness, -23 LUFS, for an editor to mix). format changes the file type.",
            ["take": take,
             "preset": ["type": "string", "enum": ["send", "editor"]],
             "format": ["type": "string", "enum": .array(ExportFormat.allCases.map { Value.string($0.rawValue) })]]),
            arguments: ExportArguments.self) { [self] args, context in
            await hub.identify(connectionID, as: context.clientInfo?.name)
            return try await json(export(args))
        }

        await registerResources(on: server)
    }

    nonisolated private func registerResources(on server: Server) async {
        // Every connection hears about changes to state, takes and each
        // take, so subscribing just says yes.
        await server.setHandler(for: SubscribeToResource.self) { _, _ in .init() }
        await server.setHandler(for: UnsubscribeFromResource.self) { _, _ in .init() }
        await server.addResource(Resource(
            name: "state", uri: "duvet://state", title: "Duvet state",
            description: "What the app is doing now. Updates live.", mimeType: "application/json")) { [self] _ in
            [.text(try await jsonText(state()), uri: "duvet://state", mimeType: "application/json")]
        }
        await server.addResource(Resource(
            name: "takes", uri: "duvet://takes", title: "Recordings",
            description: "Every recording. Updates live.", mimeType: "application/json")) { [self] _ in
            [.text(try await jsonText(takeList()), uri: "duvet://takes", mimeType: "application/json")]
        }
        _ = try? await server.addResourceTemplate(Resource.Template(
            uriTemplate: "duvet://takes/{id}", name: "take", title: "A recording",
            description: "One recording in detail. Updates live.", mimeType: "application/json")) { [self] uri, variables, _ in
            [.text(try await jsonText(takeDetail(variables["id"])), uri: uri, mimeType: "application/json")]
        }
    }

    // MARK: Arguments

    struct NoArguments: Decodable, Sendable {}
    struct TakeArgument: Decodable, Sendable { var take: String? }
    struct WatchArguments: Decodable, Sendable { var since: Int?; var timeout: Double? }
    struct SpanArguments: Decodable, Sendable {
        var take: String?; var version: String?; var start: Double?; var end: Double?
    }
    struct ViewArguments: Decodable, Sendable {
        var take: String?; var version: String?; var start: Double?; var end: Double?; var kind: String?
    }
    struct CleaningArguments: Decodable, Sendable {
        var take: String?
        var style: CleanOptions.Style?
        var strength: CleanOptions.Strength?
        var evenness: Double?
        var bass: Double?
        var reduce_boom: CleanOptions.BoomCut?
        var reduce_noise: CleanOptions.Amount?
        var tame_esses: Bool?
        var esses: Double?
        var remove_clicks: Bool?
        var soften_breaths: Bool?
        var soften_tone: Bool?
        var tone: Double?
        var loudness: CleanOptions.Loudness?
        var voice_db: Double?
        var echo_db: Double?
        var noise_db: Double?
    }
    struct TrimArguments: Decodable, Sendable { var take: String?; var start: Double?; var end: Double?; var clear: Bool? }
    struct SoundArguments: Decodable, Sendable { var take: String?; var sounds: [Int]?; var remove: Bool }
    struct PlayArguments: Decodable, Sendable { var take: String?; var what: String? }
    struct RecordArguments: Decodable, Sendable { var action: String }
    struct RenameArguments: Decodable, Sendable { var take: String?; var name: String }
    struct ExportArguments: Decodable, Sendable { var take: String?; var preset: ExportSettings.Preset?; var format: ExportFormat? }

    // MARK: Results

    private func json(_ value: some Encodable) throws -> CallTool.Result {
        let text = try jsonText(value)
        return CallTool.Result(content: [.text(text)])
    }

    private func jsonText(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    // MARK: Finding a take

    func resolve(_ reference: String?) throws -> Take {
        let takes = model.takes
        guard !takes.isEmpty else { throw ToolError.message("There are no recordings yet.") }
        guard let reference = reference?.trimmingCharacters(in: .whitespaces), !reference.isEmpty,
              !["selected", "current"].contains(reference.lowercased()) else {
            return model.selectedTake ?? takes.max { $0.createdAt < $1.createdAt }!
        }
        if ["latest", "newest", "last"].contains(reference.lowercased()) {
            return takes.max { $0.createdAt < $1.createdAt }!
        }
        if let id = UUID(uuidString: reference), let take = takes.first(where: { $0.id == id }) { return take }
        if let take = takes.first(where: { $0.name.caseInsensitiveCompare(reference) == .orderedSame }) { return take }
        let partial = takes.filter { $0.name.localizedCaseInsensitiveContains(reference) }
        if partial.count == 1 { return partial[0] }
        throw ToolError.message(partial.isEmpty
            ? "No recording is called “\(reference)”. Recordings: \(takes.map { "“\($0.name)”" }.joined(separator: ", "))."
            : "More than one recording matches “\(reference)”: \(partial.map { "“\($0.name)”" }.joined(separator: ", ")).")
    }

    /// The latest copy of a take, after a change.
    private func fresh(_ take: Take) -> Take {
        model.takes.first { $0.id == take.id } ?? take
    }

    private func sourceURL(_ take: Take, version: String?) throws -> (url: URL, version: String) {
        let cleaned = model.isCleaned(take)
        switch version?.lowercased() {
        case "original": return (model.url(for: take), "original")
        case "cleaned":
            guard cleaned else { throw ToolError.message("“\(take.name)” isn't cleaned yet. Call clean first, or use version original.") }
            return (model.cleanedURL(for: take), "cleaned")
        default:
            return cleaned ? (model.cleanedURL(for: take), "cleaned") : (model.url(for: take), "original")
        }
    }

    // MARK: State

    static func phaseText(_ phase: RecorderModel.Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .roomTone(let left): "counting down, \(left) s left (recording room tone, which the app hides)"
        case .recording: "recording"
        }
    }

    static func playbackText(_ model: RecorderModel) -> String? {
        guard let id = model.player.playingID else { return nil }
        if let take = model.takes.first(where: { $0.id == id }) { return "“\(take.name)” (original)" }
        if let take = model.takes.first(where: { $0.editedPlaybackID == id }) { return "“\(take.name)” (edited)" }
        if let take = model.takes.first(where: { $0.cleanedPlaybackID == id }) { return "“\(take.name)” (cleaned)" }
        if let take = model.takes.first(where: { $0.removedPlaybackID == id }) { return "what's taken out of “\(take.name)”" }
        return "a sound"
    }

    static func busyText(_ model: RecorderModel) -> [String] {
        func names(_ ids: Set<UUID>, _ verb: String) -> [String] {
            model.takes.filter { ids.contains($0.id) }.map { "\(verb) “\($0.name)”" }
        }
        var jobs = names(model.cleaning, "cleaning") + names(model.checkingWords, "checking the words of")
            + names(model.checkingSounds, "finding sounds in") + names(model.trimming, "trimming")
            + names(model.checkingScript, "checking the script of")
        if model.importingCount > 0 { jobs.append("importing \(model.importingCount) file(s)") }
        return jobs.sorted()
    }

    struct State: Encodable {
        var version: Int
        var recorder: String
        var elapsedSeconds: Double?
        var inputLevel: Level?
        var checkingLevel: Bool
        var microphone: String?
        var output: String?
        var selectedTake: TakeRef?
        var playing: String?
        var busy: [String]
        var message: String?
        var models: [String: String]
        var takes: Int
        var assistantsConnected: [String]

        struct Level: Encodable {
            var rmsDB: Double
            var peakDB: Double
            var clipping: Bool
            var zone: String
        }
    }

    struct TakeRef: Encodable { var id: UUID; var name: String }

    func state() -> State {
        let metering = model.isTakeInProgress || model.isCheckingLevel
        return State(
            version: hub.version,
            recorder: Self.phaseText(model.phase),
            elapsedSeconds: model.isTakeInProgress ? model.elapsed.rounded(to: 2) : nil,
            inputLevel: metering ? State.Level(
                rmsDB: Double(model.meter.rmsDB).rounded(to: 1), peakDB: Double(model.meter.heldPeakDB).rounded(to: 1),
                clipping: model.meter.isClipping, zone: "\(model.meter.zone)") : nil,
            checkingLevel: model.isCheckingLevel,
            microphone: model.devices.first { $0.uid == model.selectedDeviceUID }?.name ?? "system default",
            output: model.activeOutputDevice?.name ?? "system default",
            selectedTake: model.selectedTake.map { TakeRef(id: $0.id, name: $0.name) },
            playing: Self.playbackText(model),
            busy: Self.busyText(model),
            message: model.errorMessage,
            models: [
                "clean": Self.modelText(model.cleanModel.state),
            ],
            takes: model.takes.count,
            assistantsConnected: hub.connectedNames
        )
    }

    private static func modelText(_ state: DownloadedModel.State) -> String {
        switch state {
        case .notInstalled: "not installed (downloads the first time the style is used)"
        case .downloading(let fraction): "downloading, \(Int(fraction * 100))%"
        case .installing: "installing"
        case .ready: "ready"
        case .failed(let message): "failed: \(message)"
        }
    }

    // MARK: Takes

    struct TakeSummary: Encodable {
        var id: UUID
        var name: String
        var created: Date
        var seconds: Double?
        var imported: Bool
        var selected: Bool
        var cleaned: String?
        var settingsChangedSinceCleaning: Bool
        var trim: Span?
        var soundsMarkedForRemoval: Int
        var busy: [String]
    }

    struct Span: Encodable { var start: Double; var end: Double }

    func takeList() -> [TakeSummary] {
        let busy = Self.busyText(model)
        return model.takes.sorted { $0.createdAt > $1.createdAt }.map { take in
            TakeSummary(
                id: take.id, name: take.name, created: take.createdAt, seconds: take.duration?.rounded(to: 3),
                imported: take.isImported, selected: take.id == model.selectedTakeID,
                cleaned: model.isCleaned(take) ? model.appliedOptions(for: take).summary : nil,
                settingsChangedSinceCleaning: model.isCleaned(take) && model.cleanedWithOtherSettings(take),
                trim: take.trim.map { Span(start: $0.startSeconds.rounded(to: 3), end: $0.endSeconds.rounded(to: 3)) },
                soundsMarkedForRemoval: take.soundsToRemove.count,
                busy: busy.filter { $0.hasSuffix("“\(take.name)”") }
            )
        }
    }

    struct TakeDetail: Encodable {
        var id: UUID
        var name: String
        var created: Date
        var seconds: Double?
        var importedFrom: String?
        var roomToneSeconds: Double?
        var files: [String: String]
        var settings: Settings
        var cleanedWith: Settings?
        var changesSinceCleaning: String?
        var report: Report?
        var trim: Span?
        var sounds: [Sound]?
        var wordCheck: String?
        var scriptCheck: String?
        var busy: [String]
    }

    struct Settings: Encodable {
        var summary: String
        var style: String
        var strength: String
        var evenness: Double
        var bass: Double
        var reduceBoom: String
        var reduceNoise: String
        var tameEsses: Bool
        var esses: Double
        var removeClicks: Bool
        var softenBreaths: Bool
        var softenTone: Bool
        var tone: Double
        var loudness: String
        var targetLUFS: Double
        var faders: Faders?

        struct Faders: Encodable {
            var voiceDB: Double
            var echoDB: Double
            var noiseDB: Double
        }

        init(_ o: CleanOptions) {
            summary = o.summary
            style = o.style.rawValue
            strength = o.strength.rawValue
            evenness = o.evenness
            bass = o.bass
            reduceBoom = o.reduceBoom.rawValue
            reduceNoise = o.reduceNoise.rawValue
            tameEsses = o.tameEsses
            esses = o.esses
            removeClicks = o.removeClicks
            softenBreaths = o.softenBreaths
            softenTone = o.softenTone
            tone = o.tone
            loudness = o.loudness.rawValue
            targetLUFS = o.loudness.lufs
            faders = o.style == .clean ? Faders(
                voiceDB: o.mix.voice.levelDB, echoDB: o.mix.echo.levelDB, noiseDB: o.mix.noise.levelDB) : nil
        }
    }

    struct Report: Encodable {
        var inputLUFS: Double?
        var outputLUFS: Double?
        var outputTruePeakDB: Double?
        var gainDB: Double
        var limitedDB: Double
        var denoised: Bool
        var roomToneBeforeDB: Double?
        var roomToneAfterDB: Double?
    }

    struct Sound: Encodable {
        var number: Int
        var kind: String
        var start: Double
        var end: Double
        var confidence: Double
        var remove: Bool
        var outcome: String?
    }

    func takeDetail(_ reference: String?) throws -> TakeDetail {
        let take = try resolve(reference)
        let cleaned = model.isCleaned(take)
        let info = model.cleanedInfo[take.fileName] ?? nil
        var files = ["original": model.url(for: take).resolvingSymlinksInPath().path]
        if cleaned {
            files["cleanedWAV"] = model.cleanedURL(for: take).resolvingSymlinksInPath().path
            files["cleanedM4A"] = model.cleanedURL(for: take, fileExtension: "m4a").resolvingSymlinksInPath().path
        }
        let report = info.map { r in
            Report(inputLUFS: r.report.inputLUFS.finite?.rounded(to: 1), outputLUFS: r.report.outputLUFS.finite?.rounded(to: 1),
                   outputTruePeakDB: r.report.outputTruePeakDB.finite?.rounded(to: 1), gainDB: r.report.gainDB.rounded(to: 1),
                   limitedDB: r.report.limitedDB.rounded(to: 1), denoised: r.report.denoised,
                   roomToneBeforeDB: r.report.roomToneBeforeDB?.rounded(to: 1), roomToneAfterDB: r.report.roomToneAfterDB?.rounded(to: 1))
        }
        let words = model.wordCheck(for: take).map { result in
            result.differences.isEmpty ? "All \(result.wordCount) words match."
                : "\(result.differences.count) difference(s) in \(result.wordCount) words: "
                + result.differences.prefix(20).map { "\($0)" }.joined(separator: "; ")
        }
        let script = take.scriptCheck.map { "\($0)" }
        return TakeDetail(
            id: take.id, name: take.name, created: take.createdAt, seconds: take.duration?.rounded(to: 3),
            importedFrom: take.importedFrom,
            roomToneSeconds: take.roomTone.map { $0.durationSeconds.rounded(to: 2) },
            files: files,
            settings: Settings(model.options(for: take)),
            cleanedWith: cleaned ? Settings(model.appliedOptions(for: take)) : nil,
            changesSinceCleaning: cleaned && model.cleanedWithOtherSettings(take) ? (model.isWaitingForBest(take) ? "Playing the quick version until its full quality is ready" : "Updating") : nil,
            report: report,
            trim: take.trim.map { Span(start: $0.startSeconds.rounded(to: 3), end: $0.endSeconds.rounded(to: 3)) },
            sounds: take.sounds.map { sounds in
                sounds.enumerated().map { index, sound in
                    Sound(number: index + 1, kind: sound.title, start: sound.startSeconds.rounded(to: 3),
                          end: sound.endSeconds.rounded(to: 3), confidence: sound.confidence.rounded(to: 2),
                          remove: sound.remove, outcome: model.soundOutcome(sound, in: take).map { "\($0)" })
                }
            },
            wordCheck: words,
            scriptCheck: script,
            busy: Self.busyText(model).filter { $0.hasSuffix("“\(take.name)”") }
        )
    }

    // MARK: Watching

    struct WatchResult: Encodable {
        var version: Int
        var changes: [AssistantHub.Event]
        var state: State
    }

    func watch(since: Int?, timeout: Double?) async -> WatchResult {
        let since = since ?? hub.version
        let seconds = min(max(timeout ?? 30, 0), 120)
        if hub.events(after: since).isEmpty {
            await hub.waitForChange(after: since, seconds: seconds)
        }
        return WatchResult(version: hub.version, changes: hub.events(after: since), state: state())
    }

    // MARK: Seeing and hearing

    func lookAtApp() async throws -> CallTool.Result {
        guard let png = await AssistantMedia.mainWindowPNG() else {
            throw ToolError.message("The main window isn't open.")
        }
        return CallTool.Result(content: [.image(png, mimeType: "image/png"), .text("Duvet's main window, now.")])
    }

    func viewAudio(_ args: ViewArguments) async throws -> CallTool.Result {
        let take = try resolve(args.take)
        let source = try sourceURL(take, version: args.version)
        let kind = args.kind ?? "both"
        let trim = source.version == "original" ? take.trim : nil
        let markers = (take.sounds ?? []).map { (start: $0.startSeconds, end: $0.endSeconds, label: $0.title) }
        let images = try await hub.doing("Looking at “\(take.name)”") {
            try await Task.detached(priority: .userInitiated) {
                try AssistantMedia.pictures(url: source.url, start: args.start, end: args.end, kind: kind,
                                            trim: trim, markers: source.version == "original" ? markers : [])
            }.value
        }
        var content: [Tool.Content] = images.pictures.map { .image($0, mimeType: "image/png") }
        content.append(.text("“\(take.name)” (\(source.version)), \(images.start.rounded(to: 2))–\(images.end.rounded(to: 2)) s. "
            + (kind != "spectrogram" ? "Waveform: amplitude against time; grey lines mark the trim, orange bars one-off sounds. " : "")
            + (kind != "waveform" ? "Spectrogram: 0–\(Int(images.topHz / 1000)) kHz from bottom to top, on a log scale, brighter is louder (−100 to −20 dBFS)." : "")))
        return CallTool.Result(content: content)
    }

    func listen(_ args: SpanArguments) async throws -> CallTool.Result {
        let take = try resolve(args.take)
        let source = try sourceURL(take, version: args.version)
        let clip = try await hub.doing("Listening to “\(take.name)”") {
            try await Task.detached(priority: .userInitiated) {
                try AssistantMedia.clip(url: source.url, start: args.start, end: args.end, maxSeconds: 60)
            }.value
        }
        return CallTool.Result(content: [
            .audio(clip.data, mimeType: "audio/mp4"),
            .text("“\(take.name)” (\(source.version)), \(clip.start.rounded(to: 2))–\(clip.end.rounded(to: 2)) s, AAC. Full file: \(source.url.resolvingSymlinksInPath().path)"),
        ])
    }

    func measure(_ args: SpanArguments) async throws -> AssistantMedia.Measurement {
        let take = try resolve(args.take)
        let source = try sourceURL(take, version: args.version)
        var result = try await Task.detached(priority: .userInitiated) {
            try AssistantMedia.measure(url: source.url, start: args.start, end: args.end)
        }.value
        result.take = take.name
        result.version = source.version
        return result
    }

    // MARK: Changing

    struct Done: Encodable {
        var done: String
        var take: TakeDetail?
    }

    func select(_ reference: String?) throws -> Done {
        let take = try resolve(reference)
        model.selectedTakeID = take.id
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
        return Done(done: "Selected “\(take.name)”.", take: nil)
    }

    func setCleaning(_ args: CleaningArguments) throws -> Done {
        let take = try resolve(args.take)
        var o = model.options(for: take)
        if let v = args.style { o.style = v }
        if let v = args.tone { o.setTone(v) }
        if let v = args.strength { o.strength = v }
        if let v = args.evenness { o.evenness = v }
        if let v = args.bass { o.bass = v }
        if let v = args.reduce_boom { o.reduceBoom = v }
        if let v = args.reduce_noise { o.reduceNoise = v }
        if let v = args.tame_esses { o.tameEsses = v }
        if let v = args.esses { o.esses = v }
        if let v = args.remove_clicks { o.removeClicks = v }
        if let v = args.soften_breaths { o.softenBreaths = v }
        if let v = args.soften_tone { o.softenTone = v }
        if let v = args.loudness { o.loudness = v }
        if let v = args.voice_db { o.mix.setLevel(v, for: .voice) }
        if let v = args.noise_db { o.noiseOnlyDB = v }
        if let v = args.echo_db { o.roomEchoDB = v }
        model.setOptions(o, for: take)
        return Done(done: "Settings for “\(take.name)” are now: \(o.summary). The cleaned copy is updating itself; call clean to wait for it.", take: try takeDetail(take.id.uuidString))
    }

    func revertCleaning(_ reference: String?) throws -> Done {
        let take = try resolve(reference)
        model.resetOptions(for: take)
        return Done(done: "Settings for “\(take.name)” are back to \(model.options(for: take).summary).", take: nil)
    }

    func clean(_ reference: String?, context: Server.HandlerContext) async throws -> CallTool.Result {
        let take = try resolve(reference)
        let options = model.options(for: take)
        if let needed = model.model(for: options.style), !needed.isReady {
            throw ToolError.message("The \(options.style.rawValue) style needs its model, which isn't installed (\(Self.modelText(needed.state))). The person can install it from the app; it downloads the first time they clean with that style.")
        }
        model.selectedTakeID = take.id
        model.errorMessage = nil
        let started = Date()
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let seconds = Int(Date().timeIntervalSince(started))
                try? await context.reportProgress(Double(seconds), message: "Cleaning “\(take.name)” as \(options.style.rawValue)… \(seconds) s")
            }
        }
        await hub.doing("Cleaning “\(take.name)”") { await model.clean(take) }
        ticker.cancel()
        if let message = model.errorMessage, !model.isCleaned(take) || model.cleanedWithOtherSettings(take) {
            throw ToolError.message(message)
        }
        let detail = try takeDetail(take.id.uuidString)
        let seconds = Date().timeIntervalSince(started).rounded(to: 1)
        return try json(Done(done: "Cleaned “\(take.name)” as \(options.style.rawValue) in \(seconds) s." + (model.errorMessage.map { " Note: \($0)" } ?? ""), take: detail))
    }

    func setTrim(_ args: TrimArguments) throws -> Done {
        let take = try resolve(args.take)
        guard let duration = take.duration, duration > 0 else { throw ToolError.message("“\(take.name)” has no length yet.") }
        if args.clear == true {
            model.setTrim(nil, for: take)
            return Done(done: "“\(take.name)” keeps the whole recording.", take: nil)
        }
        let rate = CleanRenderer.sampleRate
        let earliest = Double(take.contentStartFrame) / rate
        let start = max(earliest, min(args.start ?? take.trim?.startSeconds ?? earliest, duration))
        let end = max(start + 0.5, min(args.end ?? take.trim?.endSeconds ?? duration, duration))
        guard end <= duration else { throw ToolError.message("The trim must keep at least half a second.") }
        let trim = TakeTrim(startFrame: Int64((start * rate).rounded()), endFrame: Int64((end * rate).rounded()), sampleRate: rate)
        model.setTrim(trim, for: take)
        var note = ""
        if let asked = args.start, asked < earliest { note = " The start can't be before \(earliest.rounded(to: 3)) s: that's the room tone." }
        return Done(done: "“\(take.name)” keeps \(start.rounded(to: 3))–\(end.rounded(to: 3)) s.\(note)", take: nil)
    }

    func trimSilence(_ reference: String?) async throws -> Done {
        let take = try resolve(reference)
        await hub.doing("Trimming “\(take.name)”") { await model.trimSilence(take) }
        let trimmed = fresh(take)
        guard let trim = trimmed.trim else { return Done(done: "No silence to trim in “\(take.name)”.", take: nil) }
        return Done(done: "“\(take.name)” keeps \(trim.startSeconds.rounded(to: 3))–\(trim.endSeconds.rounded(to: 3)) s.", take: nil)
    }

    func findSounds(_ reference: String?) async throws -> Done {
        let take = try resolve(reference)
        await hub.doing("Finding sounds in “\(take.name)”") { await model.findSounds(take) }
        let detail = try takeDetail(take.id.uuidString)
        let count = detail.sounds?.count ?? 0
        return Done(done: count == 0 ? "No one-off sounds found in “\(take.name)”." : "Found \(count) one-off sound(s) in “\(take.name)”.", take: detail)
    }

    func setSoundRemoval(_ args: SoundArguments) throws -> Done {
        let take = try resolve(args.take)
        guard let sounds = take.sounds, !sounds.isEmpty else {
            throw ToolError.message("No one-off sounds are listed for “\(take.name)”. Call find_sounds first.")
        }
        let numbers = args.sounds ?? Array(1...sounds.count)
        for number in numbers {
            guard (1...sounds.count).contains(number) else {
                throw ToolError.message("There's no sound \(number); “\(take.name)” has \(sounds.count).")
            }
        }
        for number in numbers {
            let current = fresh(take)
            guard let sound = current.sounds?[number - 1] else { continue }
            model.setRemove(args.remove, sound: sound, in: current)
        }
        return Done(done: "\(numbers.count) sound(s) in “\(take.name)” are now \(args.remove ? "removed" : "kept").", take: nil)
    }

    func checkWords(_ reference: String?) async throws -> Done {
        let take = try resolve(reference)
        guard model.isCleaned(take) else { throw ToolError.message("“\(take.name)” isn't cleaned yet.") }
        await hub.doing("Checking the words of “\(take.name)”") { await model.checkWords(take) }
        return Done(done: try takeDetail(take.id.uuidString).wordCheck ?? "The word check didn't finish.", take: nil)
    }

    func play(_ args: PlayArguments) throws -> Done {
        let take = try resolve(args.take)
        let current = switch model.currentVersion(of: take) {
        case .cleaned: "cleaned"
        case .edited: "edited"
        case .original: "original"
        case .removed: "removed"
        }
        let what = args.what ?? current
        stopAll()
        model.selectedTakeID = take.id
        switch what {
        case "original":
            model.hears = .original
            model.togglePlayback(take)
        case "edited": model.toggleEditedPlayback(take)
        case "cleaned":
            guard model.isCleaned(take) else { throw ToolError.message("“\(take.name)” isn't cleaned yet.") }
            model.hears = .result
            model.toggleCleanedPlayback(take)
        case "removed":
            guard model.isCleaned(take) else { throw ToolError.message("“\(take.name)” isn't cleaned yet.") }
            model.hears = .removed
            model.toggleCurrentPlayback(take)
        default: throw ToolError.message("Play original, edited, cleaned or removed.")
        }
        if let message = model.errorMessage { throw ToolError.message(message) }
        return Done(done: "Playing “\(take.name)” (\(what)).", take: nil)
    }

    private func stopAll() {
        model.player.stop()
    }

    func stopPlayback() -> Done {
        stopAll()
        return Done(done: "Stopped.", take: nil)
    }

    func record(_ action: String, by connection: UUID? = nil) async throws -> Done {
        switch action {
        case "start":
            guard !model.isTakeInProgress else { throw ToolError.message("A recording is already being made.") }
            guard await hub.confirmRecording(by: connection) else { throw ToolError.message("The person chose not to record.") }
            guard !model.isTakeInProgress else { throw ToolError.message("A recording is already being made.") }
            await model.recordButtonPressed()
            if let message = model.errorMessage, !model.isTakeInProgress { throw ToolError.message(message) }
            return Done(done: "Recording: 3 seconds of room tone first, so stay quiet, then speak. Call record stop when done, or watch to see when the person stops it.", take: nil)
        case "stop":
            guard model.isTakeInProgress else { throw ToolError.message("Nothing is being recorded.") }
            await model.recordButtonPressed()
            let newest = model.takes.max { $0.createdAt < $1.createdAt }
            return Done(done: "Stopped. The recording is “\(newest?.name ?? "saved")”.", take: nil)
        default:
            throw ToolError.message("Use start or stop.")
        }
    }

    func rename(_ args: RenameArguments) throws -> Done {
        let take = try resolve(args.take)
        let name = args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError.message("The name is empty.") }
        model.rename(take, to: name)
        if let message = model.errorMessage { throw ToolError.message(message) }
        return Done(done: "Renamed “\(take.name)” to “\(fresh(take).name)”.", take: nil)
    }

    func export(_ args: ExportArguments) async throws -> Done {
        let take = try resolve(args.take)
        let saved = model.exportSettings
        defer { model.exportSettings = saved }
        // As it plays, whatever the last export was set to.
        model.exportSettings.choices.loudness = nil
        if let preset = args.preset { model.exportSettings.preset = preset }
        if let format = args.format {
            if args.preset == nil { model.exportSettings.preset = format == .m4a ? .send : .editor }
            model.exportSettings.choices.format = format
        }
        let folder = model.store.folder.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = try await hub.doing("Exporting “\(take.name)”") { try await model.export(take, to: folder) }
        return Done(done: "Exported “\(take.name)”:\n" + files.map { $0.path }.joined(separator: "\n"), take: nil)
    }
}

extension Double {
    func rounded(to places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }

    var finite: Double? { isFinite ? self : nil }
}
