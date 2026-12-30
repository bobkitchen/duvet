# Duvet: notes for Claude

A free, open-source (MIT) Mac app that records voice messages and cleans them. Plan: `docs/PLAN.md`. Research: `docs/research/`.

## Rules

- **Deployment target is macOS 26 (Tahoe), Apple Silicon.** Do not lower it, even to fix a build error.
- **Swift 6 language mode, strict concurrency.** Fix concurrency errors properly; don't drop to Swift 5 mode. Audio callbacks must not be main-actor isolated (build tap/listener closures in `nonisolated` code or mark them `@Sendable`).
- **XcodeGen.** `project.yml` is the source of truth. `Duvet.xcodeproj` is generated (`xcodegen`) and gitignored; never edit or commit it. Signing team goes in `Config/Signing.local.xcconfig`, never in the repo.
- **`Packages/DuvetCore` stays Foundation-only.** No AVFoundation, AppKit, Accelerate, Core Audio or SwiftUI there, so its Swift Testing suite runs anywhere (`swift test`). Put anything that touches Apple-only frameworks in `App/`.
- **`Packages/DuvetSync` has no AppKit or UIKit**, so the iPhone app can share it. Read `docs/SYNC.md` before changing it: a missing file is never a deletion, and record names and fields can be added to but never changed.
- **48 kHz end to end.** Takes are 48 kHz, 32-bit float WAV. No stage may drop to 16 kHz.
- **Say "recording", never "take"**, in anything people read (December 2026). The code still says `Take`. Where "recording" could mean the untouched file, say "original".
- **Voice processing stays off** when recording. Raw takes are never modified; cleaning writes new files.
- **Permissive licences only.** MIT, Apache-2.0, BSD or similar for code and model weights. No GPL/LGPL/AGPL code, and no weights with non-commercial or research-only terms. Flag any licence question before adding a dependency.
- Don't touch `tools/` unless the task is about it.
