#!/usr/bin/env python3
"""Generate lcd-dashboard-icons.h: anti-aliased 4-bit icon alpha masks.

All shapes are drawn at 8x supersampling and box-averaged down to native
1x pixels, then packed two 4-bit alpha samples per byte.  The generated
header is committed so the OpenWrt build needs only a C compiler.
"""
import math
import pathlib
import sys
from PIL import Image, ImageDraw

OUT = pathlib.Path(__file__).resolve().parent.parent / "src" / "lcd-dashboard-icons.h"
S = 8
MASKS = []           # (name, width, height, bytes)


def p(v):
    return int(round(v * S))


def box(img, x0, y0, x1, y1, fill=255, radius=0.0, width=0.0):
    """Draw a (rounded) rectangle on the 1x coordinate grid; x1/y1 exclusive."""
    d = ImageDraw.Draw(img)
    coords = [p(x0), p(y0), p(x1) - 1, p(y1) - 1]
    w = max(1, p(width)) if width else 0
    if radius:
        d.rounded_rectangle(coords, radius=p(radius),
                            fill=None if w else fill,
                            outline=fill if w else None, width=w)
    else:
        if w:
            d.rectangle(coords, outline=fill, width=w)
        else:
            d.rectangle(coords, fill=fill)


def ellipse(img, cx, cy, rx, ry=None, fill=255):
    ry = rx if ry is None else ry
    d = ImageDraw.Draw(img)
    d.ellipse([p(cx - rx), p(cy - ry), p(cx + rx) - 1, p(cy + ry) - 1], fill=fill)


def line(img, pts, width=1.0, fill=255, joint="curve"):
    d = ImageDraw.Draw(img)
    d.line([(p(x), p(y)) for x, y in pts], fill=fill, width=max(1, p(width)), joint=joint)
    # Round caps for nicer small strokes.
    for x, y in (pts[0], pts[-1]):
        r = width / 2
        d.ellipse([p(x - r), p(y - r), p(x + r), p(y + r)], fill=fill)


def polygon(img, pts, fill=255):
    d = ImageDraw.Draw(img)
    d.polygon([(p(x), p(y)) for x, y in pts], fill=fill)


def arc(img, cx, cy, rx, ry, start, end, width=1.0, fill=255):
    d = ImageDraw.Draw(img)
    d.arc([p(cx - rx), p(cy - ry), p(cx + rx), p(cy + ry)],
          start=start, end=end, fill=fill, width=max(1, p(width)))


