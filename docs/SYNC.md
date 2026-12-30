# iCloud sync

Recordings, edits and the teleprompter's script, kept the same on every device signed in to one iCloud account. Off until the person turns it on in Settings ▸ General.

## How it's put together

- **`DuvetCore/Sync`**: the rules (what to send, how edits merge, what a deletion means). Foundation-only, tested with two pretend devices.
- **`Packages/DuvetSync`**: `CloudSync` talks to CloudKit through `CKSyncEngine`; `Records` is the format in iCloud. Mac and iPhone.
- **`SyncHost`**: what an app provides. The Mac's is `App/RecorderModel+Sync.swift`; `FolderHost` is the simplest one, and where an iPhone app can start.

Recordings stay ordinary files in `~/Music/Duvet`. iCloud holds copies in the person's private database.

## Rules

1. **A missing file is never a deletion.** Only deleting in Duvet deletes everywhere. A file removed in Finder is downloaded again.
2. **A deletion from elsewhere goes to the Trash**, and not at all if this device has edits nobody else has seen.
3. **Signing out, changing account or removing the data from iCloud never touches recordings here.** A different account needs syncing turned on again.
4. **Edits merge field by field.** Cuts and kept suggestions made on both sides are combined; otherwise the later to arrive wins. If a script was changed in two places, the other version is offered.
5. **What can't be read isn't written over.** A record from a newer Duvet is left alone.

## Format

| Zone | Record | Holds |
|---|---|---|
| Library | `recording-<id>` | Name, trim, cuts, sounds, sound settings; the audio's size and SHA-256 |
| Library | `script-current` | The script |
| Audio | `audio-<id>-<n>` | 4 MB pieces of the original WAV |

Names, words and edits use CloudKit's encrypted fields. A recording's details are only sent once all its audio is there.

Audio doesn't go through `CKSyncEngine`, which sends at low priority: measured on 30 December 2026 at 90 KB/s, against 2 MB/s for four normal-priority uploads at once. Everything else does. The engine's automatic syncing is off: with it on, the engine doesn't ask iCloud anything until a push arrives, even when told to. `CloudSync` decides when instead: a second after an edit, on a push, when the app comes to the front, and every five minutes.

Audio has a zone of its own so a phone can set `bringsAudio: false`, skip it, and use `downloadAudio(_:)` for one recording.

Not synced: finished copies and transcripts (each device makes its own), exports, and window, device and new-recording settings.

## Setting up

- Only the **Duvet App Store** target has the iCloud entitlements. Other copies hide the setting. The direct download would need a Developer ID provisioning profile with iCloud.
- Container: `iCloud.com.bobkitchen.duvet`. Development builds use its Development environment. **TestFlight and the App Store use Production, so deploy the schema in CloudKit Console first, and after adding any field.**
- Live check: build and run the **Duvet Sync Check** scheme. It is a small program with no window: two pretend devices sync a made-up recording through the Development environment, then delete it. It never opens Duvet or its recordings.
