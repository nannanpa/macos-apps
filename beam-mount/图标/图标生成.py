#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""BeamMount 应用图标生成 — macOS 大苏尔风格 squircle
主题：手机 + 无线波纹 + 挂载箭头。沿用 macos-apps 项目配色（蓝 #2563EB）。
2× 超采样抗锯齿；输出 1024 母版 + 512 预览 + AppIcon.icns。
"""
from PIL import Image, ImageDraw
from pathlib import Path
import subprocess, shutil

OUT = Path(__file__).resolve().parent
FINAL = 1024
SS = 2
S = FINAL * SS
R = int(0.225 * S)

BLUE = "#2563EB"
BLUE_LT = "#93B4F7"
INK = "#1F2937"
WHITE = "#FFFFFF"


def squircle_mask(size, radius):
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, size, size], radius=radius, fill=255)
    return m


def make_master():
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    # 外框：白色 squircle 卡面
    d.rounded_rectangle([0, 0, S, S], radius=R, fill=WHITE)

    # 内嵌浅灰圆角面板，衬托主体
    pad = int(0.10 * S)
    d.rounded_rectangle([pad, pad, S - pad, S - pad], radius=int(0.14 * S), fill="#F1F5FB")

    # 手机轮廓（居中偏下）：圆角矩形机身 + 屏幕
    ph_w, ph_h = int(0.34 * S), int(0.56 * S)
    ph_x = (S - ph_w) // 2
    ph_y = int(0.30 * S)
    d.rounded_rectangle([ph_x, ph_y, ph_x + ph_w, ph_y + ph_h], radius=int(0.07 * S), fill=INK)
    scr = int(0.028 * S)
    d.rounded_rectangle(
        [ph_x + scr, ph_y + scr, ph_x + ph_w - scr, ph_y + ph_h - scr],
        radius=int(0.05 * S), fill=WHITE)
    # 听筒
    d.rounded_rectangle(
        [ph_x + ph_w // 2 - int(0.028 * S), ph_y + int(0.025 * S),
         ph_x + ph_w // 2 + int(0.028 * S), ph_y + int(0.038 * S)],
        radius=int(0.008 * S), fill=INK)
    # Home 指示条
    d.rounded_rectangle(
        [ph_x + ph_w // 2 - int(0.045 * S), ph_y + ph_h - int(0.055 * S),
         ph_x + ph_w // 2 + int(0.045 * S), ph_y + ph_h - int(0.045 * S)],
        radius=int(0.006 * S), fill="#D3D7DE")

    # 无线波纹：手机顶部三组同心弧（Beam = 定向波束）
    cx, cy = S // 2, int(0.30 * S)
    for i, r in enumerate((int(0.085 * S), int(0.145 * S), int(0.205 * S))):
        color = BLUE if i < 2 else BLUE_LT
        width = int(0.026 * S) if i < 2 else int(0.020 * S)
        # 上半圆弧：从 200° 到 340°（Math 坐标，PIL 角度顺时针；画上凸弧）
        d.arc([cx - r, cy - r, cx + r, cy + r], start=200, end=340, fill=color, width=width)

    # 挂载箭头：底部小圆点连一条向上箭头，指向手机（"挂到访达"的意象）
    ay = int(0.88 * S)
    d.ellipse([cx - int(0.022 * S), ay - int(0.022 * S),
               cx + int(0.022 * S), ay + int(0.022 * S)], fill=BLUE)
    d.line([cx, ay - int(0.03 * S), cx, int(0.80 * S)], fill=BLUE, width=int(0.018 * S))
    ah = int(0.80 * S)
    d.polygon([(cx, ah - int(0.035 * S)),
               (cx - int(0.035 * S), ah + int(0.015 * S)),
               (cx + int(0.035 * S), ah + int(0.015 * S))], fill=BLUE)

    return img.resize((FINAL, FINAL), Image.LANCZOS)


def make_iconset(master, iconset):
    if iconset.exists():
        shutil.rmtree(iconset)
    iconset.mkdir(parents=True)
    sizes = [(16, 1), (16, 2), (32, 1), (32, 2), (64, 1), (64, 2),
             (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
    for px, scale in sizes:
        actual = px * scale
        im = master.resize((actual, actual), Image.LANCZOS)
        name = f"icon_{px}x{px}" + ("@2x" if scale == 2 else "")
        im.save(iconset / f"{name}.png")


def main():
    master = make_master()
    master.save(OUT / "BeamMount-1024.png")
    master.resize((512, 512), Image.LANCZOS).save(OUT / "BeamMount-512.png")

    iconset = OUT / "AppIcon.iconset"
    make_iconset(master, iconset)
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(OUT / "AppIcon.icns")], check=True)
    print("生成完成：BeamMount-1024.png / BeamMount-512.png / AppIcon.icns")


if __name__ == "__main__":
    main()
