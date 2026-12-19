# Listening test (milestone M0)

Compare cleaning engines on your own recordings, blind, at matched loudness. The result
picks Voiceover's default engine and the starting boom-EQ settings for your room.

Every version is set to −16 LUFS with peaks under −1 dBTP, 48 kHz, so louder never
sounds "better". Everything runs on your Mac. Nothing is uploaded except what you
send to Adobe yourself.

| Version | What it is |
|---|---|
| original | Your recording, loudness only |
| natural | Filters only: low cut, de-plosive, de-boom, gentle compression, de-ess |
| dfn | DeepFilterNet 3 noise removal, then the same filters |
| studio | Sidon, which rebuilds the voice (loudness only after it) |
| apple | Apple's Sound Isolation, then the same filters |
| adobe | Your Adobe Podcast version, loudness only |

Any engine you haven't installed is skipped. The others still run.

## 1. Install the basics (once)

In Terminal, in this folder (`tools/listening-test`):

```sh
brew install ffmpeg uv
```

The kit uses the `python3` that comes with macOS. Apple's engine needs the Xcode
command-line tools. If `swift --version` doesn't work, run `xcode-select --install`.

## 2. Add your recordings

Make a `recordings` folder here and copy in about 12 raw donor messages (WAV or M4A
straight from QuickTime or Voice Memos). Choose a mix: some with boom, some with
background noise. Clips of 30–90 seconds keep the test quick.

## 3. Add Adobe Podcast versions (optional, recommended)

Run each recording through Adobe Podcast Enhance. Put the downloads in
`recordings/adobe/` and keep the original name at the start. For example, `thanks-jan.m4a`
can be matched by `thanks-jan.wav` or `thanks-jan-enhanced-v2.wav`.

## 4. DeepFilterNet 3 (optional)

This downloads DeepFilterNet's own Mac program (MIT/Apache):

```sh
mkdir -p bin
curl -L -o bin/deep-filter https://github.com/Rikorose/DeepFilterNet/releases/download/v0.5.6/deep-filter-0.5.6-aarch64-apple-darwin
chmod +x bin/deep-filter
```

If that program fails, use the Python version instead. The pins matter, because newer
torch breaks this package.

```sh
uv venv --python 3.11 .venv-dfn
uv pip install --python .venv-dfn "torch==2.1.2" "torchaudio==2.1.2" deepfilternet "numpy<2"
```

## 5. Sidon (optional, about 2 GB on disk)

```sh
uv venv --python 3.12 .venv-sidon
uv pip install --python .venv-sidon "torch==2.7.1" "transformers==4.53.3" huggingface_hub numpy
```

The first run downloads Sidon's weights (about 1 GB, MIT licence). Keep the torch pin:
torch 2.16 removed the loader that Sidon's published model files need.

## 6. Run

```sh
python3 render.py recordings out
open out/index.html
```

This takes a few minutes for 12 clips, and longer if Sidon runs on the CPU. The table
printed at the end shows each version's loudness, plus the reason for anything skipped
or failed. Logs are in `out/logs/`.

## 7. Listen and rate

Use headphones and Chrome. Safari should work too, but only Chrome has been tested.
For each recording:

- Play, then click the letters to switch versions. Playback keeps your place.
- Rate every version from 1 to 5, and pick the best.
- Add a note if something stands out, such as "boomy", "lispy", "robotic" or "a word changed".

Ratings save in the browser as you go. Press **Reveal** only when you have finished.

## 8. Send back the results

Click **Export results**. This downloads `voiceover-listening-results-….json` to
Downloads. Send that file back. It holds your ratings, notes and the exact filter
settings used. Your audio is not included.

## Round two: boom settings

Once a default engine is chosen, compare three boom-cut depths (−2, −4 and −6 dB):

```sh
python3 render.py recordings out-boom --engines natural --boom-sweep
open out-boom/index.html
```

All filter values are in the settings block at the top of `render.py`.

## Notes

- `python3 test_render.py` runs the kit's self-test on synthetic audio.
- `--engines original,natural,adobe` limits the run. `--seed 123` repeats a shuffle.
  `--keep-work` keeps intermediate files.
- `out/wav/` keeps full-quality WAVs named by engine (not blind). The page plays AAC
  copies from `out/audio/`.
- ffmpeg 7 or later (Homebrew's) does the dynamic bands with `adynamicequalizer`. Older
  versions use a crossover with band compressors instead. The run prints which one it used.
