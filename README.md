# Voiceover

A free, open-source Mac app that records voice messages and cleans them in one place: background noise out, room boom gone, level set, ready to send.

Status: early. The recorder (M1) works, and the first cleaning style, Natural, is in: a Clean button removes background noise (DeepFilterNet 3, on device), tames boom and harsh "s" sounds, and turns a take into a level-matched WAV and an .m4a ready to send. A settings panel sets strength, boom and noise reduction, "s" taming and loudness, and a Compare window switches between the original and the cleaned copy at matched loudness. The Studio style rebuilds the voice with Sidon (a one-time ≈430 MB download from Hugging Face, run on device), and a word check transcribes the take and the cleaned copy on device and points out any words that differ.

## What it will do

- **Record** at 48 kHz with a level meter, a list of takes, and a short room-tone capture before each take.
- **Clean** with one button. A filter chain fixes the boom and evens out the level, and a small on-device AI model removes background noise.
- **Stay simple.** Pick a style (Natural, Clean, Studio) and a strength, then switch boom reduction, noise reduction and "s" taming on or off. A Before/After toggle compares the two at matched loudness.
- **Keep your words.** The default styles filter your voice; they never rebuild it. The optional Studio style rebuilds it the way Adobe Podcast does, and a word check flags anything that changed.
- **Run offline.** Everything happens on your Mac.

## Built from open parts

| Part | Used for | Licence |
|---|---|---|
| Apple AVFoundation / Core ML | Recording, export, running the noise-removal model | System |
| [DeepFilterNet 3](https://github.com/Rikorose/DeepFilterNet), [Core ML conversion](https://huggingface.co/aufklarer/DeepFilterNet3-CoreML) | Noise removal (48 kHz), bundled in `Models/` | MIT / Apache-2.0 (weights); Apache-2.0 (conversion) |
| [Sidon](https://github.com/sarulab-speech/Sidon) | Optional "Studio" restoration | MIT (code and weights) |
| [NVIDIA NemotronLabs RE-USE](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE) | Optional "Clean" style, downloaded on first use | OpenMDW-1.1 weights (licence bundled) |
| [Sparkle](https://sparkle-project.org) | Software updates | MIT (with BSD and zlib parts) |
| [AudioKit](https://github.com/AudioKit/AudioKit), [Airwindows](https://github.com/airwindows/airwindows) | Effects building blocks | MIT |

The app is MIT-licensed. It ships no GPL code and no model weights that bar commercial use, so anyone can reuse it.

Every notice is also in the app: Voiceover ▸ About Voiceover.

## Install

Download the DMG from [Releases](https://github.com/bobkitchen/voiceover/releases), or use Homebrew:

```sh
brew tap bobkitchen/voiceover https://github.com/bobkitchen/voiceover
brew install --cask voiceover
```

Needs macOS 26 on Apple silicon. The app updates itself (Voiceover ▸ Check for Updates…).

## Docs

- [Build plan](docs/PLAN.md)
- [Research report](docs/research/voiceover-research.md): commercial tools, open models, licences and the recommended stack. The source notes are in [docs/research/notes](docs/research/notes).

## Requirements

macOS 26 (Tahoe) or later on Apple Silicon.

## Building

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml` and isn't checked in.

```sh
brew install xcodegen
xcodegen                 # writes Voiceover.xcodeproj
open Voiceover.xcodeproj
```

Before the first run, set your signing team: Xcode needs it to sign the sandboxed app, and a stable signature lets macOS remember the microphone permission between builds. Create `Config/Signing.local.xcconfig` (gitignored) with one line:

```
DEVELOPMENT_TEAM = ABCDE12345
```

If you build your own copy under a different team, change the bundle id `com.bobkitchen.voiceover` in `project.yml` to your own. Then pick the Voiceover scheme and press Run. Takes are saved in `~/Music/Voiceover`.

The pure logic lives in `Packages/VoiceoverCore` and has its own tests: press ⌘U in Xcode, or run `swift test` in that folder. It includes the Natural cleaning chain, which you can try on any WAV without the app:

```sh
cd Packages/VoiceoverCore
swift run -c release voiceover-clean in.wav out.wav --start-seconds 3   # skip 3 s of room tone
```

Cleaned copies are saved in `~/Music/Voiceover/Cleaned`; the takes themselves are never changed.

To check a build end to end, run the hidden self-test. It records 5 seconds from the default input (room tone included), saves the take, prints its path and quits. Launch it with `open` so macOS asks for the microphone on Voiceover's behalf rather than your terminal's:

```sh
open -W --stdout /tmp/voiceover-self-test.txt Voiceover.app --args --self-test
cat /tmp/voiceover-self-test.txt   # SELF-TEST OK <path to the take>
```


## Releasing

`scripts/release.sh` builds a release signed with Developer ID, notarises and staples it, makes the DMG, signs the Sparkle appcast, updates `Casks/voiceover.rb` and creates a draft GitHub release.

```sh
scripts/release.sh setup          # once per Mac: Sparkle key and notary sign-in
scripts/release.sh build 0.2.0    # a check: signed but not notarised, updates off
scripts/release.sh release 0.2.0  # the real thing, ending in a draft release
```

Publish the draft on GitHub, then commit the updated cask. Builds made in Xcode have no update key, so they never offer updates.
