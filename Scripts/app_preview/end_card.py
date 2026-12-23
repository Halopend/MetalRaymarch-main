#!/usr/bin/env python3
"""Draws the end card (icon + name) over a dimmed scene: end_card.py OUT.png"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H, ICON = 886, 1920, 380
REPO = Path(__file__).resolve().parents[2]


def font(size, weight):
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    values = []
    for axis in f.get_variation_axes():
        name = axis["name"].decode() if isinstance(axis["name"], bytes) else axis["name"]
        if "eight" in name:
            values.append(weight)
        elif "ptical" in name:
            values.append(min(max(size, axis["minimum"]), axis["maximum"]))
        else:
            values.append(axis["default"])
    f.set_variation_by_axes(values)
    return f


card = Image.new("RGBA", (W, H), (0, 0, 0, 150))
icon = Image.open(REPO / "Sources/IconSource/ICON Exports/ICON-iOS-Default-1024x1024@1x.png").convert("RGBA")
icon = icon.resize((ICON, ICON), Image.LANCZOS)
shadow = Image.new("RGBA", (W, H))
shadow.paste((0, 0, 0, 255), ((W - ICON) // 2, 640), icon.split()[3])
card.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(40)))
card.alpha_composite(icon, ((W - ICON) // 2, 620))
draw = ImageDraw.Draw(card)
draw.text((W / 2, 1070), "Threshold", font=font(128, 800), fill="white", anchor="ma")
draw.text((W / 2, 1225), "Living Fractals", font=font(60, 500), fill=(255, 255, 255, 235), anchor="ma")
card.save(sys.argv[1])
