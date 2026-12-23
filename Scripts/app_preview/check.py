#!/usr/bin/env python3
"""Checks a finished preview: specs, frozen frames, rapid flashing. check.py VIDEO

Flashing follows the usual 3-flashes-a-second rule (luminance and saturated
red, over a quarter of the screen). It is a screen, not a certified test.
"""
import json, subprocess, sys
import numpy as np

path, ok = sys.argv[1], True


def frames(vf, w, h):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", vf, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, h, w, 3).astype(float)


def report(good, text):
    global ok
    ok &= good
    print("ok  " if good else "FAIL", text)


info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path],
                                 capture_output=True, check=True).stdout)
v = next(s for s in info["streams"] if s["codec_type"] == "video")
seconds, rate = float(info["format"]["duration"]), int(v["bit_rate"]) / 1e6
report((v["width"], v["height"]) in ((886, 1920), (1200, 1600), (1920, 1080)), f"size {v['width']}x{v['height']}")
report(15 <= seconds <= 30, f"length {seconds:.2f} s")
report(v["r_frame_rate"] == "30/1", f"frame rate {v['r_frame_rate']}")
report(10 <= rate <= 12, f"video bitrate {rate:.1f} Mbps")

a = frames("crop=886:1000:0:140,scale=177:200:flags=area", 177, 200)
still = np.abs(np.diff(a, axis=0)).mean((1, 2, 3)) < 0.35
runs, start = [], None
for i, s in enumerate([*still, False]):
    if s and start is None:
        start = i
    elif not s and start is not None:
        runs.append((start, i - start)); start = None
report(max((n for _, n in runs), default=0) <= 4, f"frozen frames (start, length): {runs}")

a = frames("scale=88:192:flags=area", 88, 192) / 255
linear = np.where(a <= .04045, a / 12.92, ((a + .055) / 1.055) ** 2.4)
luma = linear @ [.2126, .7152, .0722]
red = np.maximum(0, (a[..., 0] - a[..., 1] - a[..., 2]) * 320) * (a[..., 0] / (a.sum(3) + 1e-6) >= .8)


def swings(x, threshold, dark_only):
    extreme, direction, changed = x[0].copy(), np.zeros(x[0].shape, int), np.zeros(len(x))
    for i in range(1, len(x)):
        delta = x[i] - extreme
        counts = (np.minimum(x[i], extreme) < .8) | (not dark_only)
        up, down = (delta >= threshold) & counts & (direction <= 0), (-delta >= threshold) & counts & (direction >= 0)
        changed[i] = max(up.mean(), down.mean())
        direction = np.where(up, 1, np.where(down, -1, direction))
        extreme = np.where(up | down | ((direction > 0) & (x[i] > extreme)) | ((direction < 0) & (x[i] < extreme)), x[i], extreme)
    return np.where(changed > .25)[0]


for name, x, threshold, dark in (("brightness", luma, .1, True), ("red", red, 20, False)):
    hits = swings(x, threshold, dark)
    worst = max(int(((hits >= i) & (hits < i + 30)).sum()) for i in range(len(x)))
    report(worst <= 6, f"{name} swings in the worst second: {worst} (limit 6)")
sys.exit(not ok)
