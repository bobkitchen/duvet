# Commercial speech-cleaning apps and their technology (as of December 2026)

Researched on 19 December 2026. Most of the comparison material comes from vendor blogs or SEO review sites, and each is flagged as such where it is cited. I found no neutral, panel-based blind listening test that covers Adobe, iZotope, Auphonic, Descript and the rest together.

## 1. Adobe Podcast Enhance Speech: how it works, v1 vs v2, controls, artefacts

### Takeaway
Enhance Speech is generally understood to be generative: it re-creates the voice rather than filtering the recording. Adobe has not published the product's architecture. The closest public lineage is Adobe Research's HiFi-GAN and HiFi-GAN-2 papers. Version 2 (Nov 2024) adds a "Sound Lift" model with a strength slider on the Premium tier. Its known failure mode is hallucination: wrong or invented words, accent drift, and a slight lisp on very muffled input.

### Cited Findings
- Launched December 2022 as a free web beta (registration required). It accepts MP3/WAV up to 1 hour and 1 GB, with an A/B toggle between original and enhanced. Enhance Speech was added to a Premiere Pro beta in Sept 2023, running locally — [Wikipedia: Adobe Enhanced Speech](https://en.wikipedia.org/wiki/Adobe_Enhanced_Speech)
- Wikipedia describes the process as ML that separates speech from background, filters noise and artefacts, adjusts pitch and volume, and normalises. No architecture is named. Known limits: it doesn't work on singing, and very muffled sources can produce "a slight lisp" — [Wikipedia](https://en.wikipedia.org/wiki/Adobe_Enhanced_Speech)
- Adobe announced v2 on 20 Nov 2024. The strength slider is "powered by our Sound Lift AI model" and balances speech clarity against ambient noise. V2 removes noise, reverb and music and lifts soft recordings. Users report a warmer sound and fewer robotic artefacts than v1. Others say v2 sounds artificial or over-processed at high strength — [Adobe Community: Enhance Speech v2 is here](https://community.adobe.com/t5/adobe-podcast-discussions/enhance-speech-v2-is-here/m-p/15023303)
- Forum posts say the v2 slider was broken in early 2025 and fixed around 25 Feb 2025. An Adobe community manager said v2 would "eventually" come to Premiere, with no timeline — [Adobe Community thread](https://community.adobe.com/t5/adobe-podcast-discussions/enhance-speech-v2-is-here/m-p/15023303); also [Cleanvoice blog](https://cleanvoice.ai/blog/adobe-podcast-enhance-speech/) (competitor)
- The strength slider is reported to be Premium-only. Blogs suggest 30–50% or 60–80% rather than 100% (blog claims, not Adobe guidance) — [audioforgepro](https://audioforgepro.com/blog/adobe-podcast-enhance-vs-krisp); [Diffio: Is Adobe Podcast free](https://diffio.ai/adobe-podcast-enhance-speech/) (competitor)
- **Adobe Research lineage.** HiFi-GAN (Su, Jin, Finkelstein, Interspeech 2020) does denoising and dereverberation with a feed-forward WaveNet trained against multi-scale adversarial discriminators in the time and time-frequency domains — [arXiv 2006.05694](https://arxiv.org/pdf/2006.05694); [Adobe Research](https://research.adobe.com/publication/hifi-gan-high-fidelity-denoising-and-dereverberation-based-on-speech-deep-features-in-adversarial-networks)
- **HiFi-GAN-2** (WASPAA 2021, "studio-quality speech enhancement") works in three stages. A recurrent net predicts clean MFCC-style acoustic features, a WaveNet generates 16 kHz clean speech conditioned on them, and a pre-trained bandwidth-extension net outputs 48 kHz. It was trained on studio speech with simulated noise, reverb **and EQ** distortions, which is relevant to "boom". Listening tests approached studio quality — [Adobe Research](https://research.adobe.com/publication/hifi-gan-2-studio-quality-speech-enhancement-via-generative-adversarial-networks-conditioned-on-acoustic-features); [Princeton PDF](https://www.cs.princeton.edu/gfx/pubs/Su_2021_HSS/Su-HiFi-GAN-2-WASPAA-2021.pdf)
- **Hallucinations reported in Adobe forums** (as relayed by a competitor blog, Crele, Sept/Oct 2026): random added words, voices generated in gaps, "park" → "farch", changed accent, and Spanish rendered as an unrecognisable language. Crele also heard leaked background noise and a "metallic edge" from v2. Crele argues the tool is generative because "a filter can only remove sound" — [Crele](https://www.crele.co/blog/adobe-podcast-enhance-alternatives) (vendor, conflict of interest)
- Reviewers report artefacts with extremely noisy input, several voices on one track, and rapid speech, appearing sooner on higher-pitched voices — [AI Pro Verdict](https://www.aiproverdict.com/reviews/adobe-podcast); [The Podcast Consultant](https://thepodcastconsultant.com/blog/adobe-podcast-enhance)
- An academic paper (PASE, arXiv Nov 2025) uses Adobe Enhance Speech V2 as a commercial baseline in a study of *low-hallucination* generative speech enhancement. This shows researchers treat it as a hallucination-prone generative system — [arXiv 2511.13300](https://arxiv.org/pdf/2511.13300)

### Inferences
- The likely recipe behind Adobe-class output: (a) predict clean-speech features robust to noise, reverb and EQ, (b) regenerate the waveform with a neural vocoder, (c) extend bandwidth to 48 kHz, then normalise. This is consistent with HiFi-GAN-2 and with the observed behaviour (removes the whole room, fixes tonal balance, sometimes changes words or voice). Because the model was trained to undo EQ distortions, it would also flatten low-end "boom". That would explain why the user finds it best for their boomy room.
- A "strength" slider in generative systems is most plausibly a wet/dry blend or a conditioning mix. Open-source analogues: Resemble Enhance's CFM blending parameter (section 3) and Auphonic's separate noise/reverb amounts.
- For donor messages (short, single speaker, clean-ish treated room), the main risk is mild voice and timbre change and the odd mispronounced word, not gross hallucination. A built-in A/B and a strength control below 100% are the practical mitigations.

### Gaps
- Adobe has not published the Enhance Speech / Sound Lift architecture. Whether it descends from HiFi-GAN-2 is inference, not confirmed.
- Current 2026 pricing and tier limits for Adobe Podcast (Firefly bundling) could not be verified from Adobe directly.
- No confirmation that v2 has shipped in Premiere Pro as of Dec 2026.

## 2. iZotope RX 11 / RX 12: modules and tech, and which matter for a boomy treated room

### Takeaway
RX is the professional, mask/separation-based, non-generative toolkit. In RX 11 (2024), Dialogue Isolate absorbed Dialogue De-reverb into one real-time ML module with separate noise and reverb amounts. RX 12 (28–29 Apr 2026) added new neural nets for Dialogue Isolate, better ambience preservation, Scene Rebalance, Stems View and Trim Silence. Its strength is fine control without regenerating the voice. For boom, RX relies on EQ-type tools rather than an "enhance" model.

### Cited Findings
- In RX 11, the standalone Dialogue De-reverb module was discontinued and folded into Dialogue Isolate as a reverb-reduction slider. Mix flags that noise and reverb share the same multiband settings. Only Advanced allows per-band (4-band) strength of de-noise and de-reverb — [Mix: RX 11 Advanced real-world review](https://www.mixonline.com/technology/izotope-rx-11-advanced-a-mix-real-world-review)
- Dialogue Isolate came to RX 11 Standard for the first time, with the highest-quality mode and multiband reserved for Advanced. It runs as a real-time plug-in in DAWs — [iZotope: why upgrade to RX 11](https://www.izotope.com/en/learn/why-upgrade-to-rx-11); [Dialogue Isolate page](https://www.izotope.com/en/products/rx/features/dialogue-isolate)
- Sound on Sound found RX 11 cleaned old dialogue recordings without degrading the spoken voice — [Sound on Sound review](https://www.soundonsound.com/reviews/izotope-rx11-advanced)
- RX 12 launched 28/29 April 2026 with upgraded neural nets in Dialogue Isolate and Music Rebalance, improved Ambience Preservation for natural results at heavy reduction, a standalone real-time plug-in, Scene Rebalance (dialogue/music/effects split), Stems View and Trim Silence — [iZotope RX 12](https://www.izotope.com/en/learn/rx-12); [Mix Online](https://www.mixonline.com/technology/news-products/izotope-remains-in-the-restoration-game-with-rx-12-launch); [MusicRadar](https://www.musicradar.com/music-tech/izotope-upgrades-rx-with-a-film-focused-stem-separation-module-and-improved-machine-learning)
- ProVideo Coalition calls the Dialogue Isolate gains real but the step from RX 11 "incremental rather than transformative" apart from Scene Rebalance — [ProVideo Coalition RX 12 shootout](https://www.provideocoalition.com/izotope-rx-12-shootout/amp/)

### Inferences
- For the user's case (treated room, background noise, boom), the relevant RX-class modules are: Dialogue Isolate (noise and residual room), De-plosive, Mouth De-click, EQ/high-pass with a low-mid dip for proximity boom, a de-esser, and Loudness Control. Repair Assistant automates choosing among them. These are the functions an open-source app would need equivalents for.
- RX's approach (separation masks plus classic DSP) keeps the speaker's real voice but can't "add" missing studio tone the way Adobe does. That is the core trade-off: fidelity vs polish.

### Gaps
- I did not fetch iZotope manual pages for De-plosive, Mouth De-click, Dialogue Contour or Repair Assistant, so the module details above come from general knowledge and are not cited. Verify against the iZotope RX help docs before relying on them.
- iZotope does not publish the network architecture behind Dialogue Isolate.

## 3. Other tools: Auphonic, Descript, Cleanvoice, Krisp, NVIDIA, Riverside, ElevenLabs, Resemble, Dolby, Hush, Accentize, Supertone, Waves, CrumplePop

### Takeaway
The commercial field splits three ways:
- **Generative "make it studio" tools:** Adobe, Cleanvoice Studio Sound, Diffio, Auphonic Studio Voice (beta), Accentize dxRevive.
- **Separation/denoise tools that keep the real voice:** Auphonic Speech Isolation, ElevenLabs Voice Isolator, Supertone Clear, Waves Clarity Vx, Hush, Krisp, NVIDIA Broadcast.
- **Workflow/levelling tools:** Auphonic's Adaptive Leveler and loudness, Descript's editor.

Auphonic is the clearest model for a simple-but-controllable UI: separate Remove Noise, Remove Reverb and Remove Breaths amounts, leveller strength 0–100%, and loudness presets. Resemble Enhance is the notable open-source generative option.

### Cited Findings

**Auphonic** (web service, docs dated 2026)
- Noise and reverb reduction has four methods. **Static Denoiser**: AI-detected stationary noise plus reverb, works with music. **Dynamic Denoiser**: keeps speech and music, removes chatter, wind, traffic, reverb, breaths and mouth noise. **Speech Isolation**: keeps only speech. **Classic Denoiser**: noise-print based, hum reduction at 50/60 Hz plus harmonics on by default — [Auphonic singletrack algorithms](https://auphonic.com/help/algorithms/singletrack.html)
- Remove Noise, Remove Reverb and Remove Breaths have been independently adjustable since May 2024. Breath reduction values in dB: off, 3, 6, 9, 12, 15, 18, 24, 30, 36, 100 — [Auphonic blog 2024](https://auphonic.com/blog/2024/05/16/independently-control-noise-reverb-and-breath-reduction-amounts/); [Auphonic preset docs](https://auphonic.com/help/web/preset.html)
- **Adaptive Leveler** classifies speech, music and background, raises quiet speech, never amplifies noise, breaths or silence, and applies compressors and limiters. Leveler Strength runs 0–100% — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html); [preset docs](https://auphonic.com/help/web/preset.html)
- **Adaptive high-pass** classifies the lowest wanted signal per segment and uses zero-phase filtering. **Voice AutoEQ** builds time-varying per-speaker EQ profiles "for a consistent, warm sound" and includes De-Plosive. **Bandwidth Extension** synthesises lost highs. **Studio Voice (Beta)** reconstructs a studio-quality voice, fixing codec artefacts, clipping and missing highs. If the result sounds sterile, lower Remove Noise and Reverb — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html)
- Loudness presets: −16 LUFS (Apple, AES mobile), −14 (Spotify, YouTube), −27 (Netflix), EBU R128, ATSC A/85, ACX. True-peak limiter with 4× oversampling. Auto-cutting of silence, fillers, coughs and music — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html)
- Auphonic says its models train on audio from its web service and change over time. No architecture is published — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html)

**Resemble Enhance** (open source)
- Two modules: a UNet **denoiser** and a latent **conditional flow matching (CFM) enhancer** that restores distortions and extends bandwidth. Users can set denoiser strength and a CFM blending parameter. It ships on PyPI with a CLI and a Hugging Face demo — [Resemble AI: Introducing Resemble Enhance](https://www.resemble.ai/resources/introducing-resemble-enhance); [The Decoder](https://the-decoder.com/resemble-ais-open-source-model-transforms-noisy-audio-into-crystal-clear-speech/)
- Licence: a SourceForge mirror lists MIT, and Resemble's FAQ says free for research, development and commercial use. Not verified against the official repo's LICENSE file — [SourceForge mirror](https://sourceforge.net/projects/resemble-enhance.mirror/); [Resemble AI](https://www.resemble.ai/resources/introducing-resemble-enhance)

**Supertone Clear / Waves Clarity Vx / Hush / Accentize dxRevive** (plug-ins and Mac apps)
- **2023 ProVideo Coalition shootout:** Supertone Clear had "basically the same excellent noise removal" as Waves Clarity Vx but much better reverb removal. Waves sells reverb removal separately (Clarity Vx DeReverb) — [ProVideo Coalition](https://www.provideocoalition.com/audio-noise-reduction-shootout-goyo-dxrevive/) (2023, older)
- **Production Expert reverb-reduction listening test** (25 Jan 2024; randomised, listener votes; 4 reverberant recordings). Hush Pro won 3 of 4 (34%, 53%, 55%). dxRevive Pro won one (Lab, 40%) and was runner-up in three. Also tested: Supertone CLEAR, Waves Clarity Vx DeReverb Pro, Acon DeVerberate 3, iZotope RX De-reverb. Settings were deliberately extreme — [Production Expert](https://www.production-expert.com/production-expert-1/dialogue-restoration-listening-test-reverb-reduction-the-results)
- **Hush** is a Mac-only standalone app (~$50) running an on-device speech model. One 2026 test measured about 24 dB of removal (Clear about 26 dB, Clarity Vx about 35 dB). A reviewer's own DNSMOS+NISQA composite scored Clarity Vx 3.22, Hush 2.94 and Clear 2.88 (single-reviewer test). Supertone Clear has reportedly been rebranded "Antinode Clear", priced around $69–99 — [getaudiorefine comparison](https://getaudiorefine.com/comparisons/); [muzer.ai](https://muzer.ai/company/supertone-clear) (secondary sources)
- **Accentize dxRevive Pro** (€299, standard ~$99): AI dialogue restoration with presets such as "Restore Low-End" and "Restore Phone", multiband amount control, and 3880-sample latency at 44.1 kHz. Sound on Sound (Mar 2024) found it as impressive as DeRoom Pro 2 — [Sound on Sound](https://www.soundonsound.com/reviews/accentize-dxrevive-pro); [Record Production](https://www.recordproduction.com/reviews/accentize-dxrevive)

**Descript, Cleanvoice, Krisp, NVIDIA Broadcast, Riverside**
- Descript Studio Sound is noise removal inside an editor (Hobbyist about $16/mo annual). Reviewers say people choose Descript for the all-in-one workflow, not for the cleanup — [Dupple](https://dupple.com/learn/best-ai-noise-removal-tools); [MiOffice review](https://mioffice.ai/blog/best-ai-audio-enhancers-free-2026)
- Cleanvoice does automated post-production (fillers, mouth noise, background) for about $11/mo. Krisp is real-time call noise cancellation for Mac and Windows (about $8/mo, with a free daily allowance). NVIDIA Broadcast is free but needs an RTX GPU on Windows, so it is irrelevant on a Mac — [Dupple](https://dupple.com/learn/best-ai-noise-removal-tools); [gauravtiwari.org](https://gauravtiwari.org/best-ai-noise-cancellation-software/) (SEO review sites; prices unverified)

**ElevenLabs Voice Isolator**
- Has no user settings via the API. A competitor heard "small hallucinations" and a "bare voice" without studio ambience — [Diffio benchmark](https://diffio.ai/speech-enhancer-benchmark/); [Crele](https://www.crele.co/blog/adobe-podcast-enhance-alternatives) (both vendors)

### Inferences
- The user's "boom" is a tonal/EQ problem as much as a noise problem. Tools that model a target voice timbre (Adobe; Auphonic Voice AutoEQ and Studio Voice; dxRevive's "Restore Low-End") address it, while pure denoisers (Krisp, Clarity Vx, ElevenLabs) do not. An app matching Adobe needs an adaptive EQ / proximity-effect stage or a generative stage, not just a denoiser.
- Auphonic's control model (one slider per problem type, measured in dB, plus leveller strength and loudness preset) is a proven "simple but controllable" UI pattern to copy.
- Resemble Enhance (denoise UNet plus CFM enhancer, separate strength and blend controls) is the closest open-source structural analogue to Adobe's generative approach. The open-source track is covered by other researchers.

### Gaps
- I found no vendor documentation on Descript Studio Sound's intensity slider or on how Riverside Magic Audio works. No details found on Dolby.io/Dolby On, CrumplePop or Waves Clarity Vx's architecture (Waves describes it only as neural).
- Krisp, NVIDIA and Cleanvoice prices come from SEO aggregators and are unverified.

## 4. Recording side on Mac and voice-over workflow

### Takeaway
I found little authoritative 2026 material comparing Mac recorders. Audio Hijack is the capture/routing tool (v4.5.9, May 2026, macOS 14.4–26). Hindenburg is a spoken-word multitrack editor. Ferrite's results didn't surface. The workflow best practices below are widely agreed but only thinly cited here.

### Cited Findings
- Audio Hijack 4.5.9 (19 May 2026) supports macOS 14.4 through 26 and records from apps, microphones, mixers or the whole system. Price is reported as $69 one-time (conflicting figure of $84 from an older review) — [Rogue Amoeba](https://www.rogueamoeba.com/audiohijack/); [itechguides](https://www.itechguides.com/best-audio-recorders-for-mac-in-2026)
- Hindenburg PRO is a multitrack editor built for podcasters and radio journalists. Piezo is a simpler capture app with less routing — [itechguides](https://www.itechguides.com/best-audio-recorders-for-mac-in-2026); [SourceForge comparison](https://www.sourceforge.net/software/compare/Audio-Hijack-vs-Piezo)
- Auphonic's tips: don't apply leveling, AGC, noise gates or heavy compression before denoising, and keep the mic close to limit reverb — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html)

### Inferences
- A recorder for this user should capture raw, unprocessed audio (no AGC or gates; macOS voice processing off) at 48 kHz/24-bit or 32-bit float, show input metering with a target peak headroom, keep takes, and let processing happen after capture, non-destructively. This follows from Auphonic's guidance that processing before denoising hurts results.
- Close miking reduces room sound but increases proximity-effect boom, so the cleaning stage must handle low-end EQ (see section 5).

### Gaps
- No sourced information on Ferrite (Wooji Juice) or TwistedWave features or status in 2026, or on Voice Memos/QuickTime capture formats. The search returned nothing usable.
- No authoritative source found on recommended recording levels (e.g. peaks around −12 to −6 dBFS) or punch-in workflows. Those statements would come from general knowledge and need sourcing.

## 5. Best-practice processing chain and loudness targets

### Takeaway
The standard spoken-voice chain is: high-pass (~80 Hz, higher for higher voices) → corrective low-mid cut for boom/mud (200–350 Hz) → compression → de-ess → gentle presence/additive EQ → loudness normalise with a true-peak limiter. Podcast loudness convention is −16 LUFS stereo / −19 LUFS mono, true peak ≤ −1 dBTP. Spotify and YouTube normalise around −14 LUFS.

### Cited Findings
- High-pass at 80–100 Hz for spoken voice (80 Hz male / 120 Hz female in one guide). Proximity effect from close miking adds "bass boom that doesn't belong". Boxiness can sit above the HPF range. Mud lives at roughly 200–400 Hz, cut 2–6 dB with moderate Q. One voice-over source: HPF 80 Hz, small cut at 200–300 Hz, clarity at 2–4 kHz — [Audient tutorial](https://audient.com/tutorial/crafting-a-basic-vocal-chain-a-step-by-step-tutorial/); [zZounds: How voiceover artists mix](https://blog.zzounds.com/2018/08/29/how-to-mix-voiceover-audio/); [audio.com: how to EQ vocals](https://audio.com/blog/how-to-eq-vocals)
- Order: subtractive EQ → compressor → de-esser → additive EQ. Cutting first stops rumble and proximity energy from driving the compressor. De-essing after compression is the more common recommendation (sources conflict) — [Sage Audio](https://www.sageaudio.com/articles/advanced-vocal-chain); [LANDR](https://blog.landr.com/vocal-chain-8-essential-mix-elements-for-vocal-tracks)
- Apple podcast guidance: about −16 LUFS ±1 LU, true peak not above −1 dBTP. Mono is conventionally −19 LUFS because dual-mono playback sounds about 3 LU louder. Auphonic calls this a convention rather than a platform rule — [Podnews LUFS FAQ](https://podnews.net/article/lufs-lkfs-for-podcasters); [Auphonic: mono −16 or −19?](https://auphonic.com/blog/2020/06/09/loudness-normalization-mono-productions/)
- AES TD1008 (loudness for streaming and podcasts) exists, but its exact table values were not retrieved — [Production Expert on AES update](https://www.pro-tools-expert.com/production-expert-1/aes-update-loudness-recommendations-for-audio-only-streaming)
- Platform targets: −14 LUFS Spotify, Tidal and YouTube; −16 Apple and AES mobile — [Auphonic algorithms](https://auphonic.com/help/algorithms/singletrack.html)

### Inferences
- Donor messages sent by email or WhatsApp are played on phones in arbitrary environments without loudness normalisation. A −16 LUFS integrated target (−19 if exporting mono) with −1 dBTP is a sensible default. Mono 48 kHz AAC/M4A at moderate bitrate suits a single voice. WhatsApp re-encodes voice notes to Opus, so headroom (−1 dBTP or lower) helps avoid codec clipping. This is inference, not sourced.
- A "de-boom" control in the app could map to a proximity-effect low-shelf / 150–300 Hz dynamic EQ amount, with the HPF set automatically from the detected fundamental, as Auphonic's adaptive HPF does.

### Gaps
- I found no authoritative loudness guidance specific to WhatsApp or email voice messages.

## 6. Independent comparisons and rankings

### Takeaway
No neutral, listener-panel blind test covers the major tools together. The best quantitative data is a vendor (Diffio) benchmark from Oct–Nov 2026. It shows the core trade-off: generative tools (Adobe, Cleanvoice) give the largest perceived-quality gains but *raise* word error rate and lower voice similarity, while lighter tools (Auphonic, ElevenLabs) preserve words and voice identity but improve quality less.

### Cited Findings
- **Diffio benchmark** (59 real English clips, ~29 min, no synthetic noise; Adobe and the others tested 22 Oct 2026, Diffio 4.7 on 3 Nov 2026). Metrics: SCOREQ no-reference quality, WER via faster-whisper small.en, and voice-match similarity. Results (WER / SCOREQ gain / voice match):

  | Tool | WER | SCOREQ gain | Voice match |
  |---|---|---|---|
  | Original | 13.2% | – | 0.92 |
  | Diffio Pro | 4.1% | +2.32 | 0.65 |
  | Adobe Podcast v2 at 100% | 18.2% | +1.87 | 0.62 |
  | Cleanvoice | 16.4% | +1.89 | 0.59 |
  | Auphonic Speech Isolation | 13.3% | +0.82 | 0.84 |
  | ElevenLabs | 18.1% | +0.79 | 0.83 |
  | Descript Studio Sound | 22.6% | +0.46 | 0.77 |

  On echoey rooms, Cleanvoice (3.9%) and Auphonic (4.2%) beat Diffio Pro on WER. Caveats: authored by Diffio, no listening panel, and the scoring transcript guided Diffio's own restoration — [Diffio benchmark](https://diffio.ai/speech-enhancer-benchmark/)
- Review consensus: Adobe gives the most dramatic cleanup. Auphonic is best for levelling, loudness and delivery (MiOffice found its normalisation and adaptive leveling "the best in our test"). Descript is chosen for its editor — [MiOffice](https://mioffice.ai/blog/best-ai-audio-enhancers-free-2026); [diyai.io](https://diyai.io/ai-tools/audio-generation/best-ai-audio-enhancers/)
- Reverb reduction (Production Expert, Jan 2024): Hush Pro beat dxRevive Pro, Supertone Clear, Waves, Acon and RX — [Production Expert](https://www.production-expert.com/production-expert-1/dialogue-restoration-listening-test-reverb-reduction-the-results)
- Other shootouts exist but weren't fetched: Adobe vs iZotope vs Resolve at [The Post Flow](https://thepostflow.com/post-production/audio-post-production/dialogue-cleanup-shootout/), and an open restoration comparison at [divideconcept.github.io](https://divideconcept.github.io/Restoration-Comparison/)

### Inferences
- Running Adobe at 100% trades fidelity (words, voice identity) for polish. The open-source app should expose that trade-off as its main "strength" control and default below maximum. It could also check the output's transcript against the input's (for example with on-device Apple SpeechAnalyzer) to flag hallucinated words, a safeguard none of the commercial tools advertise.
- For a single voice in a treated room, a non-generative chain (separation denoiser, de-reverb, adaptive EQ/de-boom, leveller, loudness) may get most of the way at full fidelity. A generative "studio voice" stage would be an optional final polish.

### Gaps
- No academic DNSMOS/PESQ comparison including Adobe v2, RX 12 and Auphonic together was found. The PASE paper (arXiv 2511.13300) has Adobe V2 as a baseline, but its numbers were not retrieved.
- No independent blind listening test with a human panel covering Adobe v2 vs Auphonic vs RX 12 was found.
