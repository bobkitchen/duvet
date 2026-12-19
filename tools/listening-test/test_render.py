#!/usr/bin/env python3
"""Self-test for the listening-test kit. Needs ffmpeg; Node + Playwright for the page check.

    python3 test_render.py            # keeps output in a temp folder and prints its path

Makes synthetic "voice-like" clips (harmonics with a syllable rhythm, pink noise, low
rumble; one with loud clicks, one very quiet, one stereo AAC), renders them with whatever
engines are installed, and checks: every finished version exists, measures within
+/-1 LU of -16 LUFS and at or under -1 dBTP; missing engines are skipped; a failing
engine does not stop the others; --boom-sweep makes three Natural versions; the code
parses as Python 3.9 (macOS's built-in python3); the page passes test_page.js.
"""
import ast
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

KIT = Path(__file__).resolve().parent
sys.path.insert(0, str(KIT))
import render  # noqa: E402

FAILS = []


def check(ok, msg):
    print(("  ok    " if ok else "  FAIL  ") + msg)
    if not ok:
        FAILS.append(msg)


def ff(*args):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y"] + list(args), check=True)


def make_voice(path, seconds=10, level=0.25, clicks=False, stereo_aac=False):
    """Harmonic 'voice' (130 Hz fundamental, boomy 2nd harmonic), syllable-rate modulation,
    pink noise floor and 50 Hz rumble."""
    voice = "+".join(f"{a}*sin(2*PI*{130 * k}*t)" for k, a in [(1, 0.5), (2, 0.6), (3, 0.3), (5, 0.15), (8, 0.06), (20, 0.02)])
    env = "(0.55+0.45*sin(2*PI*4*t))*(0.7+0.3*sin(2*PI*0.4*t))"
    expr = f"{level}*({voice})*{env}+0.05*sin(2*PI*50*t)"
    if clicks:  # short full-scale spikes every 1.5 s (plosive-like peaks)
        expr += "+0.9*lt(mod(t,1.5),0.002)"
    filt = (f"aevalsrc=exprs='{expr}':s=48000:d={seconds}[v];"
            f"anoisesrc=d={seconds}:c=pink:a=0.01:r=48000[n];[v][n]amix=inputs=2:normalize=0")
    if stereo_aac:
        ff("-filter_complex", filt + ",pan=stereo|c0=c0|c1=c0", "-ar", "44100", "-c:a", "aac", "-b:a", "192k", str(path))
    else:
        ff("-filter_complex", filt, "-ar", "44100", "-c:a", "pcm_s16le", str(path))


def check_outputs(out, expect_ok):
    manifest = json.loads((out / "manifest.json").read_text())
    for stem, results in manifest["render"].items():
        for name in expect_ok:
            r = results.get(name, {})
            check(r.get("status") == "ok", f"{stem}/{name} rendered ({r.get('reason', '')})".rstrip(" ()"))
            if r.get("status") != "ok":
                continue
            m = render.measure(out / r["file"])
            check(abs(m["lufs"] - render.TARGET_LUFS) <= 1.0, f"{stem}/{name} loudness {m['lufs']:.2f} LUFS")
            check(m["tp"] <= render.TARGET_TP + 1e-6, f"{stem}/{name} true peak {m['tp']:.2f} dBTP")
    for clip in manifest["clips"]:
        for v in clip["versions"]:
            check((out / v["src"]).exists(), f"page audio {v['src']}")
    check((out / "index.html").exists(), "index.html written")
    return manifest


