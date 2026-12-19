# Build plan

Based on the [research report](research/voiceover-research.md). Goal: one Mac app that records and cleans donor voice messages to Adobe Podcast standard, without changing what you said.

## Principles

1. **Fix boom with filters, not AI.** Boom is a tone problem. EQ fixes it and can't change a word.
2. **Faithful by default.** Natural and Clean filter the voice. Studio, which rebuilds it, is opt-in.
3. **48 kHz end to end.** No stage drops to 16 kHz.
4. **Never lose a take.** The raw recording is always kept and every setting can be undone.
5. **One click for most messages.** The app remembers the last settings.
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
*Status: built. `NaturalChain` in `VoiceoverCore`, a Clean button per take in the app, and `voiceover-clean` for trying it on any WAV. Starting values are the plan's defaults until M0 sets them for your room.*

Offline render, in order:
1. High-pass at 80 Hz, steep
2. De-plosive: dynamic cut below ~150 Hz
3. De-boom: 2–6 dB cut at ~150–250 Hz plus a dynamic low-mid band
4. Gentle compression, 2:1–3:1
5. Split-band de-ess, 5–9 kHz
6. Optional presence lift near 2.5 kHz
7. Loudness to −16 LUFS (BS.1770-4, measured in `VoiceoverCore`), true-peak limit at −1 dBTP. If a very quiet or very peaky take would need more than 30 dB of gain or 6 dB of limiting, it stays quieter and the app says so.
8. Export 48 kHz WAV and AAC/M4A

Tested with fixture signals: measured loudness and peak must land on target. Loudness readings match ffmpeg's EBU R128 meter.

### M3 — Noise removal
*Status: built. DeepFilterNet 3 (Core ML, INT8) runs after the high-pass, on the whole take including the room tone. Its STFT, features and filtering are in `VoiceoverCore/DeepFilterNet.swift`, checked against the reference libdf; output matches PyTorch to within −48 dB. Default reduction 24 dB (levels: off, 12, 24, full). The room tone's level before and after is in the render report and the cleaned copy's `.json` sidecar, but not shown in the app yet.*

- DeepFilterNet 3 through Core ML, inserted after the high-pass.
- Strength = attenuation limit plus a wet/dry blend.
- Room tone used to check how much noise is left.

### M4 — Controls and comparison
- Clean button; Before/After toggle at matched loudness.
- Panel: Style, Strength (Light / Medium / Strong), Reduce boom (Off–High), Reduce noise (Off–High), Tame "s" (on/off), Loudness (Standard −16 / Loud −14).
- Settings remembered per Mac. Simple waveform view.

*Status: built. A Cleaning Settings popover above the takes list holds every control; Style has only Natural until M5. The settings map onto the chain in `VoiceoverCore/CleanOptions.swift`, are saved in UserDefaults, and are written next to each cleaned copy as `<name> (Natural).json`, so a take cleaned with different settings shows a Clean Again button. Compare opens its own window (so it never blocks quitting) with Before and After waveforms, a shared playhead, click to seek, ±5 s skip and B/A keys. Both sides play in sync and the louder one is turned down to match, so the switch compares cleaning rather than level.*

### M5 — Studio style and word check
- Sidon through Core ML, blended against the denoised signal (not the raw take, to avoid a hollow sound).
- Word check: transcribe before and after on-device with Apple SpeechAnalyzer, then highlight words that differ. On automatically for Studio.

*Status: built. Studio runs Sidon v0.1 (the 8-bit Core ML conversion `aufklarer/Sidon-CoreML`, pinned to one commit) after noise removal and before the filters. `VoiceoverCore/Sidon.swift` reproduces the reference front end (16 kHz resampling and the SeamlessM4T features, checked against `transformers` and `torchaudio`), runs the model in 10-second windows stitched at the quietest point, and blends the result with the denoised voice in the spectrum (Light 50 %, Medium 70 %, Strong 85 % of the restored voice). The vocoder's phase doesn't follow the input, so a plain mix would sound doubled. The model (≈430 MB) is downloaded the first time Studio is chosen, checked against SHA-256 sums, and compiled for the Mac in Application Support. A take keeps one cleaned copy, named after its style. After a Studio clean the app transcribes the take and the cleaned copy with SpeechAnalyzer, saves the differences in the copy's `.json`, flags the take, and lists each difference in Compare with a button to listen there. The check can also be run by hand on any cleaned take.*

