#!/usr/bin/env python3
"""Run Sidon v0.1 speech restoration on one file (used by render.py for "studio").

    .venv-sidon/bin/python sidon_restore.py in.wav out.wav [--device cpu|mps]

Follows the official Sidon demo (huggingface.co/spaces/sarulab-speech/sidon_demo_beta,
app.py, MIT): TorchScript feature extractor + decoder from sarulab-speech/sidon-v0.1
(MIT), w2v-BERT 2.0 input features, 16 kHz in, 48 kHz out, 96-second chunks.
Differences: the CPU checkpoints are used, and ffmpeg does the 50 Hz high-pass and the
resampling (so torchaudio is not needed). First run downloads about 1 GB of weights
into the Hugging Face cache.

Needs: torch, transformers, huggingface_hub, numpy, and ffmpeg on PATH.
"""
import argparse
import subprocess

import numpy as np
import torch
import transformers
from huggingface_hub import hf_hub_download

REPO = "sarulab-speech/sidon-v0.1"
IN_SR, OUT_SR = 16_000, 48_000


def read_16k(path):
    """Decode any file to 16 kHz mono float32, with the demo's 50 Hz high-pass."""
    raw = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-i", path, "-vn", "-ac", "1",
         "-af", "highpass=f=50", "-ar", str(IN_SR), "-f", "f32le", "-"],
        check=True, capture_output=True).stdout
    return np.frombuffer(raw, dtype=np.float32).copy()


def write_48k(path, samples):
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "f32le",
         "-ar", str(OUT_SR), "-ac", "1", "-i", "-", "-c:a", "pcm_f32le", path],
        check=True, input=samples.astype(np.float32).tobytes())


@torch.inference_mode()
def restore(wav16, device="cpu"):
    fe = torch.jit.load(hf_hub_download(REPO, "feature_extractor_cpu.pt"), map_location="cpu").to(device)
    decoder = torch.jit.load(hf_hub_download(REPO, "decoder_cpu.pt"), map_location="cpu").to(device)
    pre = transformers.SeamlessM4TFeatureExtractor.from_pretrained("facebook/w2v-bert-2.0")

    peak = float(np.abs(wav16).max()) or 1.0
    target = len(wav16) * OUT_SR // IN_SR
    wav = torch.from_numpy(0.9 * wav16 / peak)
    wav = torch.nn.functional.pad(wav, (0, 24000))
    out, cache = [], None
    for chunk in wav.split(IN_SR * 96):
        inputs = pre(torch.nn.functional.pad(chunk, (160, 160)).numpy(),
                     sampling_rate=IN_SR, return_tensors="pt")
        feature = fe(inputs["input_features"].to(device))["last_hidden_state"]
        if cache is not None:
            feature = torch.cat([cache, feature], dim=1)
        out.append(decoder(feature.transpose(1, 2)).view(-1)[:-960].cpu())
        cache = feature[:, -1:]
    return torch.cat(out).numpy()[:target]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("output")
    ap.add_argument("--device", default="cpu", help="cpu (default) or mps")
    a = ap.parse_args()
    write_48k(a.output, restore(read_16k(a.input), a.device))


if __name__ == "__main__":
    main()
