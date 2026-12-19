# Open-source DSP building blocks and macOS frameworks for a native Mac voice-over recorder + cleaner

Scope: non-AI (DSP) stages, the Apple frameworks that host them, and the licence consequences, for a free, open-source, Mac-only Swift app (macOS 15+/26) that records a solo voice in a treated room and removes background noise and low-end boom. Research date: 19 Dec 2026. Licences below were read directly from each project's LICENSE/COPYING file on GitHub on that date unless noted.

## 1. Recording on macOS (AVAudioEngine / Core Audio, voice processing, Mic Modes)

### Takeaway
Record with AVAudioEngine's input node (or a Core Audio HAL unit) at the device's native rate, ideally 48 kHz, into a 24-bit/32-bit-float file, with voice processing OFF. Apple's Voice Processing I/O and Mic Modes are built for calls: they change gain and colour in ways the app can't fully control. A VO app should detect them and warn the user, not depend on them. Apple does ship one useful built-in: an ML "sound isolation" Audio Unit (`kAudioUnitSubType_AUSoundIsolation`, macOS 13+) that can be applied offline as an optional cleaning step.

### Cited Findings
- `AVAudioInputNode` exposes voice-processing controls: `isVoiceProcessingAGCEnabled`, `isVoiceProcessingBypassed`, `isVoiceProcessingInputMuted` and `voiceProcessingOtherAudioDuckingConfiguration` (all found in Apple's AVAudioInputNode documentation JSON). — [Apple: AVAudioInputNode](https://developer.apple.com/documentation/avfaudio/avaudioinputnode)
- The other-audio ducking configuration is an AVAudioInputNode instance property, available on macOS 14+ (shown in WWDC23 session 10235). — [Apple docs: voiceProcessingOtherAudioDuckingConfiguration](https://developer.apple.com/documentation/avfaudio/avaudioinputnode/voiceprocessingotheraudioduckingconfiguration); [WWDC23 10235](https://developer.apple.com/videos/play/wwdc2023/10235/)
- Developers report that VPIO on macOS lowers gain and changes device volume. One says turning AGC off through `kAUVoiceIOProperty_VoiceProcessingEnableAGC` made no difference. — [Apple Dev Forums 733733](https://developer.apple.com/forums/thread/733733)
- Mozilla documented gain problems caused by using macOS's VoiceProcessingIO unit in bypass mode with AGC off. — [Mozilla Bugzilla 1890426](https://bugzilla.mozilla.org/show_bug.cgi?id=1890426)
- Turning on `setVoiceProcessingEnabled` can change the input channel count (one report: bumped to 5 channels). It can also fail when input and output devices differ (aggregate-device channel mismatch). — [Apple Dev Forums 771530](https://developer.apple.com/forums/thread/771530); [Apple Dev Forums 810129](https://developer.apple.com/forums/thread/810129)
- A forum thread asks whether VPIO ducking can be fully disabled on macOS and calls the minimum setting "not enough for professional audio environments". It has no answer. — [Apple Dev Forums 839831](https://developer.apple.com/forums/thread/839831)
- Mic Modes: `AVCaptureDevice.MicrophoneMode` (macOS 12+) has Standard (standard voice processing), Wide Spectrum (minimal processing) and Voice Isolation (isolates the voice, attenuates other signals). — [Apple: MicrophoneMode](https://developer.apple.com/documentation/avfoundation/avcapturedevice/microphonemode); [Wide Spectrum](https://developer.apple.com/documentation/avfoundation/avcapturedevice/microphonemode/widespectrum)
- An app can open the system Mic Mode picker (`AVCaptureDevice.SystemUserInterface.microphoneModes`) and read `activeMicrophoneMode`. Developers report there is no public API for an app to set the mode itself; the user picks it in system UI. — [Apple: SystemUserInterface.microphoneModes](https://developer.apple.com/documentation/avfoundation/avcapturedevice/systemuserinterface/microphonemodes); [Dev Forums 757948](https://developer.apple.com/forums/thread/757948); [Dev Forums 844448](https://developer.apple.com/forums/thread/844448)
- Apple's Mac user guide describes Mic Modes in Control Centre during apps that use the mic. — [Apple Support: Mic modes on Mac](https://support.apple.com/en-by/guide/mac-help/mchle82b42f0)
- Apple ships an effect subtype `kAudioUnitSubType_AUSoundIsolation`, available on macOS 13.0+ / iOS 16+. It is listed alongside the classic effects in the Effect Audio Unit Subtypes reference. — [Apple: kAudioUnitSubType_AUSoundIsolation](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_ausoundisolation); [Apple: Effect Audio Unit Subtypes](https://developer.apple.com/documentation/audiotoolbox/1584154-effect_audio_unit_subtypes)
- LiveKit's open-source Swift SDK wraps AVAudioEngine voice processing with runtime bypass and AGC toggles, which makes it a reference for handling VPIO from Swift. — [LiveKit Swift audio manager docs](https://www.mintlify.com/livekit/client-sdk-swift/api/audio/audio-manager)

### Inferences
- For VO, voice processing should be **off**. VPIO is a telephony chain (echo cancellation, AGC, ducking, often a lower internal rate). Its uncontrollable gain changes defeat later loudness work, and once its noise suppression is baked in it can't be undone. Record clean and raw, then clean offline where the user controls strength and can A/B against the raw take.
- The same goes for Mic Mode. The app should read `activeMicrophoneMode`. If it is Voice Isolation or Standard on a built-in mic, show a hint ("For best quality choose Wide Spectrum") and a button that opens the system picker. (Inference from the API surface above. Whether Mic Mode applies to USB/XLR interfaces as it does to built-in/AirPods mics isn't documented in what I found.)
- `AUSoundIsolation` is a free, offline, on-device, Apple-supplied "voice isolation" stage. It costs no third-party licence (a system framework, so no GPL/MIT question arises) and can run in an `AVAudioEngine` manual-rendering (offline) graph as one optional "AI clean" strength level. Its parameters, quality against Adobe Podcast, and whether it is the same model as Voice Isolation are **not** documented in what I found. Benchmark it.
- Standard recording plumbing (from general Apple API knowledge; verify against current docs): `AVAudioEngine.inputNode.installTap` → write with `AVAudioFile` (CAF/WAV, PCM Float32 or Int24). Pick devices via Core Audio HAL (`kAudioHardwarePropertyDevices`, then set `kAudioOutputUnitProperty_CurrentDevice` on the input node's `audioUnit`), because on macOS AVAudioEngine follows the system default input unless the HAL unit is retargeted. For metering, compute RMS/peak per tap buffer with vDSP (`vDSP_rmsqv`, `vDSP_maxmgv`). `AVAudioRecorder` is simpler but gives less control over device and metering.
- Open-source code to learn from: Audacity and Tenacity record through PortAudio (C++), not Swift. AudioKit's `NodeRecorder` and `AudioEngine.InputNode` are MIT-licensed Swift references (see §6).

### Gaps
- No primary Apple doc found that says what DSP Voice Isolation runs, or whether `AUSoundIsolation` is the same model.
- Not verified: whether Mic Mode processing is applied to third-party USB interfaces on macOS 26.
- No maintained, open-source, Swift-native "Ferrite-like" Mac recorder turned up in this pass.

## 2. De-boom / proximity effect / room boom

### Takeaway
A treated room with a "boom" calls for a chain of a steep high-pass (≈70–90 Hz), a broad low-shelf or bell cut around 120–250 Hz, and, for the best result, a **dynamic** low-mid EQ or a low-band of a multiband compressor that only cuts when the boom builds up (plosives, louder syllables, proximity). All of this can be built on Apple's built-in AUs or Accelerate biquads with no licence cost. "Match EQ to a reference voice" (Auphonic/Adobe-like tonal balance) exists in open source only as GPL code (Matchering) or as ideas to reimplement.

### Cited Findings
- Apple built-in effect AUs available to any Mac app: `HighPassFilter`, `LowShelfFilter`, `HighShelfFilter`, `ParametricEQ`, `NBandEQ`, `DynamicsProcessor`, `PeakLimiter`, `BandPassFilter`, `LowPassFilter`, `Delay`, `Distortion`, `Reverb2`, `SampleDelay`, `AUiPodEQ`, `AUSoundIsolation`. — [Apple: Effect Audio Unit Subtypes](https://developer.apple.com/documentation/audiotoolbox/1584154-effect_audio_unit_subtypes)
- `kAudioUnitSubType_MultiBandCompressor` is macOS-only: "An audio unit that provides four-bands of dynamic compression or expansion." — [Apple: kAudioUnitSubType_MultiBandCompressor](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_multibandcompressor)
- AVFAudio wraps these: `AVAudioUnitEQ` (multiband equaliser) and `AVAudioUnitEffect` (any effect AU by component description). — [Apple: Audio units (AVFAudio)](https://developer.apple.com/documentation/avfaudio/audio-units)
- ffmpeg has `adynamicequalizer` (dynamic EQ) and `acompressor` (threshold/ratio/attack/release/knee/makeup). These are useful as reference algorithms. — [FFmpeg filters documentation](https://ffmpeg.org/ffmpeg-filters.html)
- **Matchering** (reference-matching EQ, loudness and limiting) is **GPL-3.0**, read from its LICENSE file. An August 2026 tracker calls activity slowing (10 commits in 12 months). — [sergree/matchering LICENSE](https://github.com/sergree/matchering/blob/master/LICENSE); [ideaproof.io](https://ideaproof.io/open-source/project/matchering)
- Open-source plugin suites with dynamic EQ / multiband tools, and their licences:
  - **LSP Plugins**: README says "Licensed under the terms of GNU Lesser Public License v3 (LGPLv3)". The repo's COPYING file holds the GPLv3 text, as LGPLv3 requires (LGPL is an add-on to GPL). Formats: CLAP, LADSPA, LV2, VST2, VST3, standalone; Linux-first ("fill the lack of good and useful plugins under the GNU/Linux platform"). — [lsp-plugins README](https://github.com/lsp-plugins/lsp-plugins)
  - **Airwindows**: MIT (© 2018 Chris Johnson). Hundreds of small, readable C++ effects (EQs, compressors, de-essers, de-clickers). — [airwindows LICENSE](https://github.com/airwindows/airwindows/blob/master/LICENSE)
  - **Calf Studio Gear**: LGPL-2.1 (COPYING). — [calf COPYING](https://github.com/calf-studio-gear/calf/blob/master/COPYING)
  - **ZamAudio zam-plugins**: GPL-2.0 (COPYING). — [zam-plugins COPYING](https://github.com/zamaudio/zam-plugins/blob/master/COPYING)
- **Auphonic** publishes loudness-target guidance for podcasts and mobile (Auphonic itself is a closed, commercial service). — [Auphonic blog: loudness targets](https://us.auphonic.com/blog/2013/01/07/loudness-targets-mobile-audio-podcasts-radio-tv/)

### Inferences
- Cleanest licence path for de-boom: write it natively (biquads via `vDSP_biquad` / `vDSP.Biquad`, or Apple's `NBandEQ` + `MultiBandCompressor` AUs) and port small MIT Airwindows algorithms where useful. A "Boom reduction" slider can map to HPF corner + low-shelf depth + dynamic-band threshold.
- "Auto-EQ to a target voice curve" can be written from scratch with no GPL code: measure a long-term average spectrum (vDSP FFT, 1/3-octave smoothing) and compare it to a target speech curve. Then fit a few constrained EQ bands, capped at e.g. ±6 dB. The idea isn't copyrightable. Matchering's code is GPL-3.0 and can only be copied if the app is GPLv3.
- TDR Nova (popular free dynamic EQ) is freeware, **not** open source (stated in the brief; not re-verified), so it can't be bundled.
- LSP is LGPLv3 but its DSP lives in its own C++ libraries (lsp-dsp-lib etc.), Linux-centric. Linking it dynamically into an MIT app is legal under LGPL with relinking obligations. Static linking into a signed, notarised app bundle complicates the "user can relink" requirement, so it is easier to treat LSP as a reference than a dependency.

### Gaps
- x42-plugins licence couldn't be read (repo layout gave 404 on COPYING/README). It is commonly GPL-2.0+, but **unverified**.
- No open-source, permissively licensed "auto tonal-balance for speech" implementation found.

## 3. De-plosive, de-ess, mouth de-click

### Takeaway
Permissive options exist for all three. De-ess = a split-band or dynamic-EQ compressor on ~5–9 kHz (Airwindows MIT de-essers; ffmpeg `deesser` as reference). De-plosive = a dynamic low-band (≈<150 Hz) gain reduction triggered by short LF bursts, essentially the same machinery as de-boom. Mouth de-click = impulse detection + AR interpolation (ffmpeg `adeclick` algorithm; Airwindows has declickers). None of these needs AI for "good"; true "iZotope-level" mouth de-click is harder.

### Cited Findings
- ffmpeg `deesser`: "Apply de-essing to the audio samples", with `i` (trigger intensity 0–1), `m` (ducking amount on treble, default 0.5) and `f` (how much original frequency content to keep). — [FFmpeg filters: deesser](https://ffmpeg.org/ffmpeg-filters.html#deesser)
- ffmpeg `adeclick` removes impulsive clicks by replacing affected samples with interpolated ones, using autoregressive modelling. — [FFmpeg filters: adeclick](https://ffmpeg.org/ffmpeg-filters.html#adeclick)
- ffmpeg `agate`: "A gate is mainly used to reduce lower parts of a signal… reduces disturbing noise between useful signals." — [FFmpeg filters: agate](https://ffmpeg.org/ffmpeg-filters.html#agate)
- Airwindows (MIT) is a permissive source for de-esser/declicker DSP. — [airwindows LICENSE](https://github.com/airwindows/airwindows/blob/master/LICENSE)
- Apple's `DynamicsProcessor` and `MultiBandCompressor` AUs can drive band-limited compression (split-band de-essing, low-band de-plosive). — [Apple: Effect Audio Unit Subtypes](https://developer.apple.com/documentation/audiotoolbox/1584154-effect_audio_unit_subtypes); [Apple: MultiBandCompressor](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_multibandcompressor)

### Inferences
- ffmpeg's individual filter sources (deesser, adeclick, adynamicequalizer) are mostly LGPL-2.1+, but some ffmpeg filters are GPL-only. Check the header of each file before porting (see §4/§7).
- Run de-plosive before compression and de-ess after EQ/compression (standard chain order), so compression doesn't exaggerate sibilance.

### Gaps
- No open-source mouth de-click verified as matching iZotope RX "Mouth De-click". Quality needs listening tests.
- Did not verify the licence header of each individual ffmpeg filter file.

## 4. Loudness measurement, normalisation and true-peak limiting

### Takeaway
Measure with **libebur128 (MIT)**, which gives integrated LUFS, LRA and true-peak. Apply a static gain to target, then a look-ahead true-peak limiter (Apple `PeakLimiter` AU, or a custom oversampled limiter) to −1 dBTP. Default target −16 LUFS integrated / −1 dBTP for podcast and donor-message delivery, with presets for −14 (streaming/social), −19 / −18 (speech-only / mono / AES speech) and −23 (EBU broadcast). ffmpeg `loudnorm` two-pass is the reference algorithm but isn't needed when you have libebur128.

### Cited Findings
- **libebur128**: MIT licence ("Copyright (c) 2011 Jan Kokemüller. Permission is hereby granted, free of charge…"). — [libebur128 COPYING](https://github.com/jiixyj/libebur128/blob/master/COPYING)
- ffmpeg `loudnorm`: "EBU R128 loudness normalization. Includes both dynamic and linear normalization modes. Support for both single pass … and double pass (files) modes. This algorithm can target IL, LRA, and maximum true peak. In dynamic mode, to accurately detect true peaks, the audio stream will be upsampled to 192 kHz." Defaults: I = −24.0, LRA = 7.0, TP = −2.0. — [FFmpeg filters: loudnorm](https://ffmpeg.org/ffmpeg-filters.html#loudnorm)
- `loudnorm` linear mode needs `measured_I`, `measured_LRA`, `measured_TP` and `measured_thresh` from a first pass. It reverts to dynamic mode if target LRA < source LRA or the gain change would breach the target TP. — [FFmpeg filters: loudnorm](https://ffmpeg.org/ffmpeg-filters.html#loudnorm)
- ffmpeg also offers `speechnorm` (a half-cycle speech normaliser), `dynaudnorm` and `alimiter` (a look-ahead limiter "prevents an input signal from rising over a desired threshold"). — [FFmpeg filters](https://ffmpeg.org/ffmpeg-filters.html)
- Apple ships `kAudioUnitSubType_PeakLimiter`. — [Apple: Effect Audio Unit Subtypes](https://developer.apple.com/documentation/audiotoolbox/1584154-effect_audio_unit_subtypes)
- Apple Podcasts guidance (as cited by Auphonic from Apple's authoring best practices): about −16 LUFS ±1 LU, true peak not above −1 dBTP. Apple's current audio-requirements page justifies the true-peak headroom by noting that "compression algorithms might clip" otherwise. — [Apple Podcasts: Audio requirements](https://podcasters.apple.com/support/audio-requirements); [Auphonic](https://us.auphonic.com/blog/2013/01/07/loudness-targets-mobile-audio-podcasts-radio-tv/)
- Spotify is commonly cited at −14 LUFS. Most podcasts use Apple's −16. — [Descript: podcast loudness standard](https://www.descript.com/blog/article/podcast-loudness-standard-getting-the-right-volume); [Podnews LUFS FAQ](https://podnews.net/article/lufs-lkfs-for-podcasters)
- A secondary source lists AES TD1008 streaming targets as speech −18 LUFS / −1 dBTP and music −16 LUFS / −1 dBTP. **Not verified against the AES document.** — [forasoft: LUFS targets 2026](https://www.forasoft.com/learn/audio-for-video/articles-audio/lufs-targets-per-platform-2026)

### Inferences
- Pipeline: (1) process EQ/dynamics; (2) libebur128 measures integrated loudness and true peak; (3) apply gain = target − measured; (4) true-peak limit at −1 dBTP with 4× oversampled detection; (5) re-measure and iterate once if needed. This is the two-pass "linear" approach without pulling in ffmpeg.
- Apple's `PeakLimiter` is a sample-peak limiter as far as public docs show. True-peak safety needs oversampled detection (libebur128's true-peak mode measures; a custom limiter or 4× oversampling around the AU enforces).
- Donor voice messages are often played on phones and in email or social. Offer "Standard (−16)" as default and "Loud (−14)" for social-media video.

### Gaps
- Didn't confirm whether Apple's PeakLimiter AU does true-peak (inter-sample) detection.
- TD1008 speech target (−18) unverified from primary source.

## 5. Classic (non-ML) noise reduction, gating and dereverb

### Takeaway
For steady background noise (HVAC, fans, computer hum), use spectral subtraction / Wiener-style noise reduction with a learned noise profile from room tone. Audacity's implementation is GPL; speexdsp's preprocessor (BSD) and WebRTC APM's noise suppressor (BSD) are permissive. Use a downward expander/gate (not a hard gate) between phrases. For dereverb, WPE (nara_wpe, MIT, Python/NumPy) is the reference algorithm. It can be ported to Swift/vDSP, but for a treated room it is low priority. RNNoise (BSD) and DeepFilterNet (MIT/Apache) are small ML denoisers with permissive licences that sit between DSP and the "AI" tier.

### Cited Findings
- **speexdsp**: BSD-style licence (Xiph.org, Jean-Marc Valin, CSIRO, et al.: "Redistribution and use in source and binary forms, with or without modification, are permitted…"). Includes the preprocessor (denoise, AGC, VAD) and resampler. — [speexdsp COPYING](https://github.com/xiph/speexdsp/blob/master/COPYING)
- **WebRTC audio processing** (the standalone freedesktop/PulseAudio extraction of WebRTC APM: noise suppression, AGC, high-pass, AEC): BSD 3-clause "Copyright (c) 2011, Google Inc." — [webrtc-audio-processing COPYING (freedesktop GitLab)](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing/-/blob/master/COPYING)
- **RNNoise**: BSD-style (© Jean-Marc Valin 2007–2017, 2024; Amazon 2023; Mozilla 2017; Xiph.Org). — [rnnoise COPYING](https://github.com/xiph/rnnoise/blob/main/COPYING)
- The widely used RNNoise VST/LV2/AU wrapper `werman/noise-suppression-for-voice` is **GPLv3**, even though RNNoise itself is BSD. Use RNNoise directly, not this wrapper, in a permissive app. — [noise-suppression-for-voice LICENSE](https://github.com/werman/noise-suppression-for-voice/blob/master/LICENSE)
- ffmpeg `arnndn` "Reduce[s] noise from speech using Recurrent Neural Networks" (RNNoise-format models) with a `mix` control. `afftdn` is FFT denoise with noise-reduction amount, noise floor and noise type. `anlmdn` uses Non-Local Means. — [FFmpeg filters](https://ffmpeg.org/ffmpeg-filters.html)
- **DeepFilterNet** ships a LICENSE-MIT (© 2021 Hendrik Schröter); the repo is dual MIT/Apache. — [DeepFilterNet LICENSE-MIT](https://github.com/Rikorose/DeepFilterNet/blob/main/LICENSE-MIT)
- **Audacity**: "Audacity is released under the GNU General Public License version 3 (GPLv3)… many source files are available under GPL version 2 (GPLv2) or (at your option) any later version." Its spectral noise reduction is therefore GPL. — [Audacity LICENSE.txt](https://github.com/audacity/audacity/blob/master/LICENSE.txt)
- **nara_wpe** (Weighted Prediction Error dereverberation): MIT, © 2018 Communications Engineering Group, Paderborn University. — [nara_wpe LICENSE](https://github.com/fgnt/nara_wpe/blob/master/LICENSE)

### Inferences
- Best permissive classic NR for this use case: a custom STFT Wiener/spectral-gating denoiser in Swift + vDSP, with the noise profile learned from a 2–3 s "room tone" capture the app prompts for before each take (a good UX hook). WebRTC NS and speexdsp are real-time, call-oriented, and a bit "underwatery" at high strength. They make fine fallbacks or low-strength options but probably won't reach the Adobe-Podcast bar.
- For the "boom + noise" brief, ML enhancement (RNNoise / DeepFilterNet / Apple `AUSoundIsolation`) will likely beat classic DSP on noise. The DSP chain (EQ, de-ess, compression, loudness) still does the tonal work. Other researchers cover ML; the licence path for these models is permissive.
- sox `noisered` (spectral subtraction): sox is commonly described as GPL/LGPL mixed. **Not verified in this pass**, so treat as reference only.

### Gaps
- sox licence not re-verified.
- No measured quality comparison of WebRTC NS vs speexdsp vs Audacity NR on VO found.

## 6. Frameworks to host/run DSP and models from Swift

### Takeaway
Best permissive stack: **AVAudioEngine (system) + Accelerate/vDSP (system) + AudioKit/SoundpipeAudioKit (MIT)** for graph, recording and DSP nodes, with small C/C++ libraries (libebur128 MIT, RNNoise BSD, WebRTC APM BSD) via SwiftPM C targets. For ML, use Core ML (system), ONNX Runtime (MIT, CoreML EP) or MLX Swift (MIT). Avoid JUCE (AGPLv3 or commercial) and Cmajor (GPLv3 or commercial) unless the app is GPL/AGPL. Faust is usable: the compiler is now **LGPL-2.1+**, and generated code takes the licence of your .dsp sources and the libraries/architecture files used.

### Cited Findings
- **AudioKit**: MIT, © 2016 Aurelius Prochazka. — [AudioKit LICENSE](https://github.com/AudioKit/AudioKit/blob/main/LICENSE)
- **SoundpipeAudioKit**: MIT, © 2021 AudioKit. — [SoundpipeAudioKit LICENSE](https://github.com/AudioKit/SoundpipeAudioKit/blob/main/LICENSE)
- **JUCE**: "The JUCE Framework modules are dual-licensed under the AGPLv3 and the commercial JUCE licence". The LICENSE file now references the **JUCE 9** EULA. — [JUCE LICENSE.md](https://github.com/juce-framework/JUCE/blob/master/LICENSE.md)
- JUCE commercial tiers reported at JUCE 8 launch: Starter free (revenue-capped, reported $20k), Indie $800, Pro $3,500. The splash-screen requirement was removed. (Secondary/forum sources; not re-verified against the JUCE 9 EULA.) — [Sound On Sound](https://www.soundonsound.com/news/juce-8-development-platform-released); [JUCE forum](https://forum.juce.com/t/do-i-need-the-starter-or-indie-licence/69021)
- **Cmajor**: dual GPLv3 / commercial. "If you fully comply with the terms of the GPLv3 (or later) then you can use Cmajor without needing to contact us." Revenue-tiered commercial licences. — [Cmajor licence docs](https://cmajor.dev/docs/Licence); [Cmajor licence terms](https://cmajor.dev/docs/CmajorLicenceTerms)
- **Faust**: COPYING.txt (compiler v2.98.0) says it is licensed under the "GNU Lesser General Public License … version 2.1 … or (at your option) any later version". — [Faust COPYING.txt](https://github.com/grame-cncm/faust/blob/master-dev/COPYING.txt)
- Faust FAQ: "The license of the code generated by the Faust compiler depends only on the licenses of the input files." Architecture files carry GPL/LGPL "with FAUST exception", which allows "a larger work that contains this FAUST architecture section … under terms of your choice, so long as this FAUST architecture section is not modified." — [Faust FAQ](https://faustdoc.grame.fr/manual/faq); [Debian faust copyright](https://metadata.ftp-master.debian.org/changelogs/main/f/faust/stable_copyright)
- **MLX Swift**: MIT, © 2023 ml-explore. — [mlx-swift LICENSE](https://github.com/ml-explore/mlx-swift/blob/main/LICENSE)
- **ONNX Runtime**: MIT, © Microsoft. — [onnxruntime LICENSE](https://github.com/microsoft/onnxruntime/blob/main/LICENSE)
- Apple's AVFAudio lets `AVAudioUnitEffect` host any effect AU, including custom AUv3s, inside AVAudioEngine. — [Apple: Audio units](https://developer.apple.com/documentation/avfaudio/audio-units); [Apple: Creating custom audio effects](https://developer.apple.com/documentation/avfaudio/creating-custom-audio-effects)

### Inferences
- Recommended architecture: offline processing in `AVAudioEngine.enableManualRenderingMode(.offline, …)`, chaining Apple AUs (HPF → NBandEQ → MultiBandCompressor/DynamicsProcessor → PeakLimiter) plus custom AUv3 or AudioKit nodes for de-ess, dynamic EQ and denoise. This runs faster than real time and gives deterministic renders for an A/B "before/after" toggle.
- Write custom DSP in C/C++ (portable, ports cleanly from Airwindows/ffmpeg references) wrapped as SwiftPM C targets, or in Swift with vDSP. Faust is attractive for prototyping filters and compressors. Generated C++ is free of compiler licence restrictions; check faustlibraries function headers (many MIT/STK-4.3, some LGPL with exception).
- Embedding Python (for nara_wpe, Matchering, DeepFilterNet's Python tooling) bloats the bundle, complicates notarisation (every .so must be signed) and adds a GPL risk via Matchering. Port algorithms to Swift/C, or convert models to Core ML/ONNX, instead.

### Gaps
- Didn't read the faustlibraries per-file licence headers (README fetch returned nothing).
- JUCE 9 EULA specifics (thresholds) not read.

## 7. Licence compatibility and distribution (GPLv3 vs MIT/Apache; App Store; notarisation; Sparkle; Homebrew)

### Takeaway
Choose the licence first. **MIT/Apache app**: may include MIT/BSD/Apache components (AudioKit, libebur128, Airwindows, RNNoise, speexdsp, WebRTC APM, DeepFilterNet, ONNX Runtime, MLX, Sparkle, nara_wpe port) and, with care, LGPL dynamic libraries (Calf, LSP, an LGPL ffmpeg build). It must exclude GPL code (Matchering, Audacity NR, ZamAudio, the werman RNNoise wrapper, Tenacity, OpenVINO-Audacity plugins) and AGPL code (JUCE-open, Audapolis). **GPLv3 app**: may include all of the above except GPLv2-only code (ZamAudio, Tenacity core) and, practically, AGPL JUCE unless you accept AGPL. A GPL app should be distributed as a notarised direct download (DMG + Sparkle + Homebrew cask), not the Mac App Store. Either way, notarisation is now effectively mandatory, because Homebrew disables casks that fail Gatekeeper from September 2026.

### Cited Findings
- GPL-3.0: Matchering, Intel OpenVINO-Audacity plugins ("License: GPL v3" badge + GPLv3 LICENSE.txt), werman/noise-suppression-for-voice, LSP's COPYING (but LSP is LGPLv3 per README). — [Matchering](https://github.com/sergree/matchering/blob/master/LICENSE); [openvino-plugins-ai-audacity](https://github.com/intel/openvino-plugins-ai-audacity); [noise-suppression-for-voice](https://github.com/werman/noise-suppression-for-voice/blob/master/LICENSE)
- GPL-2: Tenacity ("distributed under the terms of the GNU GPL Version 2… except code in the lib-src directory"); zam-plugins (GPLv2 COPYING). — [Tenacity LICENSE.txt](https://github.com/tenacityteam/tenacity/blob/main/LICENSE.txt); [zam-plugins](https://github.com/zamaudio/zam-plugins/blob/master/COPYING)
- AGPL-3.0: Audapolis (LICENSE is the GNU AGPL v3); JUCE open-source option. — [audapolis LICENSE](https://github.com/audapolis/audapolis/blob/main/LICENSE); [JUCE LICENSE.md](https://github.com/juce-framework/JUCE/blob/master/LICENSE.md)
- **Sparkle** (auto-update framework): MIT-style permissive licence (© 2006–2013 Andy Matuschak and others; "Permission is hereby granted, free of charge…"). — [Sparkle LICENSE](https://github.com/sparkle-project/Sparkle/blob/2.x/LICENSE)
- **GPL vs App Store**: in 2010–11 the FSF argued App Store usage rules add restrictions the GPL forbids, and Apple removed VLC in January 2011 after a VLC developer complained. VideoLAN later relicensed and VLC returned in 2013. The question was never tested in court, and I found no 2025–26 authoritative update. — [Engadget 2011](https://www.engadget.com/2011-01-09-the-gpl-the-app-store-and-you.html); [Computerworld](https://www.computerworld.com/article/1347653/gplv2-blocks-vlc-from-apple-s-app-store.html); [Slashdot 2013](https://news.slashdot.org/story/13/07/18/1943202/vlc-for-ios-returns-on-july-19-rewritten-and-fully-open-sourced)
- **Homebrew**: 5.0.0 (Nov 2025) deprecated casks that fail Gatekeeper checks. The 6.0.0 release (June 2026) says they "remain on track to be disabled in September 2026". The `--no-quarantine` flag is deprecated. — [Homebrew 5.0.0](https://brew.sh/2025/11/12/homebrew-5.0.0); [Homebrew 6.0.0](https://brew.sh/2026/06/11/homebrew-6.0.0/); [Workbrew](https://workbrew.com/blog/what-homebrew-5-0-0-means-for-your-mac-fleet)

### Inferences
- **The main compromise to flag to the user.** Permissive (MIT) keeps every distribution door open (App Store, direct, others can reuse code) but rules out copying GPL code like Matchering or Audacity NR. Each must be reimplemented from the published idea. GPLv3 allows copying more existing open-source DSP but practically rules out the Mac App Store and stops others embedding your code in closed apps. Since all the essential pieces (libebur128, AudioKit, Airwindows, RNNoise, WebRTC APM, DeepFilterNet, Apple AUs) are permissive, **MIT or Apache-2.0 is the recommended app licence**. Apache-2.0 adds an explicit patent grant.
- LGPL inside a signed, notarised bundle: ship LGPL code only as a separate dynamic library/framework, provide its source, and document how a user could replace it (re-signing is on them). Avoid LGPL deps entirely if possible. ffmpeg can be built LGPL-only (without `--enable-gpl`), but its native decoders aren't needed when AVFoundation handles WAV/AIFF/M4A/AAC export.
- Distribution plan: Developer ID-signed + notarised DMG on GitHub Releases, Sparkle 2 (EdDSA-signed appcast) for updates, Homebrew cask. That needs a paid Apple Developer Program membership ($99/yr) even for a free app (well known; not re-cited here). Export: AVAudioFile/AVAssetWriter gives WAV 24-bit, AAC/M4A, ALAC with no licence burden. MP3 encoding would need LAME (LGPL), so skip it or make it optional.

### Gaps
- No current (2025–26) authoritative statement on whether Apple's Mac App Store terms still conflict with GPLv3.
- Didn't verify Apple Developer Program fee or notarisation policy changes for macOS 26 in this pass.

## 8. Existing open-source apps combining recording + cleanup (what to learn from)

### Takeaway
No open-source Mac app matches "record → one-click Adobe-Podcast-grade clean" in a native, simple UI. Audacity/Tenacity have every tool but are manual, GPL and non-native. Intel's OpenVINO plugins add ML noise suppression and Whisper to Audacity under GPLv3, but are Intel/Windows-centric. Audapolis (AGPL) is a transcript-based editor, not a cleaner. The RNNoise wrapper plugins are real-time call denoisers. That leaves a clear gap for a native, simple, permissive app.

### Cited Findings
- Audacity: GPLv3 (with GPLv2+ files), full manual toolset incl. spectral noise reduction. — [Audacity LICENSE.txt](https://github.com/audacity/audacity/blob/master/LICENSE.txt)
- Tenacity (Audacity fork): GPLv2. — [Tenacity LICENSE.txt](https://github.com/tenacityteam/tenacity/blob/main/LICENSE.txt)
- OpenVINO AI plugins for Audacity (Intel): GPLv3. — [intel/openvino-plugins-ai-audacity](https://github.com/intel/openvino-plugins-ai-audacity)
- Audapolis: AGPLv3. — [audapolis LICENSE](https://github.com/audapolis/audapolis/blob/main/LICENSE)
- werman noise-suppression-for-voice (RNNoise as VST/LV2/AU/LADSPA): GPLv3. — [noise-suppression-for-voice](https://github.com/werman/noise-suppression-for-voice/blob/master/LICENSE)

### Inferences
- Lessons: (a) Audacity's Noise Reduction "Get profile" step is a proven UX; automate it with a prompted room-tone capture. (b) Real-time RNNoise plugins show ML denoise can run cheaply on CPU. (c) The thing users like about Adobe Podcast / Auphonic is a single "Enhance" with a strength slider plus a few toggles. Mirror that: a Strength slider (Light / Standard / Strong), toggles for Reduce boom, Reduce noise, Tame "s" sounds, and a Loudness target picker, all running a fixed, well-ordered DSP chain.
- Suggested default chain for this user (treated room, background noise, boom): HPF 80 Hz (12–18 dB/oct) → denoise (ML or spectral, strength-mapped) → de-plosive (dynamic <150 Hz) → static low-shelf / bell −2…−6 dB at ~150–250 Hz + dynamic low-mid band → gentle compression (2:1–3:1, ~3–6 dB GR) → de-ess (5–9 kHz split-band) → optional presence/air shelf → loudness gain to target (libebur128) → true-peak limit −1 dBTP → export 48 kHz/24-bit WAV + AAC.

### Gaps
- OBS Studio's built-in noise suppression (RNNoise / speexdsp / NVIDIA) licence and implementation details not checked in this pass (OBS is commonly GPL-2.0+).
- Didn't check whether Levelator (historical free leveller from The Conversations Network) was ever open-sourced. My understanding is it was freeware, not OSS; unverified.
- No maintained open-source native Swift Mac "voice-over recorder + cleaner" found. Other researchers may cover GUI-wrapper projects for ML models (Resemble Enhance, etc.).
