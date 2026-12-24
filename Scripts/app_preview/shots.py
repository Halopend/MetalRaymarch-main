#!/usr/bin/env python3
"""Writes the harness render plans for the iPhone preview: shots.py WORKDIR

Run after soundtrack.py: features.json (one row per video frame) drives the
music-reactive scenes. Shots are named by the frame they start on in the cut.
"""
import json, shutil, sys
from pathlib import Path

work = Path(sys.argv[1]).resolve()
footage = work / "footage"
footage.mkdir(parents=True, exist_ok=True)
audio = json.loads((work / "features.json").read_text())

HANDLE = 8  # spare frames after each shot


def z(zoom, yaw=0, pitch=0):
    return dict(zoom=zoom, yaw=yaw, pitch=pitch)


def shot(scene, start, frames, a, b, phase=0, audio_frame=None):
    n = frames + HANDLE
    return dict(name=f"{start:03}", scene=scene, audioFrame=start if audio_frame is None else audio_frame,
                frames=n, preroll=30, phase=phase, keys=[dict(f=0, **a), dict(f=n, **b)])


def keyed(scene, start, frames, *keys):
    return dict(name=f"{start:03}", scene=scene, audioFrame=start, frames=frames, preroll=30, phase=0,
                keys=[dict(f=f, **k) for f, k in keys])


SCENES = [
    shot("Colours Melting", 0, 60, z(1), z(1.7, 8)),
    shot("Skeleton Accordian", 60, 30, z(1.1), z(1.5, 8)),
    shot("Good Luck", 90, 30, z(1), z(1.35, 4)),
    keyed("Menger Sponge", 120, 60, (0, z(1)), (32, z(1.1, 28, 8)), (59, z(2.2, 38, 12))),
    shot("Ladybug Two", 240, 30, z(1), z(1.4, 8)),
    shot("A Space Ring Odyssey", 270, 30, z(1), z(1.6, 4)),
    shot("Clipped", 300, 30, z(1), z(1.3)),
    shot("Blinky (Dusty Remix)", 330, 30, z(1), z(1.4, 8), phase=1),
    shot("The Eye", 390, 60, z(1), z(1.35), audio_frame=360),
    keyed("Clowning Around", 480, 120, (0, z(1)), (35, z(1.12)), (80, z(1.5, 14)), (119, z(2.4, 18))),
    shot("Fun Lab", 600, 30, z(1), z(1.3, 5)),
    shot("Goop", 660, 30, z(1), z(1.6)),
    shot("Crystal Palace", 690, 30, z(1.3, -6), z(1.7, 4)),
    shot("Wings", 720, 60, z(1), z(1.5, 6), phase=0.8, audio_frame=420),
    shot("Spiky", 750, 15, z(1.2, 6), z(1.4, 9), phase=1.2),
    shot("Disguise", 780, 30, z(1), z(1.3, 5), phase=0.7, audio_frame=660),
    shot("Start", 795, 15, z(1), z(1.3), audio_frame=735),
    shot("Buggy Groove", 810, 15, z(1), z(1.3)),
    keyed("Clowning Around", 840, 45, (0, z(1.6, -10)), (44, z(1.75, -13))),
]
# Outline scenes draw 1-pixel lines. Supersampling averages them to black, so
# render these at half size without it; the edit scales them up.
LINES = [
    shot("Tuned", 360, 30, z(1), z(1.3)),
    shot("Forward", 630, 30, z(1), z(1.3, 4)),
    shot("Noise Series", 735, 15, z(1), z(1.3)),
    shot("Tunnel", 765, 15, z(1), z(1.3)),
    shot("Warp V2", 825, 15, z(1), z(1.3, 5)),
]

base = dict(fps=30, ffmpeg=shutil.which("ffmpeg"), outDir=str(footage), audio=audio)
for name, shots, size in (("scenes", SCENES, dict(width=886, height=1920, supersample=2)),
                          ("lines", LINES, dict(width=443, height=960, supersample=1))):
    (work / f"{name}.json").write_text(json.dumps({**base, **size, "shots": shots}))
    print(f"{name}.json: {len(shots)} shots")
