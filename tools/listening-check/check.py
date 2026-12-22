#!/usr/bin/env python3
"""Scores versions of a recording for harshness and overall quality.

    python check.py before.wav after.wav

See README.md for setup. Everything runs on this Mac.
"""
import argparse, csv, os, subprocess, sys, tempfile
from pathlib import Path

import numpy as np
import pyloudnorm
import soundfile as sf

# NISQA's scores move by about 0.1 when a clip starts a little later, so each
# version is scored from several starting points and averaged.
OFFSETS = (0.0, 0.13, 0.27, 0.4)
LOUDNESS = -20.0


def brightness(x, rate):
    """3-6 kHz against 0.5-2 kHz over the speech, in dB (Duvet's own measure)."""
    size = int(0.4 * rate)
    starts = range(0, max(1, len(x) - size), size // 4)
    power = np.array([np.mean(x[i:i + size] ** 2) for i in starts])
    spectrum = 0
    for i, p in zip(starts, power):
        if p > power.max() / 100:
            block = x[i:i + size]
            spectrum = spectrum + np.abs(np.fft.rfft(block * np.hanning(len(block)))) ** 2
    f = np.fft.rfftfreq(len(x[:size]), 1 / rate)
    band = lambda a, b: spectrum[(f >= a) & (f < b)].sum()
    return 10 * np.log10(band(3000, 6000) / band(500, 2000))


def nisqa(folder, home):
    """NISQA's five scores (1 to 5, higher is better) for each file."""
    subprocess.run([sys.executable, "run_predict.py", "--mode", "predict_dir", "--pretrained_model", "weights/nisqa.tar",
                    "--data_dir", str(folder), "--num_workers", "0", "--bs", "1", "--output_dir", str(folder)],
                   cwd=home, check=True, stdout=subprocess.DEVNULL)
    with open(folder / "NISQA_results.csv") as f:
        return {os.path.basename(r["deg"]): (float(r["mos_pred"]), float(r["col_pred"]), float(r["dis_pred"]), float(r["noi_pred"]))
                for r in csv.DictReader(f)}


def audiobox(files):
    """Audiobox Aesthetics' production quality (1 to 10)."""
    import torch
    from audiobox_aesthetics.infer import initialize_predictor
    predictor, scores = initialize_predictor(), {}
    for path in files:
        x, rate = sf.read(path, dtype="float32")
        scores[path.name] = predictor.forward([{"path": torch.tensor(x)[None], "sample_rate": rate}])[0]["PQ"]
    return scores


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("files", nargs="+", type=Path)
    parser.add_argument("--nisqa", type=Path, default=os.environ.get("NISQA_HOME"), help="folder NISQA was cloned into (or set NISQA_HOME)")
    args = parser.parse_args()
    if not args.nisqa:
        parser.error("say where NISQA is with --nisqa or NISQA_HOME (see README.md)")

    with tempfile.TemporaryDirectory() as folder:
        folder, bright, clips = Path(folder), [], []
        for n, path in enumerate(args.files):
            x, rate = sf.read(path)
            x = x if x.ndim == 1 else x.mean(axis=1)
            bright.append(brightness(x, rate))
            # The same loudness for all, so louder never scores better.
            x = pyloudnorm.normalize.loudness(x, pyloudnorm.Meter(rate).integrated_loudness(x), LOUDNESS)
            for k, offset in enumerate(OFFSETS):
                clip = folder / f"{n}-{k}.wav"
                sf.write(clip, x[int(offset * rate):], rate)
                clips.append(clip)
        voice, quality = nisqa(folder, args.nisqa), audiobox(clips)

    width = max(len(p.name) for p in args.files)
    print(f"{'':{width}}  brightness  tone  overall  breaks  noise  production")
    for n, path in enumerate(args.files):
        names = [f"{n}-{k}.wav" for k in range(len(OFFSETS))]
        overall, tone, breaks, noise = np.mean([voice[name] for name in names], axis=0)
        print(f"{path.name:{width}}  {bright[n]:7.1f} dB  {tone:4.2f}  {overall:7.2f}  {breaks:6.2f}  {noise:5.2f}  {np.mean([quality[m] for m in names]):10.2f}")


if __name__ == "__main__":
    main()
