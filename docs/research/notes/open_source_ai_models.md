# Open-source AI speech enhancement models for a free, open-source native macOS voice-over cleaner (state as of December 2026)

Method note: licences below were read directly from each repo's LICENSE/COPYING file on `raw.githubusercontent.com` and from each Hugging Face model card's `license:` metadata or text, on 19 Dec 2026. The GitHub API was not reachable from this session, so star counts and last-commit dates are not given. Where only a third-party source states a licence, that is marked.

## Master comparison table

| Model | Fixes | Type | Output SR | Size / params | Apple Silicon status | Code licence | Weights licence | Verdict for this app |
|---|---|---|---|---|---|---|---|---|
| **NVIDIA NemotronLabs RE-USE** (2026) | noise, reverb, clipping, bandwidth, codec, packet loss, poor mics | discriminative/"universal" (Mamba, ~9.6M params) | 8–48 kHz in, same rate out (BWE optional) | 9.6M params; Apple port 54 MB | Unofficial MLX + Core ML port (ReuseKit, Swift) – **port is 16 kHz in/out only**; RTF 0.15–0.20 on M2 Air | HF repo (scripts); SDK port Apache-2.0 | **OpenMDW-1.1 – "ready for commercial use"** | Top pick for fidelity + permissive licence; 16 kHz port limit must be fixed for voice-over |
| NVIDIA RE-USE (original) / Real-time RE-USE | same | same | same | – | GGUF ports exist | – | **NVIDIA NSCLv1 non-commercial** | Avoid – use NemotronLabs release instead |
| **Sidon v0.1** (sarulab, 2025) | noise, reverb, bandwidth (restoration) | generative-ish: w2v-BERT 2.0 feature cleanser + DAC vocoder (deterministic) | 48 kHz (input resampled to 16 kHz) | 246M params; Core ML 407 MB (int8) / 713 MB (fp16) | **Core ML port (MIT), RTF ~110–120× real time**, in speech-swift (Apache-2.0) | MIT | **MIT** | Closest open "Adobe-style" restoration; watch identity drift (speaker cos ~0.80) |
| MT-Sidon / DialogueSidon2 | multi-speaker extraction + restoration | generative | 24 kHz | – | GGUF | MIT (code) | **CC-BY-NC-4.0** | Not needed (solo voice); NC |
| **DeepFilterNet 3** (Rikorose) | stationary + non-stationary noise only | mask / deep filtering | 48 kHz | 2.1M params; Core ML int8 2.2 MB | **Core ML (ANE), MLX, ONNX ports**; RTF 0.12–0.24 on M2 Max; Swift API in speech-swift | MIT OR Apache-2.0 | MIT/Apache-2.0 (per Core ML card) | Best permissive, tiny, real-time denoiser; does not fix boom/reverb |
| RNNoise (Xiph) | noise | hybrid DSP + small RNN | 48 kHz | tiny | C library, builds anywhere | BSD-style (Xiph COPYING) | Downloaded from Xiph servers by build script (same COPYING) | Real-time monitoring fallback; quality below DFN3 |
| **Resemble Enhance** | noise, reverb, bandwidth | denoiser + latent conditional flow-matching enhancer (generative) | 44.1 kHz | ~800 MB download | PyTorch only; CPU ~1 h per 26-min episode on M5; MPS untested; no Core ML port found | MIT | **MIT** (HF card) | Community favourite by ear; slow; poor objective fidelity scores; exposes `lambd`/`tau` controls |
| VoiceFixer | noise, reverb, low bandwidth, clipping | analysis + neural vocoder (generative) | 44.1 kHz | – | PyTorch; community ONNX exports (`stellars/voicefixer-onnx`, licence "other") | MIT | Weights fetched at runtime (licence not stated on card) | Dated; "mediocre" on echo in community test |
| Meta `facebookresearch/denoiser` | noise | waveform U-Net | 16 kHz | – | PyTorch | **CC-BY-NC-4.0** | CC-BY-NC | Avoid (NC, 16 kHz) |
| Meta Demucs / HTDemucs | music source separation (vocals stem) | separation | 44.1 kHz stereo | 168M | MLX port in speech-swift | MIT | MIT | Useful only to strip music beds; not speech denoise |
| SGMSE+ / StoRM (Uni Hamburg) | noise, reverb | score-based diffusion | 16 kHz (most ckpts) | – | PyTorch | MIT (SGMSE) | not verified | Research; slow multi-step sampling |
| NVIDIA NeMo `se_den_sb_16k_small` (Schrödinger bridge) | noise | generative | 16 kHz | – | – | – | **CC-BY-NC-SA-4.0** | Avoid |
| UNIVERSE++ (`line/open-universe`) | noise, reverb, etc. | score-based diffusion | 16/24 kHz | – | PyTorch | Apache-2.0 | HF-hosted, licence not verified | Research; low SR |
| ClearerVoice-Studio `MossFormer2_SE_48K` (Alibaba) | noise | discriminative | 48 kHz | – | PyTorch | Apache-2.0 | **Apache-2.0** (but "trained on open-sourced and private data") | Permissive; "mediocre" in community test; SR_48K model made audio duller |
| ClearerVoice FRCRN_SE_16K / MossFormerGAN_SE_16K | noise | discriminative / GAN | 16 kHz | – | PyTorch | Apache-2.0 | Apache-2.0 | 16 kHz – too low for VO |
| SpeechBrain MetricGAN+ / SepFormer-DNS4 | noise | discriminative | 16 kHz | – | PyTorch | Apache-2.0 | Apache-2.0 | 16 kHz – too low |
| **LavaSR v2** | bandwidth extension (+ UL-UNAS denoiser) | lightweight BWE | 48 kHz out from 8–48 kHz in | 50 MB | PyTorch; 20–80× RT on CPU | Apache-2.0 | **Apache-2.0** | Fast; community test found added hiss above 12 kHz |
| NovaSR | BWE | tiny | from 16 kHz | ~50 KB | – | – | Apache-2.0 | Low quality per LavaSR author |
| AudioSR (`haoheliu`) | BWE / super-resolution | latent diffusion | 48 kHz | ~3 GB+ | slow | MIT-style text (template copyright line) | `audiosr_basic` Apache-2.0 | Too slow, superseded |
| Apollo (JusperLee) | music/compressed-audio restoration | – | 44.1 kHz | – | – | **CC-BY-SA-4.0** | CC-BY-SA-4.0 | Share-alike; music focus |
| VoiceRestore (skirdey) | broad restoration | flow-matching transformer | 24 kHz (vocoder) | – | PyTorch | MIT | MIT | Experimental alternative |
| LLaSE-G1 (ASLP) | SE via LM tokens | LLM-based generative | 16 kHz | large | – | – | Apache-2.0 | Research; heavy |
| Miipher / Miipher-2 (Google) | restoration | generative | 24 kHz | – | – | – | **No official weights** | Unavailable; community repro is CC-BY-NC and drifts speaker identity |
| AnyEnhance, FINALLY (Samsung), GenSE, MaskSR, HiFi-GAN-2 (Adobe) | restoration | generative | – | – | – | – | No public implementation/weights found | Not usable |
| nara_wpe | dereverberation (linear prediction, no AI) | DSP | any | – | NumPy (port to Swift/Accelerate feasible) | MIT | n/a | Safe, invents nothing; only "mediocre" on real echo |
| `anvuew/dereverb_bs_roformer` | reverb removal (music/vocals) | separation | 44.1 kHz | – | GGUF ports | – | **GPL-3.0** | Usable in a GPL app; built for sung vocals |
| `Sucial/Dereverb-Echo_Mel_Band_Roformer` | reverb/echo | separation | 44.1 kHz | – | – | – | CC-BY-NC-SA-4.0 | Avoid |
| UVR / audio-separator MDX-Net, BS/Mel-RoFormer vocals | vocal vs background separation | separation | 44.1 kHz | – | ONNX/GGUF mirrors | UVR code MIT; audio-separator MIT; ZFTurbo MSST MIT | **Per-model; conflicting** (MDX "MIT" claims without upstream file; Kim Mel-RoFormer HF card MIT; some RoFormer releases CC-BY-NC-SA) | Overkill for solo VO; licence hygiene costly |

