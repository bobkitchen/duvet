# Build plan

Based on the [research report](research/voiceover-research.md). Goal: one Mac app that records and cleans donor voice messages to Adobe Podcast standard, without changing what you said.

## Principles

1. **Fix boom with filters, not AI.** Boom is a tone problem. EQ fixes it and can't change a word.
2. **Faithful by default.** Natural and Clean filter the voice. Studio, which rebuilds it, is opt-in.
3. **48 kHz end to end.** No stage drops to 16 kHz.
4. **Never lose a take.** The raw recording is always kept and every setting can be undone.
5. **One click for most messages.** New takes start with the sound you choose: Standard, or one you saved.
6. **Permissive parts only.** MIT/Apache/BSD code and weights. No GPL, no non-commercial weights.

## Milestones

### M0 — Listening test (before any app code)
Settle the three open questions on real recordings.
- Collect about 12 of your own raw donor messages.
- Render each through: Adobe Podcast, the filter chain alone, filters + DeepFilterNet 3, Sidon, and Apple's `AUSoundIsolation`.
- Run a blind A/B in a small local web page or script, with loudness matched.
- Output: which engine becomes the default, plus starting values for the boom EQ in your room.
- Kit: [`tools/listening-test`](../tools/listening-test/README.md). Install, then run one command to render every version and build the blind page.

### M1 — Recorder
*Status: done. Built and tested on a Mac (Xcode 27.3, Swift 6); `--self-test` records a take end to end.*
- SwiftUI app (macOS 26 deployment target), AVAudioEngine input at 48 kHz, 32-bit float WAV, voice processing off.
- Input picker, level meter with a target zone, and a clipping warning.
- 3-second room-tone prompt before each take.
- Takes list: play, rename, delete, reveal in Finder.
- Mic-mode check: if macOS Voice Isolation is on, show a hint with a button that opens the system picker.

### M2 — Natural chain (filters only)
*Status: built. `NaturalChain` in `DuvetCore`, a Clean button per take in the app, and `duvet-clean` for trying it on any WAV. Starting values are the plan's defaults until M0 sets them for your room.*

Offline render, in order:
1. High-pass at 80 Hz, steep
2. De-plosive: dynamic cut below ~150 Hz
3. De-boom: finds where the voice stands out between 90 and 280 Hz and cuts there (up to 10 dB), plus a dynamic band in the same place
4. Gentle compression, 2:1–3:1
5. Split-band de-ess, 5–9 kHz
6. Optional presence lift near 2.5 kHz
7. Loudness to −16 LUFS (BS.1770-4, measured in `DuvetCore`), true-peak limit at −1 dBTP. If a very quiet or very peaky take would need more than 30 dB of gain or 6 dB of limiting, it stays quieter and the app says so.
8. Export 48 kHz WAV and AAC/M4A

Tested with fixture signals: measured loudness and peak must land on target. Loudness readings match ffmpeg's EBU R128 meter.

### M3 — Noise removal
*Status: built. DeepFilterNet 3 (Core ML, INT8) runs after the high-pass, on the whole take including the room tone. Its STFT, features and filtering are in `DuvetCore/DeepFilterNet.swift`, checked against the reference libdf; output matches PyTorch to within −48 dB. Default reduction 24 dB (levels: off, 12, 24, full). The room tone's level before and after is in the render report and the cleaned copy's `.json` sidecar, but not shown in the app yet.*

- DeepFilterNet 3 through Core ML, inserted after the high-pass.
- Strength = attenuation limit plus a wet/dry blend.
- Room tone used to check how much noise is left.

### M4 — Controls and comparison
- Clean button; Before/After toggle at matched loudness.
- Panel: Style, Strength (Light / Medium / Strong), Reduce boom (Off–High), Reduce noise (Off–High), Tame "s" (on/off), Loudness (Standard −16 / Loud −14).
- Settings remembered per Mac. Simple waveform view.

