# Listening check

Scores versions of a recording, to run before and after any change to how Duvet cleans or
cuts. It hears harshness, which loudness meters don't. Everything runs on your Mac.

It's a check for developers. **None of it ships in Duvet**: NISQA's model is licensed for
non-commercial use only (CC BY-NC-SA 4.0).

## Set up (once)

Needs about 1 GB of space.

```sh
cd tools/listening-check
uv venv --python 3.11 && uv pip install audiobox_aesthetics librosa pandas pyloudnorm pyyaml seaborn soundfile tqdm
git clone https://github.com/gabrielmittag/NISQA ~/Developer/NISQA
export NISQA_HOME=~/Developer/NISQA
```

## Run

1. Make the two versions of your newest recording. Quit Duvet, then:

   ```sh
   open -W --stdout /tmp/duvet-listen.txt /Applications/Duvet.app --args --listen-test
   ```

   In `~/Music/Duvet/Listening Test`, `now.wav` is the recording as it's set now, and
   `fresh.wav` is what Duvet would do with it from scratch: Tidy Up's cuts (leaving out the
   ones marked rough, and any that need Apple Intelligence or ChatGPT) and the harsh tone
   softened. The recording itself isn't changed.
2. Score them:

   ```sh
   .venv/bin/python check.py ~/Music/Duvet/Listening\ Test/{now,fresh}.wav
   ```

## Reading the scores

| Column | What it says | Good |
|---|---|---|
| brightness | 3–6 kHz against 0.5–2 kHz. The softening aims for −12 dB, taking off 8 dB at most. | −7 to −16 dB |
| tone | NISQA's coloration score, 1 to 5. Falls steadily as a voice gets harsher. | higher |
| overall, breaks, noise | NISQA's other scores, 1 to 5. | higher |
| production | Audiobox's production quality, 1 to 10. **Falls when a voice gets dull**, but doesn't notice harshness. | not falling |

Read tone and production together: tone up with production steady is a real improvement;
tone up with production down means it's getting dull. Differences under 0.1 mean nothing.

**Neither model reliably hears bad cuts.** For those, listen, and check that a transcriber
hears every word: Duvet does that itself for each cut between words (`JoinCheck`).
