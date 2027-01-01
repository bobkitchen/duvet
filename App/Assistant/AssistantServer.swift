import Foundation
import MCP

/// Builds the MCP server one connection talks to: its tools, its live
/// resources and the instructions an assistant reads first.
enum AssistantServer {
    static let instructions = """
    Duvet is a Mac app that records and cleans voice recordings (voiceovers, voice \
    messages, narration). Whatever you do appears in its window as you do it, and the person \
    may be using it at the same time.

    When to use it:
    - Only when the person asks for something specifically about Duvet or a recording in it. Don't \
    use it for anything else, to check whether it's there, or because a request mentions sound, \
    voice or audio in general.
    - Never open the app, with these tools or any other way. If a tool says Duvet isn't open, tell \
    the person and wait for them to open it.

    Ideas:
    - The tools' names and arguments call a recording a "take". The app and the person don't: \
    always say "recording" to them.
    - A recording's file is never changed: cleaning writes a separate cleaned copy, and a trim \
    only applies to that copy and exports. One made in the app starts with about \
    3 seconds of room tone (silence the app learns the noise from).
    - Styles: natural = filters only, fast, the voice stays exactly as recorded; clean (what the app uses) = an AI \
    model splits the sound into voice, room echo and background noise, set by three levels \
    (voice_db, echo_db, noise_db from -60 = off to 0 = untouched; echo and noise default to \
    -24; play with what "removed" to hear only what they take out).
    - Loudness targets: broadcast -23 LUFS, standard -16 (podcasts, the default), loud -14.
    - The app shows four sound sliders: Noise and echo (echo_db and noise_db together), Bass (bass), \
    Treble (tone) and Even out volume (evenness). Loudness is automatic, and the voice otherwise keeps \
    the tone it was recorded with: boom and harshness can be changed, but are off. Leave those alone unless there's a \
    reason: what you set yourself is shown to the person as set by hand.
    - One-off sounds (a cough, a click, a door) can be found and marked for removal. The person does \
    the same with the Tidy Up button, which also lists ums, retakes, long pauses and mouth clicks.

    A good way to work:
    1. get_state, then list_takes (or get_take for one recording).
    2. Inspect before changing anything: measure for numbers, view_audio for a spectrogram \
    and waveform you can see, listen for the sound itself when your client accepts audio.
    3. set_cleaning, then clean (it waits until done and reports the result).
    4. Check the cleaned copy the same way (version "cleaned") and adjust if needed.
    5. export when the person is happy.
    Use watch to follow what the person does in the app in real time, and look_at_app to see \
    the window. Don't record, rename or export unless asked. Recordings are named in quotes in \
    replies; refer to them by name or id. Times are in seconds.
    """

    static func make(tools: AssistantTools, connectionID: UUID) async -> Server {
        let server = Server(
            info: Implementation(
                name: "duvet", version: Bundle.main.shortVersion, title: "Duvet",
                description: "Record, clean, trim and export voice recordings in Duvet"),
            instructions: instructions,
            capabilities: [
                .tools(listChanged: true),
                .resources(subscribe: true, listChanged: true),
            ],
            // Runs on initialize and on every stateless request: names the
            // connection after its client straight away.
            admissionCheck: { [weak hub = tools.hub] context in
                let name = context.clientInfo?.name
                await MainActor.run { hub?.identify(connectionID, as: name) }
            })
        await tools.register(on: server, connectionID: connectionID)
        return server
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