*Status: built. A Cleaning Settings popover above the takes list holds every control; Style has only Natural until M5. The settings map onto the chain in `DuvetCore/CleanOptions.swift`, are saved in UserDefaults, and are written next to each cleaned copy as `<name> (Natural).json`, so a take cleaned with different settings shows a Clean Again button. Compare opens its own window (so it never blocks quitting) with Before and After waveforms, a shared playhead, click to seek, ±5 s skip and B/A keys. Both sides play in sync and the louder one is turned down to match, so the switch compares cleaning rather than level.*

*Showing that a setting took effect: the control that was changed fills green from the left while the sound is worked out, shows a white tick when it's really ready, then goes back (`ApplyProgress`, `App/Views/ApplyFill.swift`). The bottom left says what the setting did, from the chain's own measurements (`SoundChange`). Recordings cleaned by a version with an older `NaturalChain.version` are cleaned again when opened: raise it whenever the same settings would sound different.*

### M5 — Studio style and word check
- Sidon through Core ML, blended against the denoised signal (not the raw take, to avoid a hollow sound).
- Word check: transcribe before and after on-device with Apple SpeechAnalyzer, then highlight words that differ. On automatically for Studio.

*Status: built. Studio runs Sidon v0.1 (the 8-bit Core ML conversion `aufklarer/Sidon-CoreML`, pinned to one commit) after noise removal and before the filters. `DuvetCore/Sidon.swift` reproduces the reference front end (16 kHz resampling and the SeamlessM4T features, checked against `transformers` and `torchaudio`), runs the model in 10-second windows stitched at the quietest point, and blends the result with the denoised voice in the spectrum (Light 50 %, Medium 70 %, Strong 85 % of the restored voice). The vocoder's phase doesn't follow the input, so a plain mix would sound doubled. The model (≈430 MB) is downloaded the first time Studio is chosen, checked against SHA-256 sums, and compiled for the Mac in Application Support. A take keeps one cleaned copy, named after its style. After a Studio clean the app transcribes the take and the cleaned copy with SpeechAnalyzer, saves the differences in the copy's `.json`, flags the take, and lists each difference in Compare with a button to listen there. The check can also be run by hand on any cleaned take.*

### M6 — Clean style (RE-USE)
- Convert NVIDIA RE-USE to Core ML/MLX at 48 kHz (the existing Mac port is 16 kHz only).
- Listening test against Natural. Becomes the default if it wins.
- Ship the OpenMDW-1.1 licence text with the weights.

*Status: built, listening test pending. No Metal toolchain or MLX conversion was needed: `App/Audio/ReuseEngine.swift` runs the original 48 kHz weights (`nvidia/NVIDIA-NemotronLabs-RE-USE`, one pinned commit, 38.6 MB, downloaded the first time Clean is chosen and checked against SHA-256) on the GPU. The encoder and decoders are MPSGraph in 32-bit float; the 30 bidirectional Mamba blocks use half-precision matrix multiplies with three small Metal kernels (causal conv, selective scan with a 32-bit state, layer norm), scaled down by 64 so the half-precision values can't overflow. `DuvetCore/ReUse.swift` reproduces NVIDIA's STFT (1920/240), its silence gate and its 5-second windows with 50 % Hann overlap. Against the PyTorch reference the output differs by about −60 dB (−72 dB away from the first frame, whose phase is undefined after reflect padding). Clean is Natural with RE-USE in place of DeepFilterNet; Reduce noise sets how much of the original is kept underneath (Low 12 dB, Medium 24 dB, High none). It runs at about 0.6× real time on an M5, so a 10-second take takes about 6 seconds. Measured on the two test takes: the same loudness and noise floor as Natural, and the same words, but RE-USE keeps more of the 12–24 kHz air that DeepFilterNet removes. Natural stays the default until the listening test. The licence is bundled as `RE-USE-LICENSE.txt` and linked from Cleaning Settings.*

