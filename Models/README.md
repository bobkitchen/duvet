# Models

## DeepFilterNet3.mlmodelc

DeepFilterNet 3 noise removal, compiled for Core ML (INT8 weights, 2.2 MB).

- Model: [DeepFilterNet](https://github.com/Rikorose/DeepFilterNet) by Hendrik Schröter, MIT or Apache-2.0 (`DeepFilterNet-LICENSE-MIT`, `DeepFilterNet-LICENSE-APACHE`).
- Core ML conversion: [aufklarer/DeepFilterNet3-CoreML](https://huggingface.co/aufklarer/DeepFilterNet3-CoreML) at commit `937bad9811f1ffc1a06ea0d676461b080b2bdc93`, Apache-2.0.
- `weights/weight.bin` SHA-256: `6b6adf3f78972bd1caed73e9e9e4eabd65590dcc9a86e41ae00e22b7c63a0018`.

The model is only the network: inputs `feat_erb` [1, 1, T, 32] and `feat_spec` [1, 2, T, 96], outputs `erb_mask` [1, 1, T, 32] and `df_coefs` [1, 5, T, 96, 2], up to 6000 frames per call. The STFT, features and filtering around it are in `VoiceoverCore/DeepFilterNet.swift`, checked against the reference `libdf`.

The conversion's `auxiliary.npz` is deliberately not used: its ERB filterbank gives the lowest 13 bands 1 bin each, where libdf gives them 2.
