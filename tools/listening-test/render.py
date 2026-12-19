#!/usr/bin/env python3
"""Voiceover listening test: render every recording through each cleaning engine.

    python3 render.py recordings/ out/

For each recording it writes loudness-matched versions (-16 LUFS, -1 dBTP,
48 kHz mono) and then builds out/index.html, a blind A/B page.

Engines (an engine that is missing or fails is skipped; the others still run):
    original   the recording, loudness-matched only
    natural    filters only (high-pass, de-plosive, de-boom, compression, de-ess)
    dfn        DeepFilterNet 3 noise removal after the high-pass, then the same filters
    studio     Sidon speech restoration (regenerates the voice)
    apple      Apple's AUSoundIsolation after the high-pass, then the same filters
    adobe      your own Adobe Podcast export, loudness-matched

Python standard library only (3.9+). Needs the ffmpeg command-line tool.
"""
from __future__ import annotations

# ============================================================================
# SETTINGS - everything you might want to tune lives here.
# Levels in the chain assume the voice has first been set to WORK_LUFS, so the
# thresholds mean the same thing for quiet and loud recordings.
# ============================================================================
TARGET_LUFS = -16.0      # final loudness of every version (Apple Podcasts standard)
TARGET_TP = -1.0         # final true-peak ceiling, dBTP
SAMPLE_RATE = 48000      # Hz, end to end
WORK_LUFS = -23.0        # level the voice is set to before the filter chain

HIGHPASS_HZ = 80         # low cut; each stage is 12 dB/octave
HIGHPASS_STAGES = 2      # 2 stages = 24 dB/octave ("steep")

DEPLOSIVE = dict(        # dynamic cut of the lows, catches "p" and "b" pops
    below_hz=150,
    threshold_db=-28.0,  # level (dBFS) of the low band above which it is turned down
    ratio=4.0,
    attack_ms=1.0,
    release_ms=60.0,
    max_cut_db=12.0,
)

DEBOOM_STATIC = dict(    # the main boom fix: a fixed cut in the low mids
    freq_hz=180.0,
    q=1.0,               # width; 1.0 is about 1.4 octaves
    cut_db=-4.0,         # report suggests -2 to -6 dB
)

DEBOOM_DYNAMIC = dict(   # extra cut only when the boom band gets loud
    freq_hz=220.0,
    q=1.2,
    threshold_db=-32.0,
    ratio=2.0,
    attack_ms=20.0,
    release_ms=200.0,
    max_cut_db=4.0,
)

COMPRESSOR = dict(       # gentle levelling
    threshold_db=-26.0,
    ratio=2.5,
    attack_ms=15.0,
    release_ms=150.0,
    knee=2.8,
)

DEESSER = dict(intensity=0.4, max_reduction=0.5, frequency=0.5)  # ffmpeg deesser, 0-1 scales

PRESENCE = dict(freq_hz=2500.0, q=1.0, gain_db=0.0)  # optional lift; 0 = off

# --boom-sweep renders "natural" at these static de-boom depths instead of one.
BOOM_SWEEP = {"boom-low": -2.0, "boom-medium": -4.0, "boom-high": -6.0}

DFN_ATTEN_LIMIT_DB = 100  # DeepFilterNet: max noise reduction in dB (100 = no limit)

APPLE_MIX_PERCENT = 100   # AUSoundIsolation wet/dry mix
APPLE_VOICE = "hq"        # "hq" (macOS 15+ high-quality voice) or "standard"

PAGE_AUDIO = "m4a"        # page copies: "m4a" (AAC 256k, small) or "wav"
# ============================================================================

import argparse
import json
import math
import os
import platform
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

KIT = Path(__file__).resolve().parent
AUDIO_EXTS = {".wav", ".m4a", ".aif", ".aiff", ".caf", ".flac", ".mp3", ".mp4", ".mov", ".aac"}
ALL_ENGINES = ["original", "natural", "dfn", "studio", "apple", "adobe"]
ENGINE_TITLES = {
    "original": "Original (loudness only)",
    "natural": "Natural (filters only)",
    "dfn": "Natural + DeepFilterNet 3",
    "studio": "Studio (Sidon)",
    "apple": "Apple Sound Isolation + filters",
    "adobe": "Adobe Podcast",
}


class Skip(Exception):
    """Engine not available; not an error."""


class EngineError(Exception):
    """Engine ran and failed."""


# ---------------------------------------------------------------- ffmpeg ---

def db_to_lin(db: float) -> float:
    return 10.0 ** (db / 20.0)