### Cleaning panel (between M6 and M7)
*Status: built. The cleaning settings left the popover for a panel beside the takes (a macOS inspector, hidden and shown from the toolbar). It always shows the selected take; the newest take is selected after recording. Each style and control says in plain words what it does, with the audio detail in its tooltip, and every option stays visible. Settings are per take: a cleaned take shows what made it, changes wait until Clean Again (or Undo Changes), and a take not yet cleaned starts from the last settings used. One button at the bottom of the panel does the next thing: Clean Take, Clean Again, or Play Cleaned and Compare. Product context for design work is in `PRODUCT.md`.*

*Look: the window shares WhoNext's flat style (its build 127, "without the glass"): warm off-white or charcoal surfaces, hairlines, neutral filled buttons, segmented switches with a white thumb, grey selection, ink instead of blue, and red only for recording. Takes are listed like WhoNext's Meetings rows, with each take's waveform drawn to its real length; the Cleaning panel is laid out like WhoNext's detail column. Tokens and controls are in `App/Views/Flat.swift`; the approved mock-up is `docs/mockups/whonext-style.html`.*

*Output device: the headphones half of the Play button (a toolbar icon while the editor is hidden) chooses where takes and the Compare window play (speakers, headphones, AirPods), so a pro mic can record while you listen elsewhere. The choice is saved; while it's disconnected, playback uses the system default and the button shows a warning sign. There is no live monitoring while recording.*

### Next: from a recorder to a finished tool (M7–M11)
Agreed December 2026, after comparing Duvet with Hush, Hush Pro, Adobe Podcast, Voice Memos, Descript and Auphonic. The aim: send a message or a file an editor can use straight from the app, bring in recordings made elsewhere, and match Hush Pro's cleaning while keeping Duvet's own strengths (recording with room tone, matched-loudness Compare, the word check). Each milestone is its own PR. M7 and M8 can be built in either order. M9 comes before M10, because M10 removes sounds using M9's split. The Release milestone (now M12) comes last.

