# Duvet

A free, open-source Mac app that records voice messages and cleans them in one place: background noise out, room boom gone, level set, ready to send.

Status: early. The recorder (M1) works, and every recording is cleaned by itself, on device. Two sliders shape the sound: Background noise, from leaving it in to taking it all out, room echo included; and Voice, from softer to clearer. Changes are heard as they're made. Otherwise the voice keeps the tone it was recorded with, and the loudness is worked out from the recording. Tidy Up lists ums, retakes, long pauses, coughs and other noises, and mouth clicks, to remove one at a time or all at once. A quick version (DeepFilterNet 3) plays within seconds; the full one (NVIDIA's RE-USE, a one-time download from Hugging Face), which also removes room echo, takes over when it's ready. The result is a level-matched WAV and an .m4a ready to send, at podcast loudness unless Export says otherwise. A switch compares Original and Result while playing, and the waveform shows whichever is picked; and a word check transcribes the recording and the result on device and points out any words that differ.

## What it will do

- **Record** at 48 kHz with a level meter, a list of recordings, and a short room-tone capture before each recording.
- **Clean** with one button. On-device AI models remove background noise and room echo, the voice keeps its own tone, and the level is set.
- **Stay simple.** Five controls: two sliders, Tidy Up, Original/Result and Export. The rest is automatic. There is nothing to apply: what you hear is what you export.
- **Keep your words.** Your voice is cleaned, never rebuilt, and a word check flags anything that changed.
- **Stay on your Mac.** Recording, cleaning and Tidy Up all run on your Mac. The cleaning and speech models are downloaded once. Nothing you record leaves it unless you choose to turn on iCloud sync, which keeps recordings in your own private iCloud, to connect Claude, which can listen to recordings, or ChatGPT, which gets a recording's words but never its sound.

## Built from open parts

| Part | Used for | Licence |
|---|---|---|
| Apple AVFoundation / Core ML | Recording, export, running the noise-removal model | System |
| [DeepFilterNet 3](https://github.com/Rikorose/DeepFilterNet), [Core ML conversion](https://huggingface.co/aufklarer/DeepFilterNet3-CoreML) | Noise removal (48 kHz), bundled in `Models/` | MIT / Apache-2.0 (weights); Apache-2.0 (conversion) |
| [NVIDIA NemotronLabs RE-USE](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE) | Optional "Deep" style, downloaded on first use | OpenMDW-1.1 weights (licence bundled) |
| [Sparkle](https://sparkle-project.org) | Software updates | MIT (with BSD and zlib parts) |
| [AudioKit](https://github.com/AudioKit/AudioKit), [Airwindows](https://github.com/airwindows/airwindows) | Effects building blocks | MIT |

The app is MIT-licensed. It ships no GPL code and no model weights that bar commercial use, so anyone can reuse it.

Every notice is also in the app: Duvet ▸ About Duvet.

## Install

Download the DMG from [Releases](https://github.com/bobkitchen/duvet/releases), or use Homebrew:

```sh
brew tap bobkitchen/duvet https://github.com/bobkitchen/duvet
brew install --cask duvet
```

Needs macOS 26 on Apple silicon. The app updates itself (Duvet ▸ Check for Updates…).

## Docs

- [Build plan](docs/PLAN.md)
- [Research report](docs/research/voiceover-research.md): commercial tools, open models, licences and the recommended stack. The source notes are in [docs/research/notes](docs/research/notes).

## Requirements

macOS 26 (Tahoe) or later on Apple Silicon.

## Building

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml` and isn't checked in.

```sh
brew install xcodegen
xcodegen                 # writes Duvet.xcodeproj
open Duvet.xcodeproj
```

Before the first run, set your signing team: Xcode needs it to sign the sandboxed app, and a stable signature lets macOS remember the microphone permission between builds. Create `Config/Signing.local.xcconfig` (gitignored) with one line:

```
DEVELOPMENT_TEAM = ABCDE12345
```

If you build your own copy under a different team, change the bundle id `com.bobkitchen.duvet` in `project.yml` to your own. Then pick the Duvet scheme and press Run. Recordings are saved in `~/Music/Duvet`.

The pure logic lives in `Packages/DuvetCore` and has its own tests: press ⌘U in Xcode, or run `swift test` in that folder. It includes the Natural cleaning chain, which you can try on any WAV without the app:

```sh
cd Packages/DuvetCore
swift run -c release duvet-clean in.wav out.wav --start-seconds 3   # skip 3 s of room tone
```

Cleaned copies are saved in `~/Music/Duvet/Cleaned`; the recordings themselves are never changed.

To check a build end to end, run the hidden self-test. It records 5 seconds from the default input (room tone included), saves the recording, prints its path and quits. Launch it with `open` so macOS asks for the microphone on Duvet's behalf rather than your terminal's:

```sh
open -W --stdout /tmp/duvet-self-test.txt Duvet.app --args --self-test
cat /tmp/duvet-self-test.txt   # SELF-TEST OK <path to the recording>
```


## Releasing

`scripts/release.sh` builds a release signed with Developer ID, notarises and staples it, makes the DMG, signs the Sparkle appcast, updates `Casks/duvet.rb` and creates a draft GitHub release.

```sh
scripts/release.sh setup          # once per Mac: Sparkle key and notary sign-in
scripts/release.sh build 0.2.0    # a check: signed but not notarised, updates off
scripts/release.sh release 0.2.0  # the real thing, ending in a draft release
```

Publish the draft on GitHub, then commit the updated cask. Builds made in Xcode have no update key, so they never offer updates.