def run(cmd, log=None, timeout=None):
    """Run a command; raise EngineError with the tail of its output on failure."""
    proc = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=timeout)
    if log is not None:
        log.append("$ " + " ".join(str(c) for c in cmd) + "\n" + proc.stdout + proc.stderr)
    if proc.returncode != 0:
        tail = (proc.stderr or proc.stdout).strip().splitlines()[-6:]
        raise EngineError(f"{Path(str(cmd[0])).name} exited {proc.returncode}: " + " | ".join(tail))
    return proc


def ffmpeg(args, log=None):
    return run(["ffmpeg", "-hide_banner", "-nostdin", "-y", "-loglevel", "error"] + list(args), log)


def measure(path) -> dict:
    """Integrated loudness (LUFS), true peak (dBTP) and LRA via ffmpeg loudnorm."""
    proc = run(["ffmpeg", "-hide_banner", "-nostdin", "-i", path, "-vn", "-ac", "1",
                "-af", f"loudnorm=I={TARGET_LUFS}:TP={TARGET_TP}:LRA=11:print_format=json",
                "-f", "null", "-"])
    found = re.findall(r"\{[^{}]*\}", proc.stderr)
    if not found:
        raise EngineError("could not read loudness from ffmpeg output")
    data = json.loads(found[-1])

    def num(key):
        try:
            return float(data[key])
        except (KeyError, ValueError):
            return float("-inf")
    return {"lufs": num("input_i"), "tp": num("input_tp"), "lra": num("input_lra")}


_FILTER_HELP = {}


def ffmpeg_has(filter_name: str, needle: str = "") -> bool:
    """True if this ffmpeg has the filter (and, optionally, `needle` in its options)."""
    key = (filter_name, needle)
    if key not in _FILTER_HELP:
        proc = subprocess.run(["ffmpeg", "-hide_banner", "-h", f"filter={filter_name}"],
                              capture_output=True, text=True)
        out = proc.stdout + proc.stderr
        _FILTER_HELP[key] = ("Unknown filter" not in out and f"Filter {filter_name}" in out
                             and needle in out)
    return _FILTER_HELP[key]


def decode(src, dst, gain_db=0.0, extra_filters=(), log=None):
    """Any input -> 48 kHz mono 32-bit float WAV, with optional gain and filters."""
    filters = [f"volume={gain_db:.3f}dB"] + list(extra_filters)
    ffmpeg(["-i", src, "-vn", "-ac", "1", "-af", ",".join(filters),
            "-ar", SAMPLE_RATE, "-c:a", "pcm_f32le", dst], log)


# ----------------------------------------------------------- the chain ---

def highpass_filters():
    return [f"highpass=f={HIGHPASS_HZ}:p=2"] * HIGHPASS_STAGES


def dynamic_mode() -> str:
    """'adeq' when ffmpeg has the 7.x+ adynamicequalizer (log-domain thresholds, mode=cutabove);
    otherwise 'crossover': split into bands with acrossover and compress the low bands.
    ffmpeg 6.x's adynamicequalizer has different, linear-domain behaviour, so it is not used."""
    if ffmpeg_has("adynamicequalizer", "cutabove"):
        return "adeq"
    return "crossover"


