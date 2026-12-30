# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

Native macOS app in SwiftUI (macOS 26 minimum, Apple Silicon). Not one of impeccable's web/ios/android/adaptive values: follow Apple's macOS Human Interface Guidelines and native SwiftUI controls.

## Users

- **People recording donor voice messages** who are not audio specialists. Words like "boom", "de-ess" or "LUFS" mean little to them; they want a message that sounds good, quickly.
- **The maintainer and other audio-literate users**, who know the terms and want direct control without hand-holding.

Both use the same controls: simple and plain-worded by default, with the detail available.

## Product Purpose

Record a voice message and clean it in one place: background noise out, room boom gone, level set, ready to send. Target quality is Adobe Podcast's, without changing what the speaker said. Success: most messages need one click; anyone can tell what a control will do before using it.

## Positioning

Free, open-source and fully on-device. Faithful by default: the Natural and Clean styles filter the voice and never rebuild it. Studio rebuilds the voice and is opt-in, with a word check that flags anything that changed.

## Operating Context

Record (3 s room tone first), clean it, compare before and after at matched loudness, then send the WAV or M4A. People record several versions and pick the best.

## Capabilities and Constraints

- **Styles:** Natural (filters plus DeepFilterNet), Clean (filters plus NVIDIA RE-USE, a 38.6 MB download on first use), Studio (Sidon voice rebuild, a ≈430 MB download, plus a word check).
- **Controls:** Strength (Light / Medium / Strong), Reduce boom (Off–High), Reduce noise (Off–High), Tame "s" sounds (on/off), Loudness (Standard −16 / Loud −14 LUFS).
- **Settings are per recording** (decided December 2026). Each recording keeps its own settings; a new recording starts from the sound chosen for new ones.
- **Recordings:** each keeps one cleaned copy, named after its style. Originals are never modified.
- **Clean time:** cleaning takes seconds (Clean and Studio run slower than real time), so there is no live preview of a change.

## Product Principles

1. **One click for most messages.** Good defaults; the last settings are remembered.
2. **Say what it does, in plain words.** Every control explains its effect without audio jargon.
3. **Faithful by default.** Rebuilding the voice is opt-in and always checked.
4. **Never lose a recording.** Originals are kept and every change can be undone.
5. **Offline and private.** Everything runs on the Mac. Syncing through the person's own iCloud is off until they turn it on.