def finish(name, w, h, img=None):
    if img is None:
        img = Image.new("L", (w * S, h * S), 0)
    small = img.resize((w, h), Image.Resampling.BOX)
    data = bytearray()
    rowbytes = (w + 1) // 2
    for y in range(h):
        for x0 in range(0, w, 2):
            a = min(15, (small.getpixel((x0, y)) + 8) // 17)
            b = 0
            if x0 + 1 < w:
                b = min(15, (small.getpixel((x0 + 1, y)) + 8) // 17)
            data.append((a << 4) | b)
    MASKS.append((name, w, h, rowbytes, bytes(data)))
    return img


def finish_bits(name, w, h, bits):
    rowbytes = (w + 1) // 2
    MASKS.append((name, w, h, rowbytes, bytes(bits)))


def finish_alpha(name, rows):
    """Pack an explicit 4-bit alpha matrix (rows of 0..15)."""
    h = len(rows)
    w = len(rows[0])
    data = bytearray()
    for row in rows:
        for x in range(0, w, 2):
            hi = max(0, min(15, row[x]))
            lo = max(0, min(15, row[x + 1])) if x + 1 < w else 0
            data.append((hi << 4) | lo)
    MASKS.append((name, w, h, (w + 1) // 2, bytes(data)))


def polygon_bits(w, h, pts):
    """Rasterise a polygon directly at native pixel centres with SxS coverage.

    PIL's polygon rasteriser is off by a subpixel at these tiny sizes and turns
    even-width shafts into asymmetric soft edges.  Sampling each pixel at
    SxS subpixel centres keeps horizontal/vertical edges fully solid and makes
    both sides of the arrows identical.
    """
    def inside(x, y):
        hit = False
        j = len(pts) - 1
        for i, (xi, yi) in enumerate(pts):
            xj, yj = pts[j]
            if ((yi > y) != (yj > y)) and \
               (x < (xj - xi) * (y - yi) / (yj - yi) + xi):
                hit = not hit
            j = i
        return hit

    out = bytearray()
    for y in range(h):
        for x0 in range(0, w, 2):
            vals = []
            for x in (x0, x0 + 1):
                if x >= w:
                    vals.append(0)
                    continue
                count = 0
                for sy in range(S):
                    ly = y + (sy + 0.5) / S
                    for sx in range(S):
                        lx = x + (sx + 0.5) / S
                        if inside(lx, ly):
                            count += 1
                vals.append(min(15, (count * 15 + (S * S) // 2) // (S * S)))
            out.append((vals[0] << 4) | vals[1])
    return bytes(out)


def new(w, h):
    return Image.new("L", (w * S, h * S), 0)


def build_masks():
    # ---- signal bars: 5px wide, four heights -----------------------------
    for h in (5, 9, 13, 17):
        im = new(5, h)
        box(im, 0, 0, 5, h, radius=1.0)
        finish(f"icon_signal_{h}", 5, h, im)

    # ---- SIM card outline, two internal contact styles + slash -----------
    for style in ("classic", "modern"):
        w, h = 15, 19
        im = new(w, h)
        # Card with clipped top-right corner.
        polygon(im, [(1, 1), (10, 1), (13, 4), (13, 18), (1, 18)], 255)
        polygon(im, [(2, 2), (9.6, 2), (12, 4.4), (12, 17), (2, 17)], 0)
        if style == "classic":
            for y in (7, 10, 13):
                box(im, 4, y, 8, y + 1, radius=0.3)
        else:
            for y in (7, 10, 13):
                box(im, 4, y, 7, y + 2, radius=0.4)
                box(im, 8, y, 11, y + 2, radius=0.4)
        finish(f"icon_sim_{style}", w, h, im)

    w, h = 15, 19
    im = new(w, h)
    line(im, [(12, 4), (3, 15.5)], width=1.3)
    finish("icon_slash", w, h, im)

    # ---- Wi-Fi arcs (classic) --------------------------------------------
    # Thicker 2.4px arcs and a larger dot so the icon has the same visual
    # weight as the SIM/battery/thermometer tiles on a dark background.
    w, h = 18, 18
    im = new(w, h)
    for r in (3.6, 7.7, 11.8):
        arc(im, 9, 15.0, r, r, 225, 315, width=2.4)
    ellipse(im, 9, 15.0, 1.8, 1.8)
    finish("icon_wifi", w, h, im)

    # ---- Wi-Fi router + phone (modern), three face states ----------------
    for state in ("idle", "connected", "error"):
        w, h = 23, 15
        im = new(w, h)
        # Monitor/router outline and stand.
        box(im, 0.8, 0.8, 13.2, 10.8, radius=1.6, width=1.5)
        box(im, 5.8, 10.6, 8.2, 12.6, radius=0.4)
        box(im, 2.5, 12.6, 11.5, 14.2, radius=0.8)
        # Face.
        ellipse(im, 5.0, 4.3, 1.0, 1.0)
        ellipse(im, 9.0, 4.3, 1.0, 1.0)
        if state == "connected":
            arc(im, 7.0, 6.0, 2.4, 2.2, 20, 160, width=1.0)
        elif state == "error":
            arc(im, 7.0, 8.3, 2.4, 2.2, 200, 340, width=1.0)
        else:
            line(im, [(4.7, 6.8), (9.3, 6.8)], width=1.0)
        # Phone to the right.
        box(im, 15.0, 2.0, 22.0, 13.2, radius=1.5, width=1.3)
        line(im, [(17.5, 3.6), (19.5, 3.6)], width=0.7)
        ellipse(im, 18.5, 11.4, 0.55, 0.55)
        if state == "error":
            line(im, [(15.2, 12.2), (21.8, 3.0)], width=1.2)
        finish(f"icon_wifi_devices_{state}", w, h, im)

    # ---- traffic arrows --------------------------------------------------
    # 11x16 matches the battery/thermometer height and centres cleanly in the
    # 32px tile as a pair (4px margins, 2px gap).  The shaft is a whole number
    # of solid pixels (3px / 5px) so the classic MF601 arrows stay crisp.
    def arrow(up, thick, w=11, h=16):
        half = 2.5 if thick else 1.5
        cx = w / 2.0
        base = 6.0
        pts_up = [
            (cx, 0.0), (w, base), (cx + half, base),
            (cx + half, h), (cx - half, h), (cx - half, base), (0.0, base),
        ]
        pts = pts_up if up else [(x, h - y) for x, y in pts_up]
        finish_bits(f"icon_arrow_{'up' if up else 'down'}"
                    f"_{'thick' if thick else 'thin'}",
                    w, h, polygon_bits(w, h, pts))

    for up in (True, False):
        arrow(up, False)
        arrow(up, True)

    # ---- charging lightning bolt -----------------------------------------
    # 9x12 zig-zag lightning bolt (traced from DejaVu Sans U+26A1).
    # The old 9x12 polygon was a symmetric diamond that read as an arrow.
    finish_alpha("icon_bolt", [
        [0, 0, 0, 0, 0, 0, 0, 4, 6],
        [0, 0, 0, 0, 0, 0, 8, 7, 0],
        [0, 0, 0, 0, 3, 12, 6, 0, 0],
        [0, 0, 0, 7, 14, 4, 0, 0, 0],
        [0, 3, 12, 15, 2, 0, 0, 0, 0],
        [0, 8, 13, 14, 12, 9, 5, 2, 0],
        [0, 0, 0, 2, 4, 14, 15, 8, 0],
        [0, 0, 0, 0, 5, 13, 6, 0, 0],
        [0, 0, 0, 7, 13, 3, 0, 0, 0],
        [0, 0, 8, 9, 0, 0, 0, 0, 0],
        [0, 7, 5, 0, 0, 0, 0, 0, 0],
        [5, 2, 0, 0, 0, 0, 0, 0, 0],
    ])

    # ---- classic padlock -------------------------------------------------
    w, h = 14, 19
    im = new(w, h)
    box(im, 2.4, 0.3, 11.6, 12.0, radius=4.5, width=1.4)
    box(im, 0, 8.0, 14, 19, radius=1.5)
    ellipse(im, 7, 12.2, 1.35, 1.35, fill=0)
    box(im, 6.2, 12.4, 7.8, 15.6, radius=0.4, fill=0)
    finish("icon_vpn_lock", w, h, im)

    # ---- modern shield + padlock ----------------------------------------
    w, h = 18, 17
    im = new(w, h)
    outer = [(9, 0.3), (16.5, 2.4), (16.5, 8.5), (15.8, 11.0),
             (14.0, 13.0), (11.5, 14.8), (9, 16.2), (6.5, 14.8),
             (4.0, 13.0), (2.2, 11.0), (1.5, 8.5), (1.5, 2.4)]
    polygon(im, outer, 255)
    inner = [(9, 1.9), (14.8, 3.5), (14.8, 8.5), (14.2, 10.5),
             (12.7, 12.1), (10.7, 13.6), (9, 14.6), (7.3, 13.6),
             (5.3, 12.1), (3.8, 10.5), (3.2, 8.5), (3.2, 3.5)]
    polygon(im, inner, 0)
    # Padlock.
    box(im, 7.4, 5.4, 10.6, 8.4, radius=1.5, width=1.0)
    box(im, 5.6, 7.0, 12.4, 13.8, radius=1.0)
    ellipse(im, 9, 10.0, 0.9, 0.9, fill=0)
    box(im, 8.4, 10.2, 9.6, 12.2, radius=0.3, fill=0)
    finish("icon_vpn_shield", w, h, im)

    # ---- envelopes -------------------------------------------------------
    w, h = 16, 14
    im = new(w, h)
    box(im, 0.5, 2.5, 15.5, 13.5, radius=1.5, width=1.2)
    line(im, [(1.5, 4.0), (8, 8.5), (14.5, 4.0)], width=1.0)
    finish("icon_sms", w, h, im)

    # ---- classic phone ---------------------------------------------------
    w, h = 12, 19
    im = new(w, h)
    box(im, 1.0, 1.0, 11.0, 18.0, radius=2.0, width=1.25)
    line(im, [(4.5, 3.3), (7.5, 3.3)], width=0.9)
    ellipse(im, 6.0, 15.6, 0.75, 0.75)
    finish("icon_phone_classic", w, h, im)

    # ---- modern handset --------------------------------------------------
    w, h = 16, 16
    im = new(w, h)
    # Curved receiver: two rounded ends joined by a diagonal bar.
    line(im, [(4.1, 4.6), (11.4, 11.5)], width=3.6)
    ellipse(im, 3.4, 3.4, 3.2, 2.5)
    ellipse(im, 12.6, 12.6, 3.2, 2.5)
    # Round the ends and trim the outer corners for a handset silhouette.
    ellipse(im, 4.7, 0.8, 2.2, 1.7, fill=255)
    ellipse(im, 11.3, 15.2, 2.2, 1.7, fill=255)
    finish("icon_phone_modern", w, h, im)

    # ---- thermometer for the hottest-temperature tile -------------------
    w, h = 14, 19
    im = new(w, h)
    box(im, 4.6, 0.8, 9.4, 15.0, radius=2.4)
    ellipse(im, 7.0, 14.6, 4.2, 4.2)
    for y in (4.0, 7.0, 10.0):
        box(im, 9.8, y, 12.5, y + 1.0, radius=0.4)
    finish("icon_temp", w, h, im)

    # ---- small downward arrow used by modern SMS/call alerts -------------
    w, h = 8, 7
    im = new(w, h)
    polygon(im, [(2.8, 0.2), (5.2, 0.2), (5.2, 3.0), (7.6, 3.0),
                 (4.0, 6.8), (0.4, 3.0), (2.8, 3.0)])
    finish("icon_down_arrow", w, h, im)


def emit():
    lines = [
        "/* Generated by tools/gen-icons.py; anti-aliased 4-bit alpha masks. */",
        "#ifndef LCD_DASHBOARD_ICONS_H",
        "#define LCD_DASHBOARD_ICONS_H",
        "",
        "#include <stdint.h>",
        "",
        "struct lcd_icon {",
        "\tuint16_t offset;",
        "\tuint8_t width, height, rowbytes;",
        "};",
        "",
    ]
    data = bytearray()
    entries = []
    for name, w, h, rowbytes, bits in MASKS:
        off = len(data)
        data.extend(bits)
        if off > 0xffff:
            raise SystemExit("icon bitmap too large for uint16_t offsets")
        entries.append((name, w, h, rowbytes, bits, off))
    lines.append("static const uint8_t lcd_icon_bitmap[%d] = {" % len(data))
    for i in range(0, len(data), 16):
        lines.append("  " + ", ".join("0x%02x" % b for b in data[i:i + 16]) + ",")
    lines.append("};")
    lines.append("")
    for _name, w, h, rowbytes, _bits, off in entries:
        cname = _name.replace("icon_", "ico_", 1)
        lines.append("static const struct lcd_icon %s = { %d, %d, %d, %d };"
                     % (cname, off, w, h, rowbytes))
    lines += ["", "#endif /* LCD_DASHBOARD_ICONS_H */", ""]
    OUT.write_text("\n".join(lines))
    print("wrote", OUT, "masks", len(entries), "bytes", len(data), file=sys.stderr)
    return entries


def contact_sheet(entries, path="/tmp/opencode/lcd-icons-sheet.png"):
    scale = 6
    pad = 4
    cols = 6
    rows = math.ceil(len(entries) / cols)
    cw = max(m[1] for m in entries) + pad * 2
    ch = max(m[2] for m in entries) + pad * 2
    sheet = Image.new("RGB", (cols * cw * scale, rows * ch * scale), (16, 16, 16))
    for i, (name, w, h, rowbytes, bits, _off) in enumerate(entries):
        ox = (i % cols) * cw
        oy = (i // cols) * ch
        img = Image.new("RGB", (w, h), (16, 16, 16))
        for y in range(h):
            for x in range(w):
                b = bits[y * rowbytes + x // 2]
                a = (b & 0xf) if x & 1 else (b >> 4)
                if a:
                    c = (63, 179, 79)
                    img.putpixel((x, y), tuple((16 * (15 - a) + v * a) // 15 for v in c))
        img = img.resize((w * scale, h * scale), Image.Resampling.NEAREST)
        sheet.paste(img, ((ox + pad) * scale, (oy + pad) * scale))
    sheet.save(path)
    print("wrote", path)


if __name__ == "__main__":
    build_masks()
    entries = emit()
    contact_sheet(entries)
