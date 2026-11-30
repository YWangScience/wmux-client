#!/usr/bin/env python3
"""Render the wmux Remote app icons (design/icons/*.svg) to PNG with headless Chrome + sips.

Usage:  python3 design/icons/render.py [id ...]      (no ids = all 17)

Outputs (in design/icons/out/):
  <id>-1024.png                                   full-bleed square master
  android/<id>/mipmap-<dpi>/ic_launcher_<id>.png   48/72/96/144/192 px square, full-bleed
  android/<id>/mipmap-<dpi>/ic_launcher_<id>_round.png   same art clipped to a circle
  mac/<id>-1024.png                               824 px continuous-corner squircle + shadow on transparent 1024
  contact-sheet.png                               all icons at 192 px and 48 px
"""
import math
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
IDS = ["default", "cute", "cool", "gold", "silver", "macaron", "minimal", "sparkle", "neon",
       "flower", "fruit", "robot", "otter", "wheat", "pixel", "galaxy", "ocean"]
MAC_ZOOM = 1.12
DPIS = [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)]

TMP = tempfile.mkdtemp(prefix="wmux-icons-")


def chrome_shot(html, png, w, h):
    page = os.path.join(TMP, "page.html")
    with open(page, "w") as f:
        f.write(html)
    shot = os.path.join(TMP, "shot.png")
    if os.path.exists(shot):
        os.remove(shot)
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
                    "--force-device-scale-factor=1", "--default-background-color=00000000",
                    f"--window-size={w},{h}", f"--screenshot={shot}", "file://" + page],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.makedirs(os.path.dirname(png), exist_ok=True)
    shutil.move(shot, png)


def page(body, w=1024, h=1024, extra_css=""):
    return ("<!doctype html><html><head><meta charset='utf-8'><style>"
            f"html,body{{margin:0;padding:0;background:transparent;width:{w}px;height:{h}px;overflow:hidden}}"
            f"img{{display:block}}{extra_css}</style></head><body>{body}</body></html>")


def squircle_polygon(size, n=5.0, steps=720):
    """Superellipse |x|^n + |y|^n = 1 (≈ Apple continuous corners) as a CSS polygon()."""
    a = size / 2.0
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = a + a * math.copysign(abs(c) ** (2 / n), c)
        y = a + a * math.copysign(abs(s) ** (2 / n), s)
        pts.append(f"{x:.1f}px {y:.1f}px")
    return "polygon(" + ",".join(pts) + ")"


def sips(src, dst, px):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    subprocess.run(["sips", "-z", str(px), str(px), src, "--out", dst],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def render(icon):
    svg = "file://" + os.path.join(HERE, icon + ".svg")
    master = os.path.join(OUT, f"{icon}-1024.png")
    chrome_shot(page(f"<img src='{svg}' width='1024' height='1024'>"), master, 1024, 1024)

    rnd = os.path.join(TMP, f"{icon}-round.png")
    chrome_shot(page(f"<img src='{svg}' width='1024' height='1024' style='border-radius:50%'>"), rnd, 1024, 1024)

    for dpi, px in DPIS:
        d = os.path.join(OUT, "android", icon, f"mipmap-{dpi}")
        sips(master, os.path.join(d, f"ic_launcher_{icon}.png"), px)
        sips(rnd, os.path.join(d, f"ic_launcher_{icon}_round.png"), px)

    # macOS: 824 px body centred in 1024 (macOS icon grid), continuous corners, soft shadow.
    # The art is zoomed by MAC_ZOOM (crops only the outer bleed, never the central 66 %) so the motif
    # fills the Mac squircle about as much as the original make-icon.swift icon did.
    art = round(824 * MAC_ZOOM)
    off = (824 - art) / 2
    css = (".wrap{position:absolute;left:100px;top:100px;width:824px;height:824px;"
           "filter:drop-shadow(0 10px 14px rgba(0,0,0,.35))}"
           f".clip{{position:relative;width:824px;height:824px;overflow:hidden;clip-path:{squircle_polygon(824)}}}"
           f".clip img{{position:absolute;left:{off}px;top:{off}px}}")
    chrome_shot(page(f"<div class='wrap'><div class='clip'><img src='{svg}' width='{art}' height='{art}'></div></div>",
                     extra_css=css),
                os.path.join(OUT, "mac", f"{icon}-1024.png"), 1024, 1024)
    print("rendered", icon)


def contact_sheet():
    cols = 6
    rows = math.ceil(len(IDS) / cols)
    cw, ch = 300, 330
    w, h = cols * cw + 40, rows * ch + 40
    cells = []
    for icon in IDS:
        a = f"file://{OUT}/android/{icon}"
        cells.append(
            "<div class='c'>"
            f"<img src='{a}/mipmap-xxxhdpi/ic_launcher_{icon}.png' width='192' height='192'>"
            "<div class='small'>"
            f"<img src='{a}/mipmap-mdpi/ic_launcher_{icon}.png' width='48' height='48'>"
            f"<img src='{a}/mipmap-mdpi/ic_launcher_{icon}_round.png' width='48' height='48'>"
            f"<img src='file://{OUT}/mac/{icon}-1024.png' width='64' height='64' style='margin-top:-8px'>"
            "</div>"
            f"<div class='n'>{icon}</div></div>")
    css = ("body{background:#ECEEF1 !important;font:600 20px -apple-system,Helvetica,sans-serif;color:#222}"
           ".g{display:grid;grid-template-columns:repeat(%d,%dpx);padding:20px}" % (cols, cw) +
           f".c{{height:{ch}px;display:flex;flex-direction:column;align-items:center}}"
           ".c>img{border-radius:40px}"
           ".small{display:flex;gap:14px;align-items:center;margin-top:10px;height:56px}"
           ".n{margin-top:6px}")
    chrome_shot(page(f"<div class='g'>{''.join(cells)}</div>", w, h, css),
                os.path.join(OUT, "contact-sheet.png"), w, h)
    print("rendered contact-sheet.png")


if __name__ == "__main__":
    for icon in (sys.argv[1:] or IDS):
        render(icon)
    contact_sheet()
    shutil.rmtree(TMP, ignore_errors=True)