### M6 — Clean style (RE-USE)
- Convert NVIDIA RE-USE to Core ML/MLX at 48 kHz (the existing Mac port is 16 kHz only).
- Listening test against Natural. Becomes the default if it wins.
- Ship the OpenMDW-1.1 licence text with the weights.

*Status: built, listening test pending. No Metal toolchain or MLX conversion was needed: `App/Audio/ReuseEngine.swift` runs the original 48 kHz weights (`nvidia/NVIDIA-NemotronLabs-RE-USE`, one pinned commit, 38.6 MB, downloaded the first time Clean is chosen and checked against SHA-256) on the GPU. The encoder and decoders are MPSGraph in 32-bit float; the 30 bidirectional Mamba blocks use half-precision matrix multiplies with three small Metal kernels (causal conv, selective scan with a 32-bit state, layer norm), scaled down by 64 so the half-precision values can't overflow. `VoiceoverCore/ReUse.swift` reproduces NVIDIA's STFT (1920/240), its silence gate and its 5-second windows with 50 % Hann overlap. Against the PyTorch reference the output differs by about −60 dB (−72 dB away from the first frame, whose phase is undefined after reflect padding). Clean is Natural with RE-USE in place of DeepFilterNet; Reduce noise sets how much of the original is kept underneath (Low 12 dB, Medium 24 dB, High none). It runs at about 0.6× real time on an M5, so a 10-second take takes about 6 seconds. Measured on the two test takes: the same loudness and noise floor as Natural, and the same words, but RE-USE keeps more of the 12–24 kHz air that DeepFilterNet removes. Natural stays the default until the listening test. The licence is bundled as `RE-USE-LICENSE.txt` and linked from Cleaning Settings.*

### Cleaning panel (between M6 and M7)
*Status: built. The cleaning settings left the popover for a panel beside the takes (a macOS inspector, hidden and shown from the toolbar). It always shows the selected take; the newest take is selected after recording. Each style and control says in plain words what it does, with the audio detail in its tooltip, and every option stays visible. Settings are per take: a cleaned take shows what made it, changes wait until Clean Again (or Undo Changes), and a take not yet cleaned starts from the last settings used. One button at the bottom of the panel does the next thing: Clean Take, Clean Again, or Play Cleaned and Compare. Product context for design work is in `PRODUCT.md`.*

*Look: the window shares WhoNext's flat style (its build 127, "without the glass"): warm off-white or charcoal surfaces, hairlines, neutral filled buttons, segmented switches with a white thumb, grey selection, ink instead of blue, and red only for recording. Takes are listed like WhoNext's Meetings rows, with each take's waveform drawn to its real length; the Cleaning panel is laid out like WhoNext's detail column. Tokens and controls are in `App/Views/Flat.swift`; the approved mock-up is `docs/mockups/whonext-style.html`.*

*Output device: a second toolbar menu, beside the microphone, chooses where takes and the Compare window play (speakers, headphones, AirPods), so a pro mic can record while you listen elsewhere. The choice is saved; while it's disconnected, playback uses the system default and the menu shows the saved name greyed. There is no live monitoring while recording.*

### M7 — Release
- Developer ID signing and notarisation, GitHub Releases, Sparkle updates, Homebrew cask.
- Third-party licence notices in the app's About box.
- Weights either bundled or downloaded on first run (decide on app size).

## Decided

| Question | Decision |
|---|---|
| App name | Voiceover |
| Minimum macOS | macOS 26 (Tahoe), Apple Silicon. SpeechAnalyzer is available for the word check. |
| Apple Developer account | Available. Sign with Developer ID and notarise from the first public build. |
| Model delivery | DeepFilterNet (2 MB) is bundled. The Studio model (≈430 MB) is downloaded on first use from a pinned Hugging Face commit and checked by SHA-256. |

## Still open

| Question | Options | Lean |
|---|---|---|
| Mac App Store | Possible with MIT | Later, optional |

## Out of scope for now

- Video, multitrack editing, podcast publishing
- Windows/Linux
- Cloud processing