Ground rules that hold for all of them:
- Raw takes are never modified. A trim, a removed sound or a fader setting is stored with the take and applied when the cleaned copy or an export is made.
- Signal maths, file formats and tests live in `DuvetCore`, which stays Foundation-only. Apple frameworks (SoundAnalysis, SpeechAnalyzer, AVFoundation export) stay in the app.
- Permissive licences only. No MP3 encoder (LAME is LGPL) and no SAM Audio (Meta's SAM License) unless that's decided separately.
- New settings get defaults, so sidecars and the takes index written by earlier versions still load.

### M7 — Share and export
*Status: built. Share button and drag-out on every take; Export… (⌘E) with To Send and For an Editor, which decide the format and loudness; anything can be changed under Options. FLAC is 24-bit only (macOS's encoder); AIFF is written as plain AIFF in `DuvetCore`, since macOS's own writer makes AIFF-C. Cleaned M4As are now 256 kbps. `--export-test` exports the newest take in every format.*
*Done when a cleaned take can be sent from the app in one click, and an editor can be given a WAV with metadata, the raw take, an unmastered clean, or (after M9) stems.*
- **Share:** a Share button on each take and in the panel (Mail, Messages, AirDrop, Notes), using `ShareLink`. It sends the M4A by default.
- **Drag out:** drag a take from the list into Mail, Finder or an editing program. The cleaned copy goes if there is one, otherwise the raw take. Holding Option drags the WAV instead of the M4A.
- **Export…** (⌘E) opens a sheet with two presets, and options for each. It remembers the last choices.
  - **To send:** M4A (AAC, 256 kbps, 48 kHz). This is the file the app already writes.
  - **For an editor:** WAV, 48 kHz, 24-bit, mono, with a Broadcast WAV (`bext`) chunk: take name, description, "Duvet" as originator, recording date and time, and the cleaning settings in the coding history. A matching `.json` goes beside it.
  - **Custom:** choose the format (WAV, AIFF, FLAC, Apple Lossless (ALAC), or M4A), the bit depth (16, 24, or 32-bit float), and which files to include (cleaned, original, unmastered clean, and stems once M9 lands).
- **Unmastered clean:** noise, boom and hiss removed, but with no compression, de-esser or loudness step, so the editor sets dynamics and level. This needs one option in `NaturalChain` to stop before dynamics.
- **Loudness:** add a third target, Broadcast −23 LUFS (EBU R128), next to Standard −16 and Loud −14. The existing peak limiting is kept.
- **File names:** `<take name> – Cleaned (Natural).wav`, `<take name> – Original.wav`, and so on. Names stay unique within a folder.
- **Entitlement:** add `com.apple.security.files.user-selected.read-write` so Export… can write to a folder the person chooses. FLAC and ALAC use the Mac's own encoders, which are present on macOS 26 (checked December 2026).
- **Tests:** `bext` chunk layout and round-trip; 24-bit and 32-float WAV and AIFF writing; every format opens in AVFoundation at the right length and rate; unmastered and mastered renders differ only after the dynamics stage.
- **Not in M7:** exporting many takes at once (left for later, with batch cleaning).

### M8 — Bring in files and trim
*Done when a file recorded elsewhere can be dropped in and cleaned like a take, and any take can be trimmed without touching its recording.*
- **Drop in:** drag audio or video files onto the window, or use File › Import… (⌘I). Accepted: WAV, AIFF, CAF, FLAC, ALAC, M4A/AAC, MP3 (decoding is fine; only encoding is ruled out) and the audio of MOV and MP4. Several files at once become several takes.
- **Conversion:** each file is converted to 48 kHz 32-bit float WAV in the takes folder. Stereo is folded to mono, choosing the louder channel when one side is silent. The original file is never changed or moved. The new take is named after the file and marked "Imported".
- **Room tone for imported files:** there's no recorded room tone, so the app finds the quietest half-second or longer stretch and uses it as the noise profile and fill. If it can't find one, cleaning still works and the panel says so.
- **Trim:** handles at both ends of the take's waveform in the list, plus "Trim silence" which sets them automatically (start just before the first word, end just after the last, with 0.3 s of handle). The trim is saved in the takes index and applied to the cleaned copy, exports, Compare and the word check. Undo Trim clears it.
- **Room tone and trimming:** the room tone at the start is still used for cleaning even when it's trimmed off the exported file.
- **Tests:** conversion of each format to the right rate, length and channel; quiet-stretch finder on known files; trimmed exports have exactly the trimmed length; the index stays readable by M6 builds.


**Status: built.** Drop files on the window, click Import in the Takes header, or File › Import… (⌘I). MP3, FLAC (to 96 kHz), AIFF, CAF, WAV, M4A and video sound were checked inside the sandboxed app; stereo with one silent side keeps its full level. Trim lives at the top of the cleaning panel (a waveform with two handles, Trim Silence, Whole Take) rather than in the list; the list dims the trimmed-off part and says "Trimmed". A changed trim shows as "Trim changed" until the take is cleaned again, and Undo Changes restores it. An import's quietest stretch is copied in front of the voice as room tone; with none, the panel says so. Hidden `--import-test` imports "Import Test/in", trims, cleans and exports each file.

### M9 — Voice, echo and noise (Hush Pro parity)
*Done when the Clean style offers separate Voice, Echo and Noise faders with live preview, and can export the three as stems.*
- **Split:** for the Clean style, run both DeepFilterNet (removes noise, keeps most echo) and RE-USE (removes noise and echo) on the take. Compare the original, the DeepFilterNet output and the RE-USE output in one shared STFT to get, for every time and frequency, how much is voice, echo and noise:
  - voice = what RE-USE keeps;
  - echo = what DeepFilterNet keeps beyond that;
  - noise = the rest.
  The three masks are smoothed so the result doesn't warble, and always add up to 1, so the parts sum back to the original exactly.
- **Faders:** Voice, Room echo and Background noise in dB, from −∞ to 0, with Mute, Solo and Link (linked by default, like Hush Mix). Plain labels in the panel, with the audio detail in tooltips. They replace "Background noise" in the Clean style. Natural keeps its single control, and Studio is unchanged.
- **Live preview:** the models run once per take (a few seconds, as now). The masks are kept, so moving a fader only reapplies them to the original and reruns the filters, which is near-instant. While a take plays, the change is heard within about a quarter of a second, with a short crossfade.
- **Stems:** Original, Voice, Echo and Noise as four sample-aligned 48 kHz 24-bit WAVs. They join Export… "For an editor" as an option.
- **Saved per take:** fader values go into `CleanOptions`, and therefore into the cleaned copy's `.json`, with defaults for older files.
- **Tests:** the three parts sum back to the original within −90 dB; stems are sample-aligned; fader changes render in under 0.5 s for a 60-second take on an M5; masks stay within 0–1.
- **Listening test:** with Hush's 21-day trial on the same takes (Bob listens; the app can't).

**Status: built, listening test pending.** The Clean style's panel has a Mix section: Voice, Room echo and Background noise faders (0 dB down to Off at −60), each with M and S, and "Link echo and noise" on by default. Link keeps echo and noise moving together (the voice fader stays separate, since the loudness step evens out the overall level anyway). Defaults are Voice 0 dB and echo and noise at −24 dB, the old Medium; Clean copies made before the faders get faders matching their old noise setting. Preview plays the take cleaned with the faders, and each move crossfades in at the same place. Shared STFT is DeepFilterNet's (960/480, Vorbis window); masks are averaged over ±2 frames and ±2 bins. Measured in the sandboxed app on a 60 s take: parts sum back to the original 139 dB below peak; stems are sample-aligned; the first clean takes about 83 s because RE-USE itself runs at about 0.7× real time (DeepFilterNet now runs beside it, not after it); a fader move re-renders in 0.42–0.50 s, identical to a full clean (the re-mix is 0.03 s, the rest is the filters and loudness). Stems are an Include option under For an Editor and Custom: four 48 kHz 24-bit Broadcast WAVs, "Stem 1 Original" to "Stem 4 Noise", the original being the trimmed voice without room tone. True-peak oversampling now runs on all cores, with identical results. Hidden `--split-test` times it all on "Split Test/in.wav".

### M10 — One-off sounds
*Done when barks, horns, coughs, knocks and the like are found, shown, and removed or reduced, and the app says plainly when one couldn't be removed cleanly.*
- **Find:** Apple's built-in sound classifier (SoundAnalysis, `SNClassifierIdentifier.version1`, 303 classes, on-device, no download) runs over each take after recording or import. A curated list of classes counts as one-off sounds: dog bark and the like, car, air and train horns, sirens, cough, sneeze, hiccup, knock, door slam, doorbell, ringtone and phone, keyboard typing, dishes, glass clink, birds, a baby crying, laughter and wind on the mic. The classifier only places a sound roughly, so a transient detector refines where each one starts and stops.
- **Show:** markers on the take's waveform, and a "Sounds" section in the panel listing each one ("Dog bark · 0:04") with Play and a Remove/Keep switch. Noises are set to Remove by default; breathing and laughter to Keep.
- **Remove:**
  - between words (no voice in the M9 split): replace the stretch with room tone, matched in level and crossfaded, so there's neither a gap nor dead silence;
  - over words: keep only M9's Voice part for that stretch and turn the rest down hard, focused on the frequencies the sound occupies.
- **Breaths between phrases:** turned down 14 dB during cleaning, after noise removal (`Breaths`, December 2026). They're found by their sound, not by the classifier, which heard 3 of about 100 in a nine-minute recording. Anything that could be part of a word is left. On unless an assistant turns it off (`soften_breaths`).
- **Mouth clicks:** a small click filter (short, sharp, high-frequency spikes) with an on/off switch. The classifier doesn't find lip smacks.
- **Re-check:** run the classifier on the cleaned copy. If a removed sound is still detected, the take is flagged ("The dog bark at 0:04 is over your words and is still audible. A retake may be best."), like the word check.
- **Saved:** detected sounds and the Keep/Remove choices are saved with the take; removals are applied to the cleaned copy and exports only.
- **Tests:** mix real sounds into a known take at set times; check that each is found within 50 ms, how far it's reduced, and that the word check finds no changed words.
- **Limit, stated in the app's help:** a loud sound right on top of a word can be reduced, not erased.
- **Status: built, listening test pending.** On a 16 s mix of a real take with a dog bark and a knock in pauses and a car horn and a phone ring over words (`--sounds-test`): all four found in 0.2 s; three placed within 10–47 ms, the horn over words 136 ms early. In pauses the sounds become room tone, 25–31 dB down; over words the horn and the ring are 18 dB quieter (measured on the raw mix). The re-check hears none of them afterwards, and the word check finds no changed words, in both Natural and Clean. Mouth clicks: a high-frequency click filter with its own switch.

### M11 — Voice-driven teleprompter
*Done when a script scrolls along as it's read, and the app flags lines that were skipped.*
- **Script:** paste or type a script in a Script panel.
- **Follow the voice:** while recording, SpeechAnalyzer transcribes the microphone on the Mac, and the script highlights the current line and scrolls to keep it in view. Matching tolerates ad-libs, repeated phrases and restarts: it only moves forward within a window of upcoming words, never jumps back on its own, and has arrow keys to nudge it.
- **Clean display:** large type, adjustable size, and the current line kept at eye level, so the speaker can look near the microphone.
- **Script check:** after recording, compare the transcript with the script and flag skipped or changed lines, using the same list style as the word check.
- **On-device model:** if the speech model isn't installed, the app asks to download it the first time a script is used.
- **Tests:** alignment on recorded readings with ad-libs, restarts and skipped lines (this logic lives in `DuvetCore` and is tested there).

**Status (built):** a Script window (Window menu, toolbar button, ⇧⌘T) with Write and Read modes. Write takes the script, names typed or imported from a CSV ("Name", "First Name" or "Full Name" column, or the first column), and a take name template. Read shows large text, size adjustable, with the current line a third of the way down. While a take records and the window is open, `LiveTranscriber` feeds the microphone tap into SpeechAnalyzer (volatile and final results), and `ScriptFollower` (DuvetCore) moves forward only: the next word alone, two agreeing words for a short skip, three for a line or more, within 40 words, and names match any heard word. Numbers ("40"/"forty") and contractions ("couldn't"/"could not") match. ↑/↓ or a click on a line moves it. A take read for someone is named from the template and the list moves on; after recording, `ScriptCheck` compares the take's transcript with the script and the Cleaning panel lists skipped and changed lines. The speech model downloads, with a status line, the first time Read mode opens with a script, rather than asking first. Checked with `--script-test`: the take played into live transcription at twice real time reaches the end, and a line that was never read is flagged as skipped. Not yet tried reading aloud live.

### M12 — Release
- Developer ID signing and notarisation, GitHub Releases, Sparkle updates, Homebrew cask.
- An app icon.
- Third-party licence notices in the app's About box: DeepFilterNet, Sidon, RE-USE.
- Weights either bundled or downloaded on first run (decide on app size).

**Status (built):** `scripts/release.sh` archives with the version and a build number (the commit count), exports with Developer ID, notarises and staples the app and the DMG, makes the Sparkle appcast (signed with an EdDSA key kept in the login keychain; the existing appcast is downloaded first so older versions stay listed), updates `Casks/duvet.rb` and creates a draft GitHub release with the DMG and `appcast.xml`. The feed URL is the latest release's `appcast.xml`, so publishing a release is what makes the update live. Sparkle 2 runs from the sandbox through its installer launcher service and the `-spks`/`-spki` mach-lookup exceptions; it's off in builds without the public key (every Xcode build), so development copies never offer updates. The icon is an ink microphone on a paper tile with the red record dot (`Icon/` has the SVG source and the 1024 px master). About Duvet lists DeepFilterNet, Sidon, RE-USE and Sparkle with their full licence texts. Weights: DeepFilterNet stays bundled (2.2 MB); Sidon (≈430 MB) and RE-USE (39 MB) stay downloaded on first use, which keeps the DMG at about 4 MB. Checked: `release.sh build` gives a Developer ID-signed app and DMG that pass `codesign --verify --deep --strict` and are refused by Gatekeeper only for not being notarised. Not yet run: `setup` and `release`, which need the notary sign-in.

### Few controls
What a person sees is four sliders, Tidy Up, Original/Result and Export (with loudness in it). Everything else is automatic:
- The sliders (January 2027) are Noise and echo, Bass, Treble, and Even out volume. Their names have to say what they do by themselves, so there are no descriptions under them. Before, there were two, Background noise and Voice; once the tone stages were off by default, there was no way to ask for them. Bass and Treble are as recorded in the middle; Even out volume starts at Off. Bass takes up to 10 dB off where the voice's lows stand out most, or adds up to 4 dB around 160 Hz. Treble takes up to 5 dB off 3–6 kHz and softens "s" sounds, or lifts 2–8 kHz by about 3 dB. Even out volume at Strong brought the spread between words from 7.9 to 5.3 dB and from 9.7 to 5.8 dB on two recordings.
- Boom: until January 2027, cut by as much as the recording booms. Off by default now (see the next point).
- The voice's own tone: kept by default since January 2027. DaVinci Resolve's Voice Isolation (DeepFilterNet 2) was run on two recordings and compared with Duvet at matched loudness. Resolve changed the voice's tone by about 0.3 dB. Duvet's boom cut, compression, de-esser and harshness cut together took 5–7 dB of body (100–250 Hz against 500 Hz–2 kHz) out. With them off, Duvet is within 0.3 dB of Resolve at −20 LUFS or quieter, and within 1 dB at −16, where the limiter makes the difference. They can still be turned on by an assistant, and the sliders can bring them back. Settings saved before this start again in the middle.
- Room echo goes with Noise and echo.
- Loudness: brief spikes are taken off by up to 12 dB first, so a few of them don't keep a recording under podcast level. A voice that's peaky throughout still stays quieter rather than squashed.
- Top bar: Teleprompter, with its name, sits beside the recorder; only Claude and Show/Hide Editor stay on the right.
- One-off sounds and mouth clicks are in the Tidy Up list. Nothing is removed until asked.
- Always the better quality; the quick one plays until it's ready.
- Saved sounds, Advanced, listening to Noise and the Tidy Up strength are gone. New recordings start with the sliders as last set.
- Claude can still set the finer values. The Sound panel then says what was set by hand, with a button back to automatic.

## Decided

| Question | Decision |
|---|---|
| App name | Duvet |
| Minimum macOS | macOS 26 (Tahoe), Apple Silicon. SpeechAnalyzer is available for the word check. |
| Apple Developer account | Available. Sign with Developer ID and notarise from the first public build. |
| Export formats | M4A to send; Broadcast WAV (48 kHz, 24-bit) for editors; AIFF, FLAC and ALAC as options. No MP3 encoding (LGPL encoders). |
| One-off sounds | Apple's built-in sound classifier plus room-tone fill and the voice/echo/noise split. No new model. |
| Model delivery | DeepFilterNet (2 MB) is bundled. The Studio model (≈430 MB) is downloaded on first use from a pinned Hugging Face commit and checked by SHA-256. |

## Still open

| Question | Options | Lean |
|---|---|---|
| Mac App Store | Possible with MIT | Later, optional |
| SAM Audio for sounds over words | A throwaway Python test after M10; would need an exception to the permissive-only rule (Meta's SAM License) and a full port | Test later |
| Batch cleaning and export | Many takes at once | Later |

## Out of scope for now

- Video editing (M8 takes only the audio from a video), multitrack editing, podcast publishing
- Windows/Linux
- Cloud processing