def chain_graph(include_highpass=True, deboom_cut_db=None, mode=None):
    """Return an ffmpeg -filter_complex graph from [0:a] to [out] for the Natural chain."""
    mode = mode or dynamic_mode()
    cut = DEBOOM_STATIC["cut_db"] if deboom_cut_db is None else deboom_cut_db
    pre = list(highpass_filters()) if include_highpass else []
    d, b, c = DEPLOSIVE, DEBOOM_DYNAMIC, COMPRESSOR
    post = []
    if cut:
        post.append(f"equalizer=f={DEBOOM_STATIC['freq_hz']}:t=q:w={DEBOOM_STATIC['q']}:g={cut}")
    post.append(
        f"acompressor=threshold={db_to_lin(c['threshold_db']):.5f}:ratio={c['ratio']}"
        f":attack={c['attack_ms']}:release={c['release_ms']}:knee={c['knee']}:makeup=1")
    post.append(f"deesser=i={DEESSER['intensity']}:m={DEESSER['max_reduction']}:f={DEESSER['frequency']}")
    if PRESENCE["gain_db"]:
        post.append(f"equalizer=f={PRESENCE['freq_hz']}:t=q:w={PRESENCE['q']}:g={PRESENCE['gain_db']}")

    if mode == "adeq":
        dyn = [
            # de-plosive: detect below ~150 Hz, cut with a low shelf
            f"adynamicequalizer=dfrequency={d['below_hz']}:dqfactor=0.7:dftype=lowpass"
            f":tfrequency={d['below_hz']}:tqfactor=0.7:tftype=lowshelf"
            f":threshold={db_to_lin(d['threshold_db']):.5f}:ratio={1 - 1 / d['ratio']:.3f}"
            f":range={d['max_cut_db']}:attack={d['attack_ms']}:release={d['release_ms']}:mode=cutabove",
            # dynamic de-boom: detect and cut a bell in the boom band
            f"adynamicequalizer=dfrequency={b['freq_hz']}:dqfactor={b['q']}:dftype=bandpass"
            f":tfrequency={b['freq_hz']}:tqfactor={b['q']}:tftype=bell"
            f":threshold={db_to_lin(b['threshold_db']):.5f}:ratio={1 - 1 / b['ratio']:.3f}"
            f":range={b['max_cut_db']}:attack={b['attack_ms']}:release={b['release_ms']}:mode=cutabove",
        ]
        return "[0:a]" + ",".join(pre + dyn + post) + "[out]"

    # crossover: Linkwitz-Riley bands sum back flat; compress the plosive and boom bands only
    lo_hi = b["freq_hz"] * 1.4
    lo = (f"acompressor=threshold={db_to_lin(d['threshold_db']):.5f}:ratio={d['ratio']}"
          f":attack={d['attack_ms']}:release={d['release_ms']}:detection=peak:makeup=1")
    mid = (f"acompressor=threshold={db_to_lin(b['threshold_db']):.5f}:ratio={b['ratio']}"
           f":attack={b['attack_ms']}:release={b['release_ms']}:makeup=1")
    head = "[0:a]" + (",".join(pre) + "," if pre else "")
    return (f"{head}acrossover=split={d['below_hz']}|{lo_hi:.0f}:order=4th[lo][mid][hi];"
            f"[lo]{lo}[lo2];[mid]{mid}[mid2];"
            f"[lo2][mid2][hi]amix=inputs=3:normalize=0:duration=longest,"
            + ",".join(post) + "[out]")


def apply_graph(src, dst, graph, log=None):
    ffmpeg(["-i", src, "-filter_complex", graph, "-map", "[out]",
            "-ar", SAMPLE_RATE, "-ac", "1", "-c:a", "pcm_f32le", dst], log)


# ----------------------------------------------------- loudness match ---

def loudness_match(src, dst, log=None) -> dict:
    """Two passes: measure with loudnorm, then apply a fixed gain. If that gain would push
    the true peak over TARGET_TP, a 4x-oversampled look-ahead limiter catches the peaks
    (a fixed gain plus limiter keeps the sound unchanged, unlike loudnorm's dynamic mode).
    A third pass corrects any small shortfall the limiter causes."""
    m = measure(src)
    if not math.isfinite(m["lufs"]):
        raise EngineError("output is silent")
    gain = TARGET_LUFS - m["lufs"]
    ceiling = TARGET_TP - 0.5
    limit = m["tp"] + gain > TARGET_TP - 0.2
    out = None
    for _ in range(4):
        af = [f"volume={gain:.3f}dB"]
        if limit:
            af += [f"aresample={SAMPLE_RATE * 4}",
                   f"alimiter=limit={db_to_lin(ceiling):.5f}:attack=1:release=80:level=0:latency=1",
                   f"aresample={SAMPLE_RATE}"]
        ffmpeg(["-i", src, "-vn", "-ac", "1", "-af", ",".join(af),
                "-ar", SAMPLE_RATE, "-c:a", "pcm_s24le", dst], log)
        out = measure(dst)
        lufs_ok = abs(out["lufs"] - TARGET_LUFS) <= 0.3
        tp_ok = out["tp"] <= TARGET_TP
        if lufs_ok and tp_ok:
            break
        gain += TARGET_LUFS - out["lufs"]
        if not tp_ok:
            limit, ceiling = True, ceiling - max(0.3, out["tp"] - TARGET_TP + 0.1)
        elif out["tp"] + (TARGET_LUFS - out["lufs"]) > TARGET_TP - 0.2:
            limit = True
    out["limited"] = limit
    return out


# ------------------------------------------------------------ engines ---