## Which open models come closest to Adobe Podcast Enhance subjectively? Any community comparisons?

### Takeaway
No published blind A/B against Adobe Podcast Enhance exists. By ear, the generative "restoration" class (Resemble Enhance, Sidon, and now NVIDIA's RE-USE) is the class that resembles Adobe's "studio" sound; on objective fidelity numbers the 2026 NVIDIA NemotronLabs RE-USE leads open models while Sidon leads on DNSMOS/UTMOS (perceived quality). For a treated room with background noise and boom, a two-stage design (permissive restorer + DSP EQ/compression/loudness) is what the best community pipeline converged on.

### Cited Findings
- The most developed community attempt ("Podcast Audio Lab", Apple Silicon Mac) set out to beat Adobe Podcast Enhance with Resemble Enhance, ClearerVoice, LavaSR, VoiceFixer, WPE and FFmpeg, and states plainly: "The Adobe comparison hasn't been run… 'beat Adobe' is the goal, not a result." — [podcast-audio-lab README](https://github.com/priyajnvian/podcast-audio-lab)
- In that test, on audible room echo: WPE, VoiceFixer (mode 0) and ClearerVoice MossFormer2_SE_48K were each "Mediocre"; "Resemble Enhance, lambd 0.9 … Clear winner by ear. It still sounds like the real person." — [podcast-audio-lab FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)
- Same test, tone/bandwidth round: Resemble Enhance "Fills the full frequency range and keeps silences clean. The strongest option"; ClearerVoice MossFormer2_SR_48K "Made it duller"; LavaSR "Adds a hiss layer above 12 kHz, even in the silences." — [FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)
- Their final chain: Resemble Enhance (lambd 0.9, tau 0.5) → "warm" DSP chain (mud cut at 250 Hz, gentle 2.5 kHz lift, slight 4.5 kHz dip, soft top shelf, slow compression) → two-pass loudnorm to −16 LUFS. "The mud cut is the biggest change." — [FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)
- UTMOS "scored everything between 2.1 and 2.3" on real recordings; volume alone moved it 0.05 — metrics could not pick a winner, ears did. — [FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)
- NVIDIA's model card (URGENT 2025 non-blind test subsets, vs anechoic reference): NemotronLabs RE-USE (9.6M params) DNSMOS 3.29 / NISQA 4.33 / UTMOS 2.94 / PESQ 2.57 / speaker sim 0.86 / char-acc 89.17; Sidon (250M) DNSMOS 3.34 / NISQA 3.87 / UTMOS 3.21 / PESQ 1.73 / Spk 0.74 / CAcc 84.68; UniPASE (500M) DNSMOS 3.21 / UTMOS 2.96 / Spk 0.81. On the 44.1 kHz subset, Resemble Enhance scored DNSMOS 3.13 but PESQ 1.33, STOI 0.41, Spk 0.57, CAcc 47.22 (worse than the noisy input's 83.65); on 48 kHz, ClearVoice scored DNSMOS 2.97 / UTMOS 3.01 vs RE-USE 3.33 / 3.63. (Vendor-run comparison.) — [nvidia/NVIDIA-NemotronLabs-RE-USE card](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE)
- Sidon's authors claim "restoration quality comparable to Miipher—Google's internal speech restoration pipeline—while running up to 500× faster than real time on a single GPU." — [Sidon README](https://github.com/sarulab-speech/Sidon); [arXiv 2509.17052](https://arxiv.org/abs/2509.17052)
- Sidon Core ML on a reverberant 10 s clip: DNSMOS OVRL 2.90 → 3.29 (BAK 3.40 → 4.11, "reverb removed"), UTMOS 2.99 → 3.32; speaker cosine 0.797 (single clip). — [aufklarer/Sidon-CoreML](https://huggingface.co/aufklarer/Sidon-CoreML)
- URGENT 2025 (Interspeech, 32 submissions): purely discriminative models got the best overall score though hybrids were most popular; generative methods were more language-dependent but "tended to be preferred" in the P.808 subjective test. — [URGENT 2025 challenge paper, arXiv 2505.23212](https://arxiv.org/abs/2505.23212)
- The ICASSP 2026 URGENT challenge reported leading systems "dominantly followed a hybrid generative and discriminative paradigm." — [arXiv 2601.13531](https://arxiv.org/pdf/2601.13531)
- Commercial "alternatives" listicles (yaps.ai, aiusecases.dev, noisewipe) exist but contain no controlled comparisons. — [yaps.ai](https://www.yaps.ai/blog/adobe-podcast-enhance-alternative); [noisewipe](https://noisewipe.com/blog/adobe-podcast-enhance-alternatives)

### Inferences
- For the user's case (treated room, background noise, low-end boom, not codec-damaged audio), the boom is largely an EQ/proximity problem best handled by DSP (high-pass + 150–300 Hz dynamic cut), and the noise/residual room by a model. The community result that "the mud cut is the biggest change" supports keeping a DSP stage after AI.
- RE-USE's balance of high perceived quality and high fidelity (speaker similarity 0.86–0.90, best char accuracy) makes it the most attractive "default" engine; Sidon is the more "Adobe-like" studio re-synthesis but changes voice timbre more (0.74–0.80 speaker similarity).
- Resemble Enhance's ear-test win but poor fidelity numbers fits a "pleasant but sometimes re-imagined" generative profile; its 44.1 kHz subset CAcc below the noisy input suggests word-level artefacts on hard inputs.

### Gaps
- No independent blind listening test of RE-USE, Sidon or Resemble Enhance against Adobe Podcast Enhance (v1/v2) was found.
- RE-USE numbers come from NVIDIA's own card; independent replication not found.

## Licences: permissive vs non-commercial vs unclear (code AND weights)

### Takeaway
A fully permissive, redistributable stack exists in late 2026: NemotronLabs RE-USE (OpenMDW-1.1), Sidon v0.1 (MIT/MIT), DeepFilterNet 3 (MIT/Apache), Resemble Enhance (MIT/MIT), ClearerVoice (Apache/Apache), LavaSR (Apache/Apache), nara_wpe (MIT), RNNoise (BSD). Avoid Meta's denoiser, original NVIDIA RE-USE, NeMo SB model, MT-Sidon, Miipher-2 repro (all NC), and treat UVR/RoFormer separation weights as murky.

### Cited Findings
- DeepFilterNet: "Licensed under either of Apache License, Version 2.0 … or MIT" (LICENSE, LICENSE-MIT, LICENSE-APACHE); Core ML card: "Model weights: Apache-2.0 / MIT dual license; CoreML conversion: Apache-2.0." — [DeepFilterNet LICENSE](https://github.com/Rikorose/DeepFilterNet/blob/main/LICENSE); [aufklarer/DeepFilterNet3-CoreML](https://huggingface.co/aufklarer/DeepFilterNet3-CoreML)
- RNNoise COPYING: "Copyright (c) 2007-2017, 2024 Jean-Marc Valin; Copyright (c) 2023 Amazon; Copyright (c) 2017, Mozilla" (BSD-style); model files are downloaded from Xiph servers by autogen.sh. — [xiph/rnnoise COPYING and README](https://github.com/xiph/rnnoise)
- Resemble Enhance: "MIT License, Copyright (c) 2023 Resemble AI"; HF weights card `license: mit`. — [resemble-enhance LICENSE](https://github.com/resemble-ai/resemble-enhance/blob/main/LICENSE); [ResembleAI/resemble-enhance](https://huggingface.co/ResembleAI/resemble-enhance). A search summary claimed a community MLX port of these weights is CC-BY-NC-4.0 — not verified; the upstream weights are MIT.
- Sidon: code "MIT License, Copyright (c) 2025 sarulab-speech"; weights `sarulab-speech/sidon-v0.1` `license: mit`, trained on `google/fleurs-r` and `parler-tts/libritts_r_filtered`, base model `facebook/w2v-bert-2.0`. README warns the optional GENESES `flow-matching` dependency is CC BY-NC 4.0 (not needed for Sidon itself). — [Sidon LICENSE/README](https://github.com/sarulab-speech/Sidon); [sidon-v0.1 card](https://huggingface.co/sarulab-speech/sidon-v0.1)
- Sidon Core ML conversion: `license: mit`. — [aufklarer/Sidon-CoreML](https://huggingface.co/aufklarer/Sidon-CoreML)
- MT-Sidon: `license: cc-by-nc-4.0`; its diarizer weights come from NVIDIA under that model's licence. — [sarulab-speech/MT-Sidon](https://huggingface.co/sarulab-speech/MT-Sidon)
- NemotronLabs RE-USE: `license: openmdw-1.1`, "This model is ready for commercial use." Training data ~2,500 h: DNS5 LibriVox, LibriTTS, CommonVoice 19.0, "Riva Speakers: Internal Dataset", DNS5 AudioSet+FreeSound noise, DNS5 simulated RIRs, MicIRP. — [NVIDIA-NemotronLabs-RE-USE card](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE)
- Original `nvidia/RE-USE` and `nvidia/Real-time_RE-USE`: "released under the NVIDIA One-Way Noncommercial License (NSCLv1)… for research and development only." The RE-USE card itself points to the NemotronLabs release "For the commercially friendly model." — [nvidia/RE-USE](https://huggingface.co/nvidia/RE-USE); [nvidia/Real-time_RE-USE](https://huggingface.co/nvidia/Real-time_RE-USE)
- RE-USE Apple port: "The converted MLX and Core ML models retain OpenMDW-1.1. When redistributing model materials, include the complete model license… The companion SDK code… are Apache-2.0." — [AILogDev/RE-USE-MLX-CoreML](https://huggingface.co/AILogDev/RE-USE-MLX-CoreML); SDK repo LICENSE Apache-2.0 — [Corvelis/RE-USE-MLX-CoreML](https://github.com/Corvelis/RE-USE-MLX-CoreML)
- Meta denoiser repo LICENSE: "Attribution-NonCommercial 4.0 International". Demucs: "MIT License, Copyright (c) Meta Platforms". — [facebookresearch/denoiser](https://github.com/facebookresearch/denoiser/blob/main/LICENSE); [facebookresearch/demucs](https://github.com/facebookresearch/demucs/blob/main/LICENSE)
- VoiceFixer: MIT (template "Copyright (c) [year] [fullname]" left unfilled). — [voicefixer LICENSE](https://github.com/haoheliu/voicefixer/blob/main/LICENSE)
- SGMSE: "MIT License, Copyright (c) 2022 Signal Processing (SP), Universität Hamburg." — [sp-uhh/sgmse](https://github.com/sp-uhh/sgmse/blob/main/LICENSE)
- NVIDIA `se_den_sb_16k_small`: `cc-by-nc-sa-4.0`. — [HF card](https://huggingface.co/nvidia/se_den_sb_16k_small)
- ClearerVoice-Studio: Apache-2.0 code; MossFormer2_SE_48K, FRCRN_SE_16K, MossFormerGAN_SE_16K weights `apache-2.0`; SE_48K card: "trained on large scale datasets inclduing open-sourced and private data." — [ClearerVoice LICENSE](https://github.com/modelscope/ClearerVoice-Studio/blob/main/LICENSE); [MossFormer2_SE_48K](https://huggingface.co/alibabasglab/MossFormer2_SE_48K)
- SpeechBrain MetricGAN+ (VoiceBank), SepFormer DNS4/WHAM 16k: `apache-2.0`. — [metricgan-plus-voicebank](https://huggingface.co/speechbrain/metricgan-plus-voicebank); [sepformer-dns4-16k-enhancement](https://huggingface.co/speechbrain/sepformer-dns4-16k-enhancement)
- LavaSR: "The model and code are licensed under the Apache-2.0 license." NovaSR weights `apache-2.0`. — [YatharthS/LavaSR](https://huggingface.co/YatharthS/LavaSR); [YatharthS/NovaSR](https://huggingface.co/YatharthS/NovaSR)
- AudioSR: weights `audiosr_basic` apache-2.0; repo LICENSE is MIT-style text carrying an unrelated template copyright ("Scott Chacon and others"). — [haoheliu/audiosr_basic](https://huggingface.co/haoheliu/audiosr_basic); [AudioSR LICENSE](https://github.com/haoheliu/versatile_audio_super_resolution/blob/main/LICENSE)
- Apollo: repo LICENSE "Attribution-ShareAlike 4.0 International"; weights `cc-by-sa-4.0`. — [JusperLee/Apollo](https://github.com/JusperLee/Apollo); [HF](https://huggingface.co/JusperLee/Apollo)
- VoiceRestore: code MIT (Stan Kirdey 2024), HF weights `license: mit`. — [skirdey/voicerestore](https://github.com/skirdey/voicerestore); [jadechoghari/VoiceRestore](https://huggingface.co/jadechoghari/VoiceRestore)
- LLaSE-G1 weights `apache-2.0`. — [ASLP-lab/LLaSE-G1](https://huggingface.co/ASLP-lab/LLaSE-G1)
- UNIVERSE++: `line/open-universe` code Apache-2.0; checkpoints pulled from HF. — [line/open-universe](https://github.com/line/open-universe)
- Miipher-2: Sidon paper describes Miipher/Miipher-2 as closed with unavailable data/recipes; community reproduction `Atotti/miipher-2-HuBERT-HiFi-GAN-v0.1` is `cc-by-nc-4.0` and its card admits speaker identity "varies somewhat" (話者性がやや変動する). — [Sidon paper](https://arxiv.org/pdf/2509.17052); [Atotti card](https://huggingface.co/Atotti/miipher-2-HuBERT-HiFi-GAN-v0.1)
- AnyEnhance: the VoiceBridge paper used AnyEnhance's reported numbers "due to a lack of publicly available implementation." — [VoiceBridge arXiv 2509.25275](https://arxiv.org/html/2509.25275v5)
- nara_wpe: "MIT License, Copyright (c) 2018 Communications Engineering Group, Paderborn University." — [fgnt/nara_wpe](https://github.com/fgnt/nara_wpe/blob/master/LICENSE)
- Dereverb RoFormers: `anvuew/dereverb_bs_roformer` and `dereverb_mel_band_roformer` tagged `gpl-3.0`; `Sucial/Dereverb-Echo_Mel_Band_Roformer` `cc-by-nc-sa-4.0`. — [HF search results for "dereverb"](https://huggingface.co/models?search=dereverb)
- UVR6 LICENSE: "This license covers the UVR code only… Models are not part of UVR: each model belongs to its authors, and its license is shown in the Download Center." Code MIT. python-audio-separator MIT; ZFTurbo MSST MIT; KimberleyJSN/melbandroformer HF card `mit`. — [UVR LICENSE](https://github.com/Anjok07/ultimatevocalremovergui/blob/master/LICENSE); [python-audio-separator](https://github.com/nomadkaraoke/python-audio-separator); [ZFTurbo MSST](https://github.com/ZFTurbo/Music-Source-Separation-Training); [KimberleyJSN/melbandroformer](https://huggingface.co/KimberleyJSN/melbandroformer)
- Mirrors assert MIT for UVR MDX-Net weights without an upstream per-file licence, and at least one project reports BS/Mel-RoFormer weights labelled CC-BY-NC-SA-4.0; one 4-stem BS-RoFormer was trained on MUSDB18-HQ (non-commercial research dataset). — [Acapellas/uvr5-models](https://huggingface.co/Acapellas/uvr5-models); [Ryan5453/unblend](https://huggingface.co/Ryan5453/unblend) (third-party claims)
- speech-swift (Swift SDK bundling DFN3, Sidon, HTDemucs): Apache-2.0; but the same SDK also ships TTS models flagged "non-commercial license" (F5-TTS, Higgs, Breeze), so only the needed products should be linked. — [soniqo/speech-swift](https://github.com/soniqo/speech-swift)

### Inferences
- Because the app will be free and open source, NC weights are not automatically fatal, but bundling or auto-downloading them makes the project a redistributor and blocks anyone forking it commercially; with permissive options now equal or better in quality, there is no reason to take NC weights.
- OpenMDW-1.1 is a model-specific licence, not an OSI licence: it permits commercial use but requires shipping the licence text and notices with model materials. It is compatible in practice with an MIT/Apache/GPL app as long as the weights are distributed with their own licence file.
- Training-data reach-through: Sidon's training sets (FLEURS-R is derived from FLEURS, CC-BY-4.0; LibriTTS-R from LibriVox public domain) look clean; RE-USE includes an NVIDIA internal dataset, ClearerVoice includes "private data" – the weight licence is the vendor's grant, but provenance can't be audited.
- A GPL-3.0 app could also use GPL dereverb RoFormer weights; an MIT/Apache app could not without re-licensing.

### Gaps
- Exact text of OpenMDW-1.1 obligations was not read in this pass (link given in the NVIDIA card).
- Licences for VoiceFixer's Zenodo-hosted checkpoints, SGMSE/StoRM checkpoints, UNIVERSE++ HF checkpoints and Microsoft DNS baselines/NSNet2 were not verified.
- Resemble Enhance "v2" or an updated Resemble open model: no evidence found that one exists.

## Converted to Core ML / ONNX / MLX, and practical speed on M-series Macs

### Takeaway
Three permissive engines already run natively in Swift on Apple Silicon: DeepFilterNet 3 (Core ML/ANE, MLX, ONNX; ~0.12–0.24 RTF on M2 Max), Sidon (Core ML, ~110–120× faster than real time), and NemotronLabs RE-USE (MLX + Core ML, RTF ~0.15–0.20 on an M2 Air, but only 16 kHz in the port). Resemble Enhance has no native port and is very slow on CPU.

### Cited Findings
- DeepFilterNet3 Core ML INT8: 2.1M params, 2.2 MB, 48 kHz, 10 ms frames, macOS 14+; PESQ 2.907 / STOI 0.947 vs PyTorch FP32 2.900 / 0.947 on 30 VoiceBank-DEMAND clips; M2 Max: 5 s in 0.65 s (RTF 0.13), 10 s in 1.2 s (0.12), 20 s in 4.8 s (0.24). Swift: `SpeechEnhancer.fromPretrained()`. — [aufklarer/DeepFilterNet3-CoreML](https://huggingface.co/aufklarer/DeepFilterNet3-CoreML)
- Other DFN3 ports on HF: `soniqo/DeepFilterNet3-ONNX` (MIT), `aufklarer/DeepFilterNet3-MLX` (Apache-2.0), `iky1e/DeepFilterNet3-Streaming-CoreML` (Apache-2.0), `iky1e/DeepFilterNet3-MLX` and `DeepFilterNet2-MLX` (MIT). — [HF search "DeepFilterNet"](https://huggingface.co/models?search=DeepFilterNet)
- speech-swift: DFN3 on Core ML (Neural Engine) or MLX (GPU); "Long-form audio above the 60 s single-shot cap is auto-chunked with crossfade"; Sidon via `SpeechRestoration` product; requires macOS 15+, Apple Silicon. — [speech-swift README](https://github.com/soniqo/speech-swift)
- Sidon Core ML: fp16 713 MB / 1.7 GB peak RAM / ~120× RT; int8 407 MB / 1.3 GB / ~110×; predictor on ANE, DAC vocoder on GPU; fixed 10 s window (T = 499) – runtime chunks longer audio; input features at 16 kHz, output 48 kHz. Other ports: `soniqo/Sidon-ONNX` (MIT), Sidon GGUF (MIT). — [aufklarer/Sidon-CoreML](https://huggingface.co/aufklarer/Sidon-CoreML); [HF search "sidon"](https://huggingface.co/models?search=sidon)
- RE-USE Apple port (ReuseKit): input/output "16 kHz, mono"; "Offline, 5-second windows with 5% overlap"; 54 MB assets; median RTF 0.198 (M2 Air MLX), 0.147 (M2 Air Core ML + MLX), 0.095 (iPhone 17 Pro); validated with Xcode 27.2 / Swift 6.4.2. — [AILogDev/RE-USE-MLX-CoreML](https://huggingface.co/AILogDev/RE-USE-MLX-CoreML)
- The upstream NemotronLabs RE-USE supports 8, 16, 22.05, 24, 32, 44.1 and 48 kHz input, with optional bandwidth extension. — [NVIDIA card](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE)
- Resemble Enhance on Apple M5 CPU: 2.5–4 min per 2-minute clip; a 26-minute episode ~1 hour; MPS untested; imports DeepSpeed, which won't build on macOS (needs stub); new PyTorch refuses its 2023 checkpoint without `weights_only=False`. LavaSR on MPS ~15 s per 2-min clip; ClearerVoice under a minute. — [FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)
- LavaSR: "20-80x realtime on CPU." — [YatharthS/LavaSR](https://huggingface.co/YatharthS/LavaSR)

### Inferences
- A 3-minute donor message would take roughly 20–40 s through DFN3 Core ML (at the measured RTF of 0.12–0.24), ~2 s through Sidon Core ML, and ~30–35 s through the RE-USE MLX port on an M2 Air – all acceptable for an offline "Clean" button.
- To use RE-USE at 48 kHz on Mac the app would need to re-export the upstream model at full rate (or run 16 kHz + a BWE stage), which is engineering work the current port has not done.
- The DFN3 Core ML RTF rising from 0.12 to 0.24 as clips lengthen suggests chunking (as speech-swift does) is needed for long files.

### Gaps
- No measured Mac speed for UNIVERSE++, SGMSE+, VoiceFixer or LLaSE-G1 was found.
- No independent listening check that the Core ML / MLX conversions match upstream quality beyond the porters' own numbers.

## Generative vs mask-based risks, and exposing a "strength"/wet-dry control

### Takeaway
Mask/filter models (DeepFilterNet, RNNoise, ClearerVoice SE) cannot invent speech but leave residual noise or "underwater" artefacts and do not repair bandwidth or room tone; generative restorers (Sidon, Resemble Enhance, VoiceFixer, Miipher) produce the Adobe-like studio sound but can alter timbre and words. A strength control is easy for all of them via wet/dry blending, and some expose native knobs (Resemble `lambd`/`tau`, DFN attenuation limit, RE-USE exit-layer in the real-time variant).

### Cited Findings
- Resemble Enhance community script exposes "Optional `lambd` (denoise strength) and `tau` (how creative the restoration is)"; best results at lambd 0.9, tau 0.5. — [podcast-audio-lab README](https://github.com/priyajnvian/podcast-audio-lab)
- Resemble Enhance also has a `--denoise_only` mode (denoiser module without the generative enhancer). — [resemble-enhance README](https://github.com/resemble-ai/resemble-enhance)
- VoiceFixer exposes run modes 0/1/2 with different aggressiveness. — [voicefixer README](https://github.com/haoheliu/voicefixer)
- Fidelity evidence: Resemble Enhance speaker similarity 0.57 and ASR char accuracy 47.22% (noisy input 83.65%) on URGENT 2025 44.1 kHz subset; Sidon speaker sim 0.74; RE-USE 0.86–0.90. — [NVIDIA card](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE)
- Sidon Core ML: speaker cosine ~0.80 after restoration on a single clip; MT-Sidon: "There is no sampling: the same input always gives the same output" (deterministic, but still a resynthesis via vocoder). — [Sidon-CoreML](https://huggingface.co/aufklarer/Sidon-CoreML); [MT-Sidon](https://huggingface.co/sarulab-speech/MT-Sidon)
- Miipher-2 reproduction: noise removal works well but speaker character "varies somewhat". — [Atotti card](https://huggingface.co/Atotti/miipher-2-HuBERT-HiFi-GAN-v0.1)
- RE-USE is described as balancing quality and fidelity per "distortion–perception trade-off theory", aiming to keep "linguistic content, speaker identity, emotion, accent" unchanged; overlapping speech: "trained to preserve the main speaker while suppressing other speakers." Real-time RE-USE exposes `Exit_layer` (3–12) and `look_ahead_frames` (0–2) as quality/latency knobs (NC licence). — [NemotronLabs card](https://huggingface.co/nvidia/NVIDIA-NemotronLabs-RE-USE); [Real-time RE-USE](https://huggingface.co/nvidia/Real-time_RE-USE)
- URGENT 2025: generative approaches "more language-dependent" than discriminative. — [arXiv 2505.23212](https://arxiv.org/abs/2505.23212)
- WPE (DSP) "invents nothing". — [FINDINGS.md](https://github.com/priyajnvian/podcast-audio-lab/blob/main/FINDINGS.md)

### Inferences
- Suggested simple UI: one "Clean-up strength" slider (wet/dry mix between original and model output, time-aligned) plus a three-way "Character" choice: Natural (DFN3 denoise only), Clean (RE-USE), Studio (Sidon restoration) – with boom/EQ, de-ess and loudness as separate DSP toggles. Wet/dry blending of a generative output with the dry signal can cause comb-filtering if the model shifts phase/latency (vocoder resynthesis), so blending is safest with mask models and with RE-USE; for Sidon, blending against a DFN3-denoised signal rather than the raw signal is safer.
- DeepFilterNet's CLI has an attenuation-limit option (`--atten-lim`, in dB) that caps how much noise is removed – a native strength knob; this is from prior knowledge and was not re-verified in this pass.
- For donor messages (names, numbers, amounts), word-level fidelity matters more than "studio" polish, which favours RE-USE or DFN3 as default and Sidon/Resemble as optional.

### Gaps
- No source quantified hallucination rates (inserted/changed words) for Sidon on English voice-over specifically.
- No tested evidence on phase-coherent wet/dry blending for Sidon or RE-USE outputs.
- Apple's built-in Voice Isolation / `AVAudioEngine` voice processing was outside this scope (closed, but free on-device) and is not compared here.