def main():
    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg is required")
    tmp = Path(tempfile.mkdtemp(prefix="voiceover-lt-"))
    rec = tmp / "recordings"
    (rec / "adobe").mkdir(parents=True)
    print("making test clips in", rec)
    make_voice(rec / "boomy.wav")
    make_voice(rec / "peaky.wav", clicks=True)
    make_voice(rec / "quiet.wav", level=0.01)
    make_voice(rec / "phone memo.m4a", stereo_aac=True)
    make_voice(rec / "adobe" / "boomy-enhanced-v2.wav", level=0.3)

    print("\n1. Python 3.9 syntax (macOS's built-in python3)")
    for f in ("render.py", "make_page.py", "test_render.py", "sidon_restore.py"):
        try:
            ast.parse((KIT / f).read_text(), feature_version=(3, 9))
            check(True, f)
        except SyntaxError as e:
            check(False, f"{f}: {e}")

    print("\n2. Filter chain strings")
    adeq = render.chain_graph(True, mode="adeq")
    check("adynamicequalizer" in adeq and "mode=cutabove" in adeq and adeq.count("highpass") == 2,
          "adynamicequalizer chain (ffmpeg 7+) is built")
    cross = render.chain_graph(False, mode="crossover")
    check("acrossover" in cross and "highpass" not in cross, "crossover chain without high-pass is built")
    print(f"  info  this ffmpeg uses: {render.dynamic_mode()}")

    print("\n3. Full render, optional engines as installed")
    out = tmp / "out"
    env_before = dict(os.environ)
    render.main([str(rec), str(out), "--seed", "7"])
    manifest = check_outputs(out, ["original", "natural"])
    r = manifest["render"]
    check(r["boomy"]["adobe"]["status"] == "ok", "Adobe file matched by prefix (boomy-enhanced-v2)")
    check(r["quiet"]["adobe"]["status"] == "skip", "clip without Adobe file is skipped")
    check(r["peaky"]["original"]["limited"] is True, "peaky clip went through the true-peak limiter")
    for name in ("dfn", "studio", "apple"):
        statuses = {res[name]["status"] for res in r.values()}
        check(statuses <= {"ok", "skip"}, f"{name}: {', '.join(sorted(statuses))}")
    tmp_adobe = tmp / "adobe-match"
    tmp_adobe.mkdir()
    (tmp_adobe / "thanks-2-enhanced.wav").write_bytes(b"")
    check(render.find_adobe("thanks", [tmp_adobe], ["thanks", "thanks-2"]) is None,
          "Adobe file for 'thanks-2' is not given to 'thanks'")
    check(render.find_adobe("thanks-2", [tmp_adobe], ["thanks", "thanks-2"]) is not None,
          "Adobe file for 'thanks-2' is found")
    labels = [v["label"] for v in manifest["clips"][0]["versions"]]
    check(labels == [chr(65 + i) for i in range(len(labels))], "versions labelled A, B, C ...")

    print("\n4. A failing engine does not stop the others")
    fake = tmp / "fake-deep-filter"
    fake.write_text("#!/bin/sh\necho 'simulated crash' >&2\nexit 3\n")
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    os.environ["DEEP_FILTER"] = str(fake)
    out2 = tmp / "out-fail"
    render.main([str(rec), str(out2), "--engines", "original,dfn,natural", "--seed", "1", "--page-audio", "wav"])
    m2 = json.loads((out2 / "manifest.json").read_text())
    check(all(res["dfn"]["status"] == "fail" for res in m2["render"].values()), "dfn reported as failed")
    check(all(res["natural"]["status"] == "ok" for res in m2["render"].values()), "natural still rendered")
    check(all(v["src"].endswith(".wav") for c in m2["clips"] for v in c["versions"]), "--page-audio wav honoured")
    os.environ.clear()
    os.environ.update(env_before)

    print("\n5. Boom sweep")
    out3 = tmp / "out-sweep"
    render.main([str(rec), str(out3), "--engines", "natural", "--boom-sweep", "--seed", "2"])
    check_outputs(out3, list(f"natural-{k}" for k in render.BOOM_SWEEP))

    print("\n6. Listening page in headless Chromium")
    node = shutil.which("node")
    if node:
        shot = tmp / "page.png"
        proc = subprocess.run([node, str(KIT / "test_page.js"), str(out), str(shot)], capture_output=True, text=True)
        text = (proc.stdout + proc.stderr).strip()
        if "Cannot find module 'playwright'" in text:
            print("  skip  Playwright not installed")
        else:
            check(proc.returncode == 0, text.splitlines()[-1] if text else "test_page.js")
            if shot.exists():
                print(f"  info  screenshot: {shot}")
    else:
        print("  skip  node not installed")

    print(f"\noutput kept in {tmp}")
    if FAILS:
        sys.exit(f"{len(FAILS)} check(s) failed")
    print("all checks passed")


if __name__ == "__main__":
    main()
