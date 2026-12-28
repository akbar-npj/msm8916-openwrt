#!/usr/bin/env python3
"""Generate Docs/assets/download-latest.gif (animated flashy download button).

Requires Pillow and numpy; the generated GIF is committed so README rendering
does not depend on Python or local fonts.
"""
import math
import pathlib
import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE.parent / "Docs" / "assets" / "download-latest.gif"
FONT_DIR = pathlib.Path("/usr/share/fonts/google-noto")
FONT_MAIN = FONT_DIR / "NotoSans-ExtraBold.ttf"
FONT_SUB = FONT_DIR / "NotoSans-SemiBold.ttf"

W, H = 430, 64
S = 2
FRAMES = 24
DURATION = 50  # ms per frame -> 1.2 s loop

C1 = np.array([230, 0, 35], dtype=float)
C2 = np.array([255, 90, 0], dtype=float)
C3 = np.array([255, 157, 0], dtype=float)


def lerp(a, b, t):
    return a + (b - a) * t


def background(pulse):
    w, h = W * S, H * S
    yy, xx = np.mgrid[0:h, 0:w]
    t = np.clip((xx / (w - 1) + yy / (h - 1)) / 2.0, 0, 1)
    rgb = np.empty((h, w, 3), dtype=float)
    lo = t < 0.55
    tl = np.where(lo, t / 0.55, 0)
    th = np.where(lo, 0, (t - 0.55) / 0.45)
    for c in range(3):
        rgb[..., c] = np.where(lo,
                               lerp(C1[c], C2[c], tl),
                               lerp(C2[c], C3[c], th))
    rgb *= 1.0 + 0.10 * pulse
    rgb += (yy / h)[..., None] * 18.0 * (1.0 - yy / h)[..., None]
    return Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB").convert("RGBA")


def rounded_mask(w, h, radius):
    m = Image.new("L", (w, h), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, w - 1, h - 1], radius=radius, fill=255)
    return m


