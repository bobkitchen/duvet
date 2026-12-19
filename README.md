# Voiceover

A free, open-source Mac app that records voice messages and cleans them in one place: background noise out, room boom gone, level set, ready to send.

Status: planning. No code yet.

## What it will do

- **Record** at 48 kHz with a level meter, a list of takes, and a short room-tone capture before each take.
- **Clean** with one button. A filter chain fixes the boom and evens out the level, and a small on-device AI model removes background noise.
- **Stay simple.** Pick a style (Natural, Clean, Studio) and a strength, then switch boom reduction, noise reduction and "s" taming on or off. A Before/After toggle compares the two at matched loudness.
- **Keep your words.** The default styles filter your voice; they never rebuild it. The optional Studio style rebuilds it the way Adobe Podcast does, and a word check flags anything that changed.
- **Run offline.** Everything happens on your Mac.

## Built from open parts

| Part | Used for | Licence |
|---|---|---|
| Apple AVFoundation / AudioToolbox | Recording, EQ, compression, limiting, export | System |
| [DeepFilterNet 3](https://github.com/Rikorose/DeepFilterNet) | Noise removal (48 kHz) | MIT / Apache-2.0 (code and weights) |
| [Sidon](https://github.com/sarulab-speech/Sidon) | Optional "Studio" restoration | MIT (code and weights) |
| [NVIDIA NemotronLabs RE-USE](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE) | Planned "Clean" style | OpenMDW-1.1 weights |
| [libebur128](https://github.com/jiixyj/libebur128) | Loudness measurement | MIT |
| [AudioKit](https://github.com/AudioKit/AudioKit), [Airwindows](https://github.com/airwindows/airwindows) | Effects building blocks | MIT |

The app is MIT-licensed. It ships no GPL code and no model weights that bar commercial use, so anyone can reuse it.

## Docs

- [Build plan](docs/PLAN.md)
- [Research report](docs/research/voiceover-research.md): commercial tools, open models, licences and the recommended stack. The source notes are in [docs/research/notes](docs/research/notes).

## Requirements

macOS on Apple Silicon. The minimum version is still to be decided (see the plan).