def find_deepfilter():
    """(path, kind): kind 'rust' for the standalone deep-filter binary, 'python' for pip's deepFilter."""
    env = os.environ.get("DEEP_FILTER")
    if env and Path(env).exists():
        return env, ("python" if Path(env).name == "deepFilter" else "rust")
    local = KIT / "bin" / "deep-filter"
    if local.exists():
        return str(local), "rust"
    venv = KIT / ".venv-dfn" / "bin" / "deepFilter"
    if venv.exists():
        return str(venv), "python"
    if shutil.which("deep-filter"):
        return shutil.which("deep-filter"), "rust"
    if shutil.which("deepFilter"):
        return shutil.which("deepFilter"), "python"
    return None, None


def run_deepfilter(src, dst, work, log):
    exe, kind = find_deepfilter()
    if not exe:
        raise Skip("DeepFilterNet not installed (see README, step 4)")
    outdir = work / "dfn_out"
    shutil.rmtree(outdir, ignore_errors=True)
    outdir.mkdir(parents=True)
    if kind == "rust":
        cmd = [exe, "-D", "-a", DFN_ATTEN_LIMIT_DB, "-o", outdir, src]
    else:
        cmd = [exe, src, "-o", outdir, "-a", DFN_ATTEN_LIMIT_DB]
    run(cmd, log, timeout=3600)
    produced = sorted(outdir.glob("*.wav"), key=lambda p: p.stat().st_mtime)
    if not produced:
        raise EngineError("DeepFilterNet wrote no file")
    shutil.move(str(produced[-1]), dst)


def find_sidon_python():
    env = os.environ.get("SIDON_PYTHON")
    if env and Path(env).exists():
        return env
    local = KIT / ".venv-sidon" / "bin" / "python"
    return str(local) if local.exists() else None


def run_sidon(src, dst, log):
    py = find_sidon_python()
    if not py:
        raise Skip("Sidon not installed (see README, step 5)")
    run([py, KIT / "sidon_restore.py", src, dst], log, timeout=7200)


_APPLE_BIN = {}


def run_apple(src, dst, work_root, log):
    if platform.system() != "Darwin":
        raise Skip("Apple Sound Isolation needs macOS")
    if not shutil.which("swift"):
        raise Skip("Swift not found (install Xcode Command Line Tools: xcode-select --install)")
    script = KIT / "apple_isolation.swift"
    if "bin" not in _APPLE_BIN:
        binary = work_root / "apple_isolation"
        try:  # compile once; much faster than interpreting the script per clip
            run(["swiftc", "-O", script, "-o", binary], log, timeout=600)
            _APPLE_BIN["bin"] = [binary]
        except Exception:
            _APPLE_BIN["bin"] = ["swift", script]
    voice = "hq" if APPLE_VOICE == "hq" else "standard"
    run(_APPLE_BIN["bin"] + [src, dst, "--mix", APPLE_MIX_PERCENT, "--voice", voice], log, timeout=3600)


def _stem_matches(name: str, stem: str) -> bool:
    return name == stem or (name.startswith(stem) and not name[len(stem)].isalnum())


def find_adobe(stem: str, dirs, all_stems=()):
    """adobe/<stem>.* or a file that starts with the stem then a non-alphanumeric character
    (Adobe adds suffixes such as '-enhanced-v2'). A file that also matches a longer
    recording name (e.g. 'thanks-2-enhanced' for 'thanks' and 'thanks-2') belongs to that one."""
    longer = [s for s in all_stems if len(s) > len(stem) and s.startswith(stem)]
    best = None
    for d in dirs:
        if not d.is_dir():
            continue
        for p in d.iterdir():
            if p.suffix.lower() not in AUDIO_EXTS:
                continue
            s = p.stem
            if _stem_matches(s, stem) and not any(_stem_matches(s, o) for o in longer):
                if best is None or len(p.stem) < len(best.stem):
                    best = p
    return best


# ------------------------------------------------------------- driver ---