def draw_frame(i):
    phase = 2 * math.pi * i / FRAMES
    pulse = math.sin(phase)
    w, h = W * S, H * S
    frame = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    card_mask = rounded_mask(w, h, 15 * S)

    # Gradient body clipped to rounded corners.
    body = background(pulse)
    body.putalpha(card_mask)
    frame = Image.alpha_composite(frame, body)

    # Top glass highlight.
    hi = Image.new("L", (w, h), 0)
    ImageDraw.Draw(hi).rectangle([0, 0, w, 25 * S], fill=34)
    hi = ImageChops.multiply(hi, card_mask)
    frame = Image.alpha_composite(frame, Image.composite(
        Image.new("RGBA", (w, h), (255, 255, 255, 255)),
        Image.new("RGBA", (w, h), (255, 255, 255, 0)), hi))

    # Shine sweep moving across the button.
    x = -70 * S + (i % FRAMES) * (W + 120) * S / FRAMES
    poly = Image.new("L", (w, h), 0)
    pts = [(x, 0), (x + 36 * S, 0), (x + 16 * S, h), (x - 20 * S, h)]
    ImageDraw.Draw(poly).polygon(pts, fill=105)
    poly = ImageChops.multiply(poly, card_mask)
    frame = Image.alpha_composite(frame, Image.composite(
        Image.new("RGBA", (w, h), (255, 255, 255, 255)),
        Image.new("RGBA", (w, h), (255, 255, 255, 0)), poly))

    draw = ImageDraw.Draw(frame, "RGBA")

    # Pulsing border just inside the card edge.
    bw = max(2, int(round((2.2 + 1.8 * (0.5 + 0.5 * pulse)) * S)))
    border_col = (255, int(244 - 20 * (0.5 + 0.5 * pulse)), 168, 255)
    draw.rounded_rectangle([bw // 2, bw // 2, w - 1 - bw // 2, h - 1 - bw // 2],
                           radius=15 * S, outline=border_col, width=bw)

    # Translucent layers need explicit alpha_composite (ImageDraw on RGBA
    # replaces pixels instead of blending them).
    overlay = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)

    # Sparkles.
    for sx, sy, ph, r in ((404, 13, 0.0, 2.2), (416, 49, 0.4, 1.7), (389, 9, 0.7, 1.2)):
        tw = 0.5 + 0.5 * math.sin(phase * 2 + ph * 2 * math.pi)
        rr = (r * (0.7 + 0.6 * tw)) * S
        a = int(120 + 135 * tw)
        od.ellipse([sx * S - rr, sy * S - rr, sx * S + rr, sy * S + rr],
                   fill=(255, 243, 163, a))

    # Arrow circle glass.
    cx, cy, r = 34 * S, 32 * S, 20 * S
    od.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(255, 255, 255, 55))
    od.ellipse([cx - r, cy - r, cx + r, cy + r],
               outline=(255, 255, 255, 205), width=max(2, int(1.5 * S)))
    frame = Image.alpha_composite(frame, overlay)
    draw = ImageDraw.Draw(frame)

    # Bouncing download arrow.
    bounce = 2.0 + 2.5 * math.sin(phase * 2)
    ax = 34 * S
    top = (18 + bounce) * S
    bottom = (39 + bounce) * S
    head_y = (31 + bounce) * S
    lw = max(2, int(4.5 * S))
    draw.line([(ax, top), (ax, bottom)], fill=(255, 255, 255, 255), width=lw)
    draw.line([(24 * S, head_y), (ax, bottom), (44 * S, head_y)],
              fill=(255, 255, 255, 255), width=lw, joint="curve")
    for ex, ey in ((ax, top), (ax, bottom), (24 * S, head_y), (44 * S, head_y)):
        rr = lw / 2
        draw.ellipse([ex - rr, ey - rr, ex + rr, ey + rr], fill=(255, 255, 255, 255))

    # Labels.
    f_main = ImageFont.truetype(str(FONT_MAIN), 22 * S)
    f_sub = ImageFont.truetype(str(FONT_SUB), int(11.5 * S))
    draw.text((66 * S, 31 * S), "DOWNLOAD LATEST RELEASE",
              font=f_main, fill=(255, 255, 255, 255), anchor="ls",
              stroke_width=max(1, int(0.7 * S)), stroke_fill=(161, 18, 0, 255))
    draw.text((67 * S, 50 * S), "OpenWrt firmware • all boards • direct links",
              font=f_sub, fill=(255, 243, 163, 255), anchor="ls")

    small = frame.resize((W, H), Image.Resampling.LANCZOS)
    return small


def main():
    frames = [draw_frame(i) for i in range(FRAMES)]

    # Shared 255-colour palette with index 0 reserved for transparency.
    sample = Image.new("RGB", (W, len(frames) * H), (255, 255, 255))
    for n, fr in enumerate(frames):
        sample.paste(fr.convert("RGB"), (0, n * H))
    q = sample.quantize(colors=255, method=Image.Quantize.MEDIANCUT)
    pal = q.getpalette()[:255 * 3]
    palette = [255, 0, 255] + pal + [0] * (768 - 3 - len(pal))
    pal_img = Image.new("P", (1, 1))
    pal_img.putpalette(palette)

    gif_frames = []
    for fr in frames:
        rgb = fr.convert("RGB")
        p = rgb.quantize(palette=pal_img, dither=Image.Dither.NONE)
        data = bytearray(p.tobytes())
        alpha = fr.getchannel("A").tobytes()
        for idx, a in enumerate(alpha):
            if a < 128:
                data[idx] = 0
        out = Image.frombytes("P", (W, H), bytes(data))
        out.putpalette(palette)
        gif_frames.append(out)

    gif_frames[0].save(OUT, save_all=True, append_images=gif_frames[1:],
                       duration=DURATION, loop=0, transparency=0,
                       disposal=2, optimize=False)
    print("wrote", OUT, OUT.stat().st_size, "bytes")


if __name__ == "__main__":
    main()