def render_clip(src: Path, out: Path, engines, adobe_dirs, sweep: bool, keep_work: bool,
                all_stems=()):
    stem = src.stem
    work = out / "work" / stem
    wav_dir = out / "wav" / stem
    log_dir = out / "logs"
    for d in (work, wav_dir, log_dir):
        d.mkdir(parents=True, exist_ok=True)
    results = {}

    m = measure(src)
    if not math.isfinite(m["lufs"]):
        return {e: {"status": "fail", "reason": "recording is silent"} for e in engines}
    pre = work / "pre.wav"           # 48 kHz mono float at WORK_LUFS
    hp = work / "highpassed.wav"     # pre + high-pass, input to the noise engines
    decode(src, pre, WORK_LUFS - m["lufs"])
    decode(pre, hp, extra_filters=highpass_filters())

    natural_variants = {"natural": None}
    if sweep:
        natural_variants = {f"natural-{k}": v for k, v in BOOM_SWEEP.items()}

    jobs = []
    for engine in engines:
        if engine == "natural":
            for name, cut in natural_variants.items():
                jobs.append((name, "natural", cut))
        else:
            jobs.append((engine, engine, None))

    for name, engine, cut in jobs:
        log = []
        t0 = time.time()
        final = wav_dir / f"{name}.wav"
        try:
            if engine == "original":
                source = pre
            elif engine == "natural":
                source = work / f"{name}.wav"
                apply_graph(pre, source, chain_graph(True, cut), log)
            elif engine == "dfn":
                cleaned = work / "dfn_raw.wav"
                run_deepfilter(hp, cleaned, work, log)
                source = work / "dfn.wav"
                apply_graph(cleaned, source, chain_graph(False), log)
            elif engine == "studio":
                source = work / "sidon.wav"
                run_sidon(pre, source, log)
            elif engine == "apple":
                isolated = work / "apple_raw.wav"
                run_apple(hp, isolated, out / "work", log)
                source = work / "apple.wav"
                apply_graph(isolated, source, chain_graph(False), log)
            elif engine == "adobe":
                found = find_adobe(stem, adobe_dirs, all_stems)
                if not found:
                    raise Skip("no matching file in adobe/")
                source = work / "adobe.wav"
                decode(found, source, log=log)
            else:
                raise Skip("unknown engine")
            meas = loudness_match(source, final, log)
            results[name] = {"status": "ok", "engine": engine, "file": str(final.relative_to(out)),
                             "lufs": round(meas["lufs"], 2), "tp": round(meas["tp"], 2),
                             "limited": meas["limited"], "seconds": round(time.time() - t0, 1)}
            if cut is not None:
                results[name]["deboom_cut_db"] = cut
        except Skip as e:
            results[name] = {"status": "skip", "engine": engine, "reason": str(e)}
        except Exception as e:  # one engine failing never stops the others
            results[name] = {"status": "fail", "engine": engine, "reason": str(e)[:300]}
        if log:
            (log_dir / f"{stem}__{name}.log").write_text("\n".join(log))
    if not keep_work:
        shutil.rmtree(work, ignore_errors=True)
    return results


def build_page_audio(out: Path, clips: dict, seed: str, page_audio: str = PAGE_AUDIO):
    """Shuffle versions per clip, give them anonymous letters, write page copies."""
    page_clips = []
    for index, (stem, results) in enumerate(clips.items(), 1):
        ok = [(name, r) for name, r in results.items() if r["status"] == "ok"]
        rng = random.Random(f"{seed}:{stem}")
        rng.shuffle(ok)
        clip_dir = out / "audio" / f"clip{index:02d}"
        clip_dir.mkdir(parents=True, exist_ok=True)
        versions = []
        for i, (name, r) in enumerate(ok):
            label = chr(ord("A") + i)
            src = out / r["file"]
            if page_audio == "wav":
                dst = clip_dir / f"{label}.wav"
                shutil.copyfile(src, dst)
            else:
                dst = clip_dir / f"{label}.m4a"
                ffmpeg(["-i", src, "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart", dst])
            versions.append({"label": label, "src": str(dst.relative_to(out)), "engine": name,
                             "engine_title": title_for(name), "lufs": r["lufs"], "tp": r["tp"]})
        page_clips.append({"id": f"clip{index:02d}", "name": stem, "versions": versions})
    return page_clips


def title_for(name: str) -> str:
    if name.startswith("natural-boom-"):
        cut = BOOM_SWEEP.get(name[len("natural-"):])
        return f"Natural, boom cut {cut:g} dB"
    return ENGINE_TITLES.get(name, name)


def settings_snapshot():
    return {
        "target_lufs": TARGET_LUFS, "target_tp": TARGET_TP, "sample_rate": SAMPLE_RATE,
        "work_lufs": WORK_LUFS, "highpass_hz": HIGHPASS_HZ, "highpass_stages": HIGHPASS_STAGES,
        "deplosive": DEPLOSIVE, "deboom_static": DEBOOM_STATIC, "deboom_dynamic": DEBOOM_DYNAMIC,
        "compressor": COMPRESSOR, "deesser": DEESSER, "presence": PRESENCE,
        "boom_sweep": BOOM_SWEEP, "dfn_atten_limit_db": DFN_ATTEN_LIMIT_DB,
        "apple_mix_percent": APPLE_MIX_PERCENT, "apple_voice": APPLE_VOICE,
        "dynamic_mode": dynamic_mode(),
    }


def print_summary(clips: dict):
    names = []
    for results in clips.values():
        for n in results:
            if n not in names:
                names.append(n)
    width = max([len(s) for s in clips] + [4])
    cols = [max(len(n), 7) for n in names]
    print("\n" + "clip".ljust(width) + "  " + "  ".join(n.ljust(w) for n, w in zip(names, cols)))
    for stem, results in clips.items():
        cells = []
        for n, w in zip(names, cols):
            r = results.get(n, {"status": "-"})
            cell = {"ok": f"{r.get('lufs', 0):.1f}", "skip": "skip", "fail": "FAIL"}.get(r["status"], "-")
            cells.append(cell.ljust(w))
        print(stem.ljust(width) + "  " + "  ".join(cells))
    print("(numbers are measured LUFS of the finished version)")
    reasons = {}
    for stem, results in clips.items():
        for n, r in results.items():
            if r["status"] in ("skip", "fail"):
                reasons.setdefault((n, r["status"], r["reason"]), []).append(stem)
    for (n, status, reason), stems in reasons.items():
        print(f"  {n}: {status} - {reason}" + (f" ({len(stems)} clips)" if len(stems) > 1 else f" ({stems[0]})"))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Render recordings for the Voiceover listening test.")
    ap.add_argument("recordings", type=Path, help="folder with your raw recordings")
    ap.add_argument("out", type=Path, help="output folder (created)")
    ap.add_argument("--adobe", type=Path, help="folder with Adobe Podcast exports "
                    "(default: recordings/adobe, then a sibling adobe/ folder)")
    ap.add_argument("--engines", default=",".join(ALL_ENGINES),
                    help="comma list from: " + ",".join(ALL_ENGINES))
    ap.add_argument("--boom-sweep", action="store_true",
                    help="render Natural at three de-boom depths (round two)")
    ap.add_argument("--seed", help="shuffle seed (default: random per run)")
    ap.add_argument("--page-audio", choices=["m4a", "wav"], default=PAGE_AUDIO)
    ap.add_argument("--keep-work", action="store_true", help="keep intermediate files")
    args = ap.parse_args(argv)

    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg not found. Install it with:  brew install ffmpeg")
    engines = [e.strip() for e in args.engines.split(",") if e.strip()]
    unknown = [e for e in engines if e not in ALL_ENGINES]
    if unknown:
        sys.exit(f"unknown engine(s): {', '.join(unknown)}")
    if not args.recordings.is_dir():
        sys.exit(f"not a folder: {args.recordings}")
    sources = sorted(p for p in args.recordings.iterdir()
                     if p.is_file() and p.suffix.lower() in AUDIO_EXTS and not p.name.startswith("."))
    if not sources:
        sys.exit(f"no recordings found in {args.recordings}")
    adobe_dirs = [args.adobe] if args.adobe else [args.recordings / "adobe", args.recordings.parent / "adobe"]

    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    seed = args.seed or f"{random.randrange(10**9):09d}"
    print(f"{len(sources)} recordings, engines: {', '.join(engines)}"
          f" (dynamic bands via {dynamic_mode()})")
    clips = {}
    for i, src in enumerate(sources, 1):
        print(f"[{i}/{len(sources)}] {src.name}", flush=True)
        clips[src.stem] = render_clip(src, out, engines, adobe_dirs, args.boom_sweep, args.keep_work,
                                       [p.stem for p in sources])
    if not args.keep_work:
        shutil.rmtree(out / "work", ignore_errors=True)

    shutil.rmtree(out / "audio", ignore_errors=True)
    page_clips = build_page_audio(out, clips, seed, args.page_audio)
    manifest = {
        "run_id": f"{time.strftime('%Y%m%d-%H%M%S')}-{seed}",
        "created": time.strftime("%Y-%m-%d %H:%M"),
        "seed": seed,
        "settings": settings_snapshot(),
        "engine_titles": {n: title_for(n) for r in clips.values() for n in r},
        "clips": page_clips,
        "render": clips,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2))
    sys.path.insert(0, str(KIT))
    import make_page
    page = make_page.write_page(out, manifest)
    print_summary(clips)
    print(f"\nOpen the listening page:  open {page}")


if __name__ == "__main__":
    main()
