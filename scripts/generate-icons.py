#!/usr/bin/env python3
"""Generate P2WLAN brand app and tray icon assets.

Visual system (original P2WLAN double-ring artwork):
- app: deep navy/violet tile with the cyan -> blue -> violet double-ring ribbon
  and two glowing endpoint nodes; macOS/iOS deliverables are full-bleed opaque
  square masters for system masking, while Windows/Android/Harmony use the
  rounded-tile variant with transparent corners;
- tray: a separate bold optical weight for 16-32 px. macOS builds are pure
  black-alpha template silhouettes (off/busy/on/attention differ by shape),
  so AppKit tints them in light and dark menu bars;
- small icon sizes use a compact ribbon weight instead of shrinking the full
  detailed master, keeping the double-ring silhouette legible at 16 px.
"""

from __future__ import annotations

import math
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
FLUTTER_ROOT = ROOT / "apps" / "flutter_client"
FLUTTER_ASSETS = FLUTTER_ROOT / "assets"
MACOS_APPICON_DIR = (
    FLUTTER_ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
)
IOS_APPICON_DIR = (
    FLUTTER_ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
)
ANDROID_RES_DIR = FLUTTER_ROOT / "android" / "app" / "src" / "main" / "res"
WINDOWS_RES_DIR = FLUTTER_ROOT / "windows" / "runner" / "resources"
HARMONY_APPICON = (
    FLUTTER_ROOT / "harmony" / "AppScope" / "resources" / "base" / "media" / "app_icon.png"
)
CLIENT_TRAY_ASSETS = ROOT / "client" / "tray" / "assets"

SOURCE_SIZE = 1024
START = (71, 249, 218)
MID = (123, 206, 255)
END = (172, 146, 255)
DEEP_START = (0, 108, 97)
DEEP_MID = (36, 88, 166)
DEEP_END = (86, 66, 184)
NODE = (255, 255, 255)
DARK_BG_START = (8, 22, 42)
DARK_BG_MID = (17, 42, 76)
DARK_BG_END = (37, 35, 86)
TEMPLATE_INK = (0, 0, 0, 255)

APP_ICON_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
  <defs>
    <linearGradient id="tile" x1="0" y1="0" x2="512" y2="512" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#08162a"/>
      <stop offset="0.56" stop-color="#112a4c"/>
      <stop offset="1" stop-color="#252356"/>
    </linearGradient>
    <radialGradient id="glowA" cx="0" cy="0" r="1" gradientTransform="translate(132 126) rotate(42) scale(260 190)" gradientUnits="userSpaceOnUse">
      <stop stop-color="#47f9da" stop-opacity="0.20"/>
      <stop offset="1" stop-color="#47f9da" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glowB" cx="0" cy="0" r="1" gradientTransform="translate(388 392) rotate(-135) scale(260 190)" gradientUnits="userSpaceOnUse">
      <stop stop-color="#ac92ff" stop-opacity="0.22"/>
      <stop offset="1" stop-color="#ac92ff" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="ribbon" x1="51" y1="256" x2="461" y2="256" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#47f9da"/>
      <stop offset="0.5" stop-color="#7bceff"/>
      <stop offset="1" stop-color="#ac92ff"/>
    </linearGradient>
  </defs>
  <rect width="512" height="512" rx="112" fill="url(#tile)"/>
  <rect width="512" height="512" rx="112" fill="url(#glowA)"/>
  <rect width="512" height="512" rx="112" fill="url(#glowB)"/>
  <path d="M256 256C221 203 184 179 126 179C77 179 51 222 51 256C51 290 77 333 126 333C184 333 221 309 256 256C291 203 328 179 386 179C435 179 461 222 461 256C461 290 435 333 386 333C328 333 291 309 256 256Z" fill="none" stroke="url(#ribbon)" stroke-opacity="0.12" stroke-width="74" stroke-linecap="round" stroke-linejoin="round"/>
  <path d="M256 256C221 203 184 179 126 179C77 179 51 222 51 256C51 290 77 333 126 333C184 333 221 309 256 256C291 203 328 179 386 179C435 179 461 222 461 256C461 290 435 333 386 333C328 333 291 309 256 256Z" fill="none" stroke="url(#ribbon)" stroke-width="52" stroke-linecap="round" stroke-linejoin="round"/>
  <path d="M256 256C221 203 184 179 126 179C77 179 51 222 51 256C51 290 77 333 126 333C184 333 221 309 256 256C291 203 328 179 386 179C435 179 461 222 461 256C461 290 435 333 386 333C328 333 291 309 256 256Z" fill="none" stroke="#ffffff" stroke-opacity="0.26" stroke-width="9" stroke-linecap="round" stroke-linejoin="round"/>
  <g fill="#ffffff" stroke="url(#ribbon)" stroke-width="12">
    <circle cx="51" cy="256" r="24"/>
    <circle cx="461" cy="256" r="24"/>
  </g>
</svg>
"""


def ensure_dirs() -> None:
    for directory in [
        FLUTTER_ASSETS,
        MACOS_APPICON_DIR,
        IOS_APPICON_DIR,
        WINDOWS_RES_DIR,
        HARMONY_APPICON.parent,
        CLIENT_TRAY_ASSETS,
    ]:
        directory.mkdir(parents=True, exist_ok=True)


def mix(a: tuple[int, int, int], b: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def ribbon_color_at(t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    if t <= 0.5:
        return mix(START, MID, t * 2)
    return mix(MID, END, (t - 0.5) * 2)


def gradient_image(
    size: int,
    stops: list[tuple[float, tuple[int, int, int]]],
    vertical: bool = False,
) -> Image.Image:
    strip = Image.new("RGB", (size, 1) if not vertical else (1, size))
    pixels = strip.load()
    for i in range(size):
        t = i / max(1, size - 1)
        left = stops[0]
        right = stops[-1]
        for j in range(len(stops) - 1):
            if stops[j][0] <= t <= stops[j + 1][0]:
                left, right = stops[j], stops[j + 1]
                break
        span = max(1e-6, right[0] - left[0])
        color = mix(left[1], right[1], (t - left[0]) / span)
        if vertical:
            pixels[0, i] = color
        else:
            pixels[i, 0] = color
    return strip.resize((size, size), Image.Resampling.BILINEAR).convert("RGBA")


def rounded_mask(size: int, box: tuple[int, int, int, int], radius: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=radius, fill=255)
    return mask


def rounded_tile(size: int) -> Image.Image:
    """Dark full-bleed background with corner-alpha control for system masks."""
    bg = gradient_image(
        size,
        [(0.0, DARK_BG_START), (0.56, DARK_BG_MID), (1.0, DARK_BG_END)],
        vertical=False,
    )
    diag = gradient_image(
        size,
        [(0.0, (8, 22, 42)), (0.5, (17, 42, 76)), (1.0, (37, 35, 86))],
        vertical=True,
    )
    bg = Image.blend(bg, diag, 0.42)

    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    glow_draw = ImageDraw.Draw(glow)
    glow_draw.ellipse(
        (-size * 0.3, -size * 0.28, size * 0.58, size * 0.55),
        fill=(*START, 48),
    )
    glow_draw.ellipse(
        (size * 0.44, size * 0.48, size * 1.24, size * 1.2),
        fill=(*END, 52),
    )
    glow = glow.filter(ImageFilter.GaussianBlur(size * 0.14))
    bg.alpha_composite(glow)
    return bg


def lemniscate_points(
    center: tuple[float, float],
    radius_x: float,
    radius_y: float,
    count: int = 420,
) -> list[tuple[float, float]]:
    cx, cy = center
    points: list[tuple[float, float]] = []
    for i in range(count + 1):
        t = (i / count) * math.tau
        points.append((cx + radius_x * math.sin(t), cy + radius_y * math.sin(t) * math.cos(t)))
    return points


def draw_thick_path(
    draw: ImageDraw.ImageDraw,
    points: list[tuple[float, float]],
    width: int,
    fill: int | tuple[int, int, int, int] = 255,
) -> None:
    """Union of segment quads and round joins (avoids Pillow thick-line holes)."""
    radius = max(0.5, width / 2)
    for start, end in zip(points, points[1:]):
        draw.line([start, end], fill=fill, width=width)
    for x, y in points:
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=fill)


def path_mask(
    size: int,
    points: list[tuple[float, float]],
    width: int,
    *,
    y_offset: float = 0.0,
) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    shifted = [(x, y + y_offset) for x, y in points]
    draw_thick_path(draw, shifted, width, 255)
    return mask


def composite_masked_gradient(
    canvas: Image.Image,
    mask: Image.Image,
    colors: list[tuple[float, tuple[int, int, int]]],
    alpha: int = 255,
) -> None:
    size = canvas.size[0]
    gradient = gradient_image(size, colors)
    if alpha < 255:
        gradient.putalpha(mask.point(lambda v: round(v * alpha / 255)))
    else:
        gradient.putalpha(mask)
    canvas.alpha_composite(gradient)


def draw_app_mark(
    canvas: Image.Image,
    *,
    full_bleed: bool,
    compact: bool,
) -> None:
    size = canvas.size[0]
    scale = size / SOURCE_SIZE

    def u(value: float) -> int:
        return round(value * scale)

    center = (u(512), u(512))
    radius_x = u(292 if compact else 300)
    radius_y = u(190 if compact else 184)
    points = lemniscate_points(center, radius_x, radius_y, count=300)

    band = u(128 if compact else 108)
    glow = u(186 if compact else 154)
    halo_mask = path_mask(size, points, glow)
    composite_masked_gradient(
        canvas,
        halo_mask,
        [(0.0, START), (0.5, MID), (1.0, END)],
        38 if not compact else 32,
    )

    band_mask = path_mask(size, points, band)
    composite_masked_gradient(
        canvas,
        band_mask,
        [(0.0, START), (0.5, MID), (1.0, END)],
        255,
    )

    if not compact:
        # Soft inner highlight + fine parallel filaments suggest a woven ribbon
        # at large sizes; small sizes keep the bold two-loop silhouette.
        for offset, width, alpha in [
            (-u(24), u(12), 42),
            (-u(12), u(5), 34),
            (u(12), u(5), 26),
            (u(24), u(12), 30),
        ]:
            filament = path_mask(size, points, max(1, width), y_offset=offset)
            composite_masked_gradient(
                canvas,
                filament,
                [(0.0, (235, 255, 250)), (0.5, (220, 242, 255)), (1.0, (240, 232, 255))],
                alpha,
            )
    else:
        core = path_mask(size, points, max(2, round(band * 0.26)), y_offset=-scale * 12)
        composite_masked_gradient(
            canvas,
            core,
            [(0.0, (235, 255, 250)), (0.5, (220, 242, 255)), (1.0, (240, 232, 255))],
            58,
        )

    node_r = u(50 if compact else 42)
    ring_r = u(15 if compact else 13)
    for x in (center[0] - radius_x, center[0] + radius_x):
        point = (x, center[1])
        halo = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        halo_draw = ImageDraw.Draw(halo)
        halo_draw.ellipse(
            (
                point[0] - node_r * 1.55,
                point[1] - node_r * 1.55,
                point[0] + node_r * 1.55,
                point[1] + node_r * 1.55,
            ),
            fill=(*START, 70),
        )
        halo = halo.filter(ImageFilter.GaussianBlur(node_r * 0.45))
        canvas.alpha_composite(halo)
        draw = ImageDraw.Draw(canvas)
        draw.ellipse(
            (
                point[0] - node_r,
                point[1] - node_r,
                point[0] + node_r,
                point[1] + node_r,
            ),
            fill=(*NODE, 255),
            outline=(*START, 255),
            width=ring_r,
        )
        draw.ellipse(
            (
                point[0] - node_r * 0.28,
                point[1] - node_r * 0.28,
                point[0] + node_r * 0.28,
                point[1] + node_r * 0.28,
            ),
            fill=(*MID, 255),
        )


def make_app_icon(
    size: int,
    *,
    full_bleed: bool = False,
    compact: bool = False,
) -> Image.Image:
    supersample = 2 if size >= 512 else 4
    canvas_size = size * supersample
    canvas = rounded_tile(canvas_size)
    draw_app_mark(canvas, full_bleed=full_bleed, compact=compact)
    result = canvas.resize((size, size), Image.Resampling.LANCZOS)
    if full_bleed:
        return result.convert("RGB").convert("RGBA")
    margin = round(canvas_size * 0.088)
    radius = round(canvas_size * 0.224)
    mask = rounded_mask(
        canvas_size,
        (margin, margin, canvas_size - margin, canvas_size - margin),
        radius,
    )
    # A soft edge shadow is visible only for rounded-tile platforms.
    shadow = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_draw.rounded_rectangle(
        (
            margin,
            margin + round(canvas_size * 0.014),
            canvas_size - margin,
            canvas_size - margin + round(canvas_size * 0.014),
        ),
        radius=radius,
        fill=(3, 10, 24, 96),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(canvas_size * 0.018))
    out = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    out.alpha_composite(shadow)
    clipped = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    clipped = Image.composite(canvas, clipped, mask)
    out.alpha_composite(clipped)
    border = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    border_draw = ImageDraw.Draw(border)
    border_draw.rounded_rectangle(
        (
            margin + round(canvas_size * 0.006),
            margin + round(canvas_size * 0.006),
            canvas_size - margin - round(canvas_size * 0.006),
            canvas_size - margin - round(canvas_size * 0.006),
        ),
        radius=max(1, radius - round(canvas_size * 0.006)),
        outline=(205, 229, 255, 70),
        width=max(1, round(canvas_size * 0.004)),
    )
    out.alpha_composite(border)
    return out.resize((size, size), Image.Resampling.LANCZOS)


def make_rounded_app_master() -> Image.Image:
    size = SOURCE_SIZE
    canvas_size = size * 2
    canvas = rounded_tile(canvas_size)
    draw_app_mark(canvas, full_bleed=False, compact=False)
    margin = round(canvas_size * 0.088)
    radius = round(canvas_size * 0.224)
    mask = rounded_mask(
        canvas_size,
        (margin, margin, canvas_size - margin, canvas_size - margin),
        radius,
    )
    shadow = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (
            margin,
            margin + round(canvas_size * 0.012),
            canvas_size - margin,
            canvas_size - margin + round(canvas_size * 0.012),
        ),
        radius=radius,
        fill=(3, 10, 24, 96),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(canvas_size * 0.016))
    out = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    out.alpha_composite(shadow)
    clipped = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    clipped = Image.composite(canvas, clipped, mask)
    out.alpha_composite(clipped)
    return out.resize((size, size), Image.Resampling.LANCZOS)


# ---------------------------------------------------------------------------
# Tray artwork (macOS template silhouettes + colored Windows/Linux mark)
# ---------------------------------------------------------------------------

def tray_points(size: int, *, compact: bool = False) -> tuple[list[tuple[float, float]], float, float]:
    cx = cy = size / 2
    rx = size * (0.405 if compact else 0.385)
    ry = size * (0.245 if compact else 0.235)
    return lemniscate_points((cx, cy), rx, ry, count=220), rx, ry


def draw_tray_mark(
    canvas: Image.Image,
    *,
    ink: tuple[int, int, int, int],
    gradient: bool,
    compact: bool = False,
) -> None:
    size = canvas.size[0]
    points, rx, ry = tray_points(size, compact=compact)
    width = max(2, round(size * (0.125 if compact else 0.105)))
    mask = path_mask(size, points, width, y_offset=0)
    if gradient:
        composite_masked_gradient(
            canvas,
            mask,
            [(0.0, START), (0.5, MID), (1.0, END)],
            255,
        )
    else:
        ink_layer = Image.new("RGBA", (size, size), ink)
        ink_layer.putalpha(mask)
        canvas.alpha_composite(ink_layer)
    cx = size / 2
    node_r = max(1.0, size * (0.052 if compact else 0.045))
    ring = max(1.0, size * 0.018)
    for x in (cx - rx, cx + rx):
        draw = ImageDraw.Draw(canvas)
        if gradient:
            draw.ellipse(
                (x - node_r - ring, size / 2 - node_r - ring, x + node_r + ring, size / 2 + node_r + ring),
                fill=(*NODE, 255),
            )
            draw.ellipse(
                (x - node_r + ring, size / 2 - node_r + ring, x + node_r - ring, size / 2 + node_r - ring),
                fill=(*START, 255),
            )
        else:
            draw.ellipse(
                (x - node_r, size / 2 - node_r, x + node_r, size / 2 + node_r),
                fill=ink,
            )


def make_colored_tray_icon(size: int = 256, compact: bool = False) -> Image.Image:
    supersample = 4 if size <= 128 else 2
    canvas = Image.new("RGBA", (size * supersample, size * supersample), (0, 0, 0, 0))
    draw_tray_mark(canvas, ink=(0, 0, 0, 0), gradient=True, compact=compact)
    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def make_template_tray_icon(state: str, size: int = 256) -> Image.Image:
    """macOS menu-bar template: black RGB0 with alpha; AppKit tints the glyph.

    The mark is inset slightly so a large, unambiguous status silhouette fits
    at the 16-22 pt menu-bar size: plain mark (off), ring/spinner (busy), solid
    dot (on), warning triangle (attention). All four are static templates.
    """
    if state not in {"off", "busy", "on", "attention"}:
        raise ValueError(f"unknown tray state: {state}")
    work = size * 4
    canvas = Image.new("RGBA", (work, work), (0, 0, 0, 0))
    points, rx, ry = tray_points(work, compact=True)
    scale = 0.76
    cx = work * 0.475
    cy = work * 0.455
    points = [
        (cx + (x - work / 2) * scale, cy + (y - work / 2) * scale) for x, y in points
    ]
    rx *= scale
    ry *= scale
    width = max(2, round(work * 0.12))
    mask = Image.new("L", (work, work), 0)
    draw_thick_path(ImageDraw.Draw(mask), points, width, 255)
    alpha = mask
    canvas = Image.merge(
        "RGBA",
        (
            Image.new("L", (work, work), 0),
            Image.new("L", (work, work), 0),
            Image.new("L", (work, work), 0),
            alpha,
        ),
    )
    draw = ImageDraw.Draw(canvas)
    node_r = max(1.0, work * 0.055)
    for x in (cx - rx, cx + rx):
        draw.ellipse(
            (x - node_r, cy - node_r, x + node_r, cy + node_r),
            fill=TEMPLATE_INK,
        )
    if state == "off":
        return canvas.resize((size, size), Image.Resampling.LANCZOS)
    bx = work * 0.785
    by = work * 0.755
    cut = work * 0.155
    # Clear a gap around the badge so the status silhouette never merges into
    # the redrawn loop at small sizes.
    draw.ellipse((bx - cut, by - cut, bx + cut, by + cut), fill=(0, 0, 0, 0))
    if state == "on":
        dot = work * 0.092
        draw.ellipse((bx - dot, by - dot, bx + dot, by + dot), fill=TEMPLATE_INK)
    elif state == "busy":
        # Open spinner ring with rounded ends: distinct from a solid dot even
        # when downsampled to 16 px.
        outer = work * 0.115
        stroke = max(2, round(work * 0.068))
        draw.arc(
            (bx - outer, by - outer, bx + outer, by + outer),
            start=32,
            end=312,
            fill=TEMPLATE_INK,
            width=stroke,
        )
        cap_r = stroke / 2
        for angle_deg in (32, 312):
            angle = math.radians(angle_deg)
            px = bx + outer * math.cos(angle)
            py = by + outer * math.sin(angle)
            draw.ellipse(
                (px - cap_r, py - cap_r, px + cap_r, py + cap_r),
                fill=TEMPLATE_INK,
            )
    elif state == "attention":
        # Warning triangle with a cut-out exclamation mark.
        tri_top = work * 0.135
        tri_half = work * 0.135
        tri_bottom = work * 0.115
        draw.polygon(
            [
                (bx, by - tri_top),
                (bx + tri_half, by + tri_bottom),
                (bx - tri_half, by + tri_bottom),
            ],
            fill=TEMPLATE_INK,
        )
        bar_w = max(1, round(work * 0.032))
        bar_top = by - work * 0.068
        bar_bottom = by + work * 0.006
        draw.rounded_rectangle(
            (bx - bar_w / 2, bar_top, bx + bar_w / 2, bar_bottom),
            radius=bar_w / 2,
            fill=(0, 0, 0, 0),
        )
        dot_r = max(1.0, work * 0.025)
        dot_y = by + work * 0.052
        draw.ellipse(
            (bx - dot_r, dot_y - dot_r, bx + dot_r, dot_y + dot_r),
            fill=(0, 0, 0, 0),
        )
    return canvas.resize((size, size), Image.Resampling.LANCZOS)

def make_client_tray_icon(state: str, size: int = 128) -> Image.Image:
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ink = (145, 165, 184, 255) if state == "off" else (0, 0, 0, 0)
    draw_tray_mark(canvas, ink=ink, gradient=state == "on", compact=True)
    return canvas.resize((32, 32), Image.Resampling.LANCZOS)


# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

def flatten_on_white(image: Image.Image) -> Image.Image:
    if image.getchannel("A").getextrema()[0] == 255:
        return image.convert("RGB")
    flattened = Image.new("RGB", image.size, (255, 255, 255))
    flattened.paste(image, mask=image.getchannel("A"))
    return flattened


def save_resized(
    source: Image.Image,
    path: Path,
    size: int,
    *,
    opaque: bool = False,
    compact: Image.Image | None = None,
) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    chosen = compact if compact is not None and size <= 32 else source
    image = chosen.resize((size, size), Image.Resampling.LANCZOS)
    if opaque:
        image = flatten_on_white(image)
    image.save(path)


def generate_icns(source: Image.Image, path: Path) -> None:
    iconset = path.with_suffix(".iconset")
    if iconset.exists():
        shutil.rmtree(iconset)
    iconset.mkdir(parents=True)
    for size in [16, 32, 128, 256, 512]:
        save_resized(source, iconset / f"icon_{size}x{size}.png", size)
        save_resized(source, iconset / f"icon_{size}x{size}@2x.png", size * 2)
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(path)], check=True)
    shutil.rmtree(iconset)


def generate_ico(source: Image.Image, path: Path, *, sizes: list[tuple[int, int]] | None = None) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    source.save(
        path,
        format="ICO",
        sizes=sizes
        or [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )


def write_svg_assets() -> None:
    for path in [ROOT / "assets" / "p2wlan_icon.svg", FLUTTER_ASSETS / "p2wlan_icon.svg"]:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(APP_ICON_SVG, encoding="utf-8")


def generate_platform_icons(
    full_master: Image.Image,
    full_compact: Image.Image,
    rounded_master: Image.Image,
    rounded_compact: Image.Image,
) -> None:
    # macOS app icons are full-bleed opaque squares; AppKit applies the shape.
    for size in [16, 32, 64, 128, 256, 512, 1024]:
        save_resized(
            full_master,
            MACOS_APPICON_DIR / f"app_icon_{size}.png",
            size,
            opaque=True,
            compact=full_compact,
        )

    ios_sizes = {
        "Icon-App-20x20@1x.png": 20,
        "Icon-App-20x20@2x.png": 40,
        "Icon-App-20x20@3x.png": 60,
        "Icon-App-29x29@1x.png": 29,
        "Icon-App-29x29@2x.png": 58,
        "Icon-App-29x29@3x.png": 87,
        "Icon-App-40x40@1x.png": 40,
        "Icon-App-40x40@2x.png": 80,
        "Icon-App-40x40@3x.png": 120,
        "Icon-App-60x60@2x.png": 120,
        "Icon-App-60x60@3x.png": 180,
        "Icon-App-76x76@1x.png": 76,
        "Icon-App-76x76@2x.png": 152,
        "Icon-App-83.5x83.5@2x.png": 167,
        "Icon-App-1024x1024@1x.png": 1024,
    }
    for filename, size in ios_sizes.items():
        # iOS icons must be opaque; full-bleed artwork already has no alpha.
        save_resized(
            full_master,
            IOS_APPICON_DIR / filename,
            size,
            opaque=True,
            compact=full_compact,
        )

    generate_ico(rounded_master, WINDOWS_RES_DIR / "app_icon.ico")

    android_sizes = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    for folder, size in android_sizes.items():
        save_resized(
            rounded_master,
            ANDROID_RES_DIR / folder / "ic_launcher.png",
            size,
            compact=rounded_compact,
        )

    save_resized(rounded_master, HARMONY_APPICON, 144, compact=rounded_compact)


def generate_tray_icons() -> None:
    tray = make_colored_tray_icon(256)
    save_resized(tray, FLUTTER_ASSETS / "tray_icon.png", 64)
    generate_ico(tray, FLUTTER_ASSETS / "tray_icon.ico")
    for state, filename in [
        ("off", "tray_icon_macos_off.png"),
        ("busy", "tray_icon_macos_busy.png"),
        ("on", "tray_icon_macos_on.png"),
        ("attention", "tray_icon_macos_attention.png"),
    ]:
        template = make_template_tray_icon(state, 256)
        save_resized(template, FLUTTER_ASSETS / filename, 64)
    for state in ("off", "on"):
        icon = make_client_tray_icon(state)
        generate_ico(icon, CLIENT_TRAY_ASSETS / f"tray_icon_{state}.ico", sizes=[(32, 32)])


def make_preview(
    full_master: Image.Image,
    rounded_master: Image.Image,
    tray: Image.Image,
) -> Path:
    preview = Image.new("RGBA", (1320, 700), (17, 21, 31, 255))
    draw = ImageDraw.Draw(preview)
    draw.rounded_rectangle(
        (28, 28, 1292, 672),
        radius=28,
        fill=(26, 33, 46, 255),
        outline=(50, 62, 82, 255),
        width=2,
    )
    draw.text((64, 48), "P2WLAN double-ring app + tray system · actual generated assets", fill=(235, 241, 249, 255))
    large = rounded_master.resize((256, 256), Image.Resampling.LANCZOS)
    preview.alpha_composite(large, (70, 108))
    draw.text((64, 384), "1024 master · rounded platform variant", fill=(160, 176, 196, 255))
    x = 366
    for idx, size in enumerate([16, 20, 24, 32, 48, 64, 128]):
        icon = (rounded_master if size >= 48 else make_app_icon(64, compact=True)).resize(
            (size, size), Image.Resampling.LANCZOS
        )
        card = Image.new("RGBA", (122, 156), (18, 23, 33, 255))
        card_draw = ImageDraw.Draw(card)
        card_draw.rounded_rectangle((0, 0, 121, 155), radius=14, fill=(18, 24, 36, 255), outline=(44, 56, 74, 255))
        card.alpha_composite(icon, ((122 - size) // 2, (92 - size) // 2))
        card_draw.text((42, 108), f"{size} px", fill=(165, 179, 198, 255))
        preview.alpha_composite(card, (x + idx * 132, 112))
    draw.text((366, 292), "macOS template silhouettes · off / busy / on / attention", fill=(235, 241, 249, 255))
    template_states = [
        make_template_tray_icon(s, 128).resize((64, 64), Image.Resampling.LANCZOS)
        for s in ("off", "busy", "on", "attention")
    ]
    for idx, icon in enumerate(template_states):
        for row, bg in enumerate([(242, 246, 250, 255), (17, 23, 33, 255)]):
            card = Image.new("RGBA", (108, 108), bg)
            card.alpha_composite(icon.resize((48, 48), Image.Resampling.LANCZOS), (30, 18))
            preview.alpha_composite(card, (366 + idx * 122, 324 + row * 116))
    draw.text((366, 536), "Windows/Linux colored tray mark · 16 / 24 / 32 / 48 / 64 px", fill=(235, 241, 249, 255))
    for idx, size in enumerate([16, 24, 32, 48, 64]):
        icon = make_colored_tray_icon(128, compact=size <= 32).resize(
            (size, size), Image.Resampling.LANCZOS
        )
        preview.alpha_composite(icon, (366 + idx * 92 + (64 - size) // 2, 568 + (64 - size) // 2))
    out = ROOT / "tmp" / "icon-preview.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    preview.convert("RGB").save(out)
    return out



# ---------------------------------------------------------------------------
# Unified DesktopIcon SVG family (24 grid, 1.8 stroke, one secondary tone).
# ---------------------------------------------------------------------------

DESKTOP_ICONS_OUTPUT = ROOT / "apps" / "flutter_client" / "assets" / "desktop_icons"

ROOT_ATTRS = (
    'xmlns="http://www.w3.org/2000/svg" width="24" height="24" '
    'viewBox="0 0 24 24" fill="none" stroke="currentColor" '
    'stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"'
)
SECONDARY = 'stroke="#5B5F68" stroke-opacity=".55"'
SECONDARY_FILL = 'fill="#5B5F68" fill-opacity=".12" stroke="none"'


def gear_path(teeth: int = 8, outer: float = 9.4, inner: float = 7.0) -> str:
    """Original symmetric gear outline with a central bore left to a circle."""
    points: list[tuple[float, float]] = []
    for index in range(teeth * 4):
        angle = (index / (teeth * 4)) * math.tau - math.pi / 2
        step = index % 4
        radius = outer if step in (0, 1) else inner
        if step == 0:
            angle -= 0.06
        elif step == 1:
            angle += 0.06
        elif step == 2:
            angle -= 0.06
        else:
            angle += 0.06
        points.append((12 + radius * math.cos(angle), 12 + radius * math.sin(angle)))
    head, *tail = points
    return (
        f"M{head[0]:.2f} {head[1]:.2f}"
        + "".join(f"L{x:.2f} {y:.2f}" for x, y in tail)
        + "Z"
    )


ICONS: dict[str, list[str]] = {
    "activity": [
        '<path d="M2.5 12h4.1L9.2 5.8l4.3 12.4 2.7-6.2h5.3"/>',
        '<path d="M2.5 12h2.2M19.3 12h2.2" stroke="#5B5F68" stroke-opacity=".55"/>',
    ],
    "arrow-down": ['<path d="M12 4.5v15M6.5 14l5.5 5.5L17.5 14"/>'],
    "arrow-right": ['<path d="M4.5 12h15M14 6.5l5.5 5.5L14 17.5"/>'],
    "arrow-up-down": [
        '<path d="M8 18V6M4.5 9.5 8 6l3.5 3.5"/>',
        '<path d="M16 6v12m-3.5-3.5L16 18l3.5-3.5" stroke="#5B5F68" stroke-opacity=".55"/>',
    ],
    "arrow-up": ['<path d="M12 19.5v-15M6.5 10 12 4.5l5.5 5.5"/>'],
    "chevron-down": ['<path d="m6.5 9.2 5.5 5.5 5.5-5.5"/>'],
    "chevron-right": ['<path d="m9.2 6.5 5.5 5.5-5.5 5.5"/>'],
    "chevron-right-muted": ['<path d="m9.2 6.5 5.5 5.5-5.5 5.5"/>'],
    "clock": [
        '<circle cx="12" cy="12" r="8.5"/>',
        '<path d="M12 7.5V12l3.1 1.9"/>',
        f'<path d="M12 3.4v1.4M20.6 12H19.2M12 20.6v-1.4M3.4 12h1.4" {SECONDARY}/>',
    ],
    "copy": [
        '<rect x="8.5" y="8.5" width="11.5" height="11.5" rx="2.4"/>',
        '<path d="M5.5 15.5H5A2 2 0 0 1 3 13.5V5A2 2 0 0 1 5 3h8.5A2 2 0 0 1 15.5 5v.5" '
        f'{SECONDARY}/>',
    ],
    "gamepad": [
        '<path d="M7.2 8h9.6a4 4 0 0 1 3.9 4.9l-1 4.3a2.2 2.2 0 0 1-3.8 1.1L14.2 16H9.8l-1.7 2.3a2.2 2.2 0 0 1-3.8-1.1l-1-4.3A4 4 0 0 1 7.2 8Z"/>',
        f'<path d="M8 12h2.4M9.2 10.8v2.4" {SECONDARY}/>',
        '<circle cx="15.4" cy="11.2" r=".9" fill="currentColor" stroke="none"/>',
        '<circle cx="17.2" cy="13" r=".9" fill="currentColor" stroke="none"/>',
    ],
    "globe": [
        '<circle cx="12" cy="12" r="8.5"/>',
        f'<path d="M3.5 12h17M12 3.5c2.2 2.4 3.3 5.2 3.3 8.5s-1.1 6.1-3.3 8.5c-2.2-2.4-3.3-5.2-3.3-8.5S9.8 5.9 12 3.5Z" {SECONDARY}/>',
    ],
    "home": [
        '<path d="M3.5 10.5 12 3.8l8.5 6.7v8.2a1.8 1.8 0 0 1-1.8 1.8H5.3a1.8 1.8 0 0 1-1.8-1.8v-8.2Z"/>',
        f'<path d="M9.5 20.5v-6.2h5v6.2" {SECONDARY}/>',
    ],
    "infinity": [
        '<path d="M12 12c-1.6-2.5-3.3-3.6-6.1-3.6C3.6 8.4 2.4 10.4 2.4 12s1.2 3.6 3.5 3.6c2.8 0 4.5-1.1 6.1-3.6 1.6-2.5 3.3-3.6 6.1-3.6 2.3 0 3.5 2 3.5 3.6s-1.2 3.6-3.5 3.6c-2.8 0-4.5-1.1-6.1-3.6Z"/>',
        '<circle cx="2.4" cy="12" r="1.35" fill="currentColor" stroke="none"/>',
        '<circle cx="21.6" cy="12" r="1.35" fill="currentColor" stroke="none"/>',
    ],
    "keyboard": [
        '<rect x="2.8" y="5.8" width="18.4" height="12.4" rx="2.2"/>',
        f'<path d="M6.5 9.5h.01M9.5 9.5h.01M12.5 9.5h.01M15.5 9.5h.01M18 9.5h.01M6.5 12.5h.01M9.5 12.5h.01M12.5 12.5h.01M15.5 12.5h.01M18 12.5h.01" stroke="#5B5F68" stroke-opacity=".55" stroke-width="2.2"/>',
        '<path d="M7 15h10"/>',
    ],
    "laptop": [
        '<path d="M5 16.5V5.5A1.5 1.5 0 0 1 6.5 4h11A1.5 1.5 0 0 1 19 5.5v11"/>',
        '<path d="M2.8 16.5h18.4l-1.2 2.7H4l-1.2-2.7Z"/>',
        f'<path d="M7.2 8h9.6v5.8H7.2z" {SECONDARY}/>',
    ],
    "layers": [
        '<path d="m12 3.5 8.5 4.5-8.5 4.5L3.5 8 12 3.5Z"/>',
        f'<path d="m3.5 12 8.5 4.5 8.5-4.5M3.5 16 12 20.5l8.5-4.5" {SECONDARY}/>',
    ],
    "link": [
        '<path d="M10.2 13.8a3.6 3.6 0 0 0 5.1 0l3.4-3.4a3.6 3.6 0 0 0-5.1-5.1l-1.2 1.2"/>',
        '<path d="M13.8 10.2a3.6 3.6 0 0 0-5.1 0l-3.4 3.4a3.6 3.6 0 0 0 5.1 5.1l1.2-1.2"/>',
    ],
    "log-in": [
        '<path d="M13 4.5h4.5A1.5 1.5 0 0 1 19 6v12a1.5 1.5 0 0 1-1.5 1.5H13"/>',
        '<path d="M4 12h10m-3.5-3.5L14 12l-3.5 3.5"/>',
        f'<path d="M13 4.5v15" {SECONDARY}/>',
    ],
    "monitor": [
        '<rect x="3.5" y="4.8" width="17" height="11.6" rx="2"/>',
        '<path d="M12 16.4v4.1M8 20.5h8"/>',
        f'<path d="M6.2 8.2h5" {SECONDARY}/>',
    ],
    "monitor-local": [
        '<rect x="3.5" y="4.8" width="17" height="11.6" rx="2"/>',
        '<path d="M12 16.4v4.1M8 20.5h8"/>',
        f'<rect x="5.6" y="7.4" width="12.8" height="6.4" rx=".8" {SECONDARY_FILL}/>',
        '<circle cx="17.4" cy="15.4" r="1" fill="currentColor" stroke="none"/>',
    ],
    "more": [
        '<circle cx="5.5" cy="12" r="1.35" fill="currentColor" stroke="none"/>',
        '<circle cx="12" cy="12" r="1.35" fill="currentColor" stroke="none"/>',
        '<circle cx="18.5" cy="12" r="1.35" fill="currentColor" stroke="none"/>',
    ],
    "nav-devices": [
        '<rect x="2.5" y="5.2" width="12.8" height="8.8" rx="1.8"/>',
        '<path d="M8.9 14v3.4M5.3 17.4h7.2"/>',
        '<rect x="16" y="9" width="5.5" height="10" rx="1.5"/>',
        '<circle cx="18.75" cy="17" r=".75" fill="currentColor" stroke="none"/>',
    ],
    "nav-diagnostics": [
        '<rect x="3" y="4.5" width="18" height="15" rx="2.2"/>',
        '<path d="M6 12.7h3l1.7-4 3 8 1.6-4H18"/>',
        f'<path d="M6 8h4" {SECONDARY}/>',
    ],
    "nav-networks": [
        '<circle cx="12" cy="5.5" r="2"/>',
        '<circle cx="5.5" cy="18" r="2"/>',
        '<circle cx="18.5" cy="18" r="2"/>',
        '<path d="M10.8 7.2 6.6 16.2M13.2 7.2l4.2 9M7.7 18h8.6"/>',
        '<circle cx="12" cy="12" r="1.1" fill="#5B5F68" fill-opacity=".55" stroke="none"/>',
    ],
    "nav-overview": [
        '<path d="M3.5 10.5 12 3.8l8.5 6.7v8.2a1.8 1.8 0 0 1-1.8 1.8H5.3a1.8 1.8 0 0 1-1.8-1.8v-8.2Z"/>',
        f'<path d="M8 14.2a5.6 5.6 0 0 1 8 0M10 16.5a2.8 2.8 0 0 1 4 0" {SECONDARY}/>',
        '<circle cx="12" cy="18.4" r=".9" fill="currentColor" stroke="none"/>',
    ],
    "nav-settings": [
        '<path d="M4 7h4.8M11.2 7H20"/>',
        '<circle cx="9" cy="7" r="2.2"/>',
        '<path d="M4 12h9.8M16.2 12H20"/>',
        '<circle cx="14" cy="12" r="2.2"/>',
        '<path d="M4 17h3M9.2 17H20"/>',
        '<circle cx="7" cy="17" r="2.2"/>',
    ],
    "network": [
        '<circle cx="12" cy="12" r="2.3"/>',
        '<path d="M10.6 10.3 5.8 6.1M13.4 10.3l4.8-4.2M10.6 13.7l-4.8 4.2M13.4 13.7l4.8 4.2"/>',
        '<circle cx="4.5" cy="5" r="1.7"/>',
        '<circle cx="19.5" cy="5" r="1.7"/>',
        '<circle cx="4.5" cy="19" r="1.7"/>',
        '<circle cx="19.5" cy="19" r="1.7"/>',
    ],
    "path-direct": [
        '<path d="M5.6 12h12.8"/>',
        '<circle cx="4" cy="12" r="2.15"/>',
        '<circle cx="20" cy="12" r="2.15"/>',
    ],
    "path-probing": [
        '<circle cx="4" cy="12" r="2.1"/>',
        '<circle cx="20" cy="12" r="2.1"/>',
        f'<path d="M5.8 12h3.4M10.4 12h3.2M13.8 12h3.5" {SECONDARY}/>',
        '<circle cx="12" cy="12" r="2.1"/>',
        '<circle cx="12" cy="12" r=".65" fill="currentColor" stroke="none"/>',
    ],
    "path-relay": [
        '<circle cx="4" cy="12" r="2.1"/>',
        '<circle cx="20" cy="12" r="2.1"/>',
        '<path d="M6.2 12h2.4M13.1 12h4.8"/>',
        '<path d="M12 8.4 15.6 12 12 15.6 8.4 12 12 8.4Z"/>',
        '<circle cx="12" cy="12" r="1" fill="currentColor" stroke="none"/>',
    ],
    "path-unavailable": [
        '<circle cx="4" cy="12" r="2.1"/>',
        '<circle cx="20" cy="12" r="2.1"/>',
        '<path d="M6.2 12h2.8M15 12h2.8M10.4 9.4l3.2 5.2M13.6 9.4l-3.2 5.2"/>',
    ],
    "pencil": [
        '<path d="M4.2 19.8l1-4L16 5a2.1 2.1 0 0 1 3 3L8.2 18.8l-4 1Z"/>',
        f'<path d="m14.2 6.8 3 3M5.2 19l-.5-2.2L15.4 6.5l2.1 2.1L6.9 19.2l-1.7-.2Z" {SECONDARY}/>',
    ],
    "plus": ['<path d="M12 4.5v15M4.5 12h15"/>'],
    "power": [
        '<path d="M12 3.5v8.2"/>',
        '<path d="M7.2 6.2a8 8 0 1 0 9.6 0"/>',
    ],
    "refresh": [
        '<path d="M20 12a8 8 0 0 1-13.7 5.7M4 12a8 8 0 0 1 13.7-5.7"/>',
        '<path d="M20 6.5V12h-5.5M4 17.5V12h5.5"/>',
    ],
    "search": [
        '<circle cx="10.8" cy="10.8" r="6.4"/>',
        '<path d="m15.5 15.5 4.2 4.2"/>',
        f'<path d="M8.3 8.3a3.5 3.5 0 0 1 2.5-1.2" {SECONDARY}/>',
    ],
    "server": [
        '<rect x="3.5" y="4.5" width="17" height="6" rx="1.8"/>',
        '<rect x="3.5" y="13.5" width="17" height="6" rx="1.8"/>',
        '<circle cx="7" cy="7.5" r=".85" fill="currentColor" stroke="none"/>',
        '<circle cx="7" cy="16.5" r=".85" fill="currentColor" stroke="none"/>',
        f'<path d="M10 7.5h7M10 16.5h7" {SECONDARY}/>',
    ],
    "settings": [
        f'<path d="{gear_path()}"/>',
        '<circle cx="12" cy="12" r="3.1"/>',
    ],
    "shield": [
        '<path d="M12 3.2 19.5 6v5.6c0 4.4-3.1 7.7-7.5 9.2-4.4-1.5-7.5-4.8-7.5-9.2V6L12 3.2Z"/>',
        '<path d="m8.5 11.7 2.4 2.4 4.6-5"/>',
        f'<path d="M12 3.2v17.6" stroke="#5B5F68" stroke-opacity=".18"/>',
    ],
    "sliders": [
        '<path d="M4 8h3.2M11.2 8H20"/>',
        '<circle cx="9" cy="8" r="2.2"/>',
        '<path d="M4 16h9.2M17.2 16H20"/>',
        '<circle cx="15" cy="16" r="2.2"/>',
        f'<path d="M4 12h16" stroke="#5B5F68" stroke-opacity=".3"/>',
    ],
    "smartphone": [
        '<rect x="6.8" y="2.8" width="10.4" height="18.4" rx="2.2"/>',
        f'<path d="M10.5 5.4h3" {SECONDARY}/>',
        '<path d="M12 17.8h.01" stroke-width="2.2"/>',
    ],
    "speed-test": [
        '<path d="M4.2 16.8a8.5 8.5 0 1 1 15.6 0"/>',
        f'<path d="M7.3 15.7 8.6 14.4M12 7.2v1.7M16.7 15.7l-1.3-1.3" {SECONDARY}/>',
        '<path d="M12 15.8 16.2 9.8"/>',
        '<circle cx="12" cy="15.8" r="1.35" fill="currentColor" stroke="none"/>',
    ],
    "status-alert": [
        '<circle cx="12" cy="12" r="8.5"/>',
        '<path d="M12 7.5v5.2"/>',
        '<circle cx="12" cy="16" r="1" fill="currentColor" stroke="none"/>',
    ],
    "status-check": [
        '<circle cx="12" cy="12" r="8.5"/>',
        '<path d="m8 12.3 2.7 2.7 5.3-5.8"/>',
    ],
    "status-info": [
        '<circle cx="12" cy="12" r="8.5"/>',
        '<path d="M12 11v5"/>',
        '<circle cx="12" cy="7.8" r="1" fill="currentColor" stroke="none"/>',
    ],
    "users": [
        '<circle cx="9.2" cy="8" r="3.2"/>',
        '<path d="M3.5 19v-1.2a4.2 4.2 0 0 1 4.2-4.2h3a4.2 4.2 0 0 1 4.2 4.2V19"/>',
        f'<path d="M16 5.2a3.1 3.1 0 0 1 0 5.8M17.2 13.8a4 4 0 0 1 3.3 4V19" {SECONDARY}/>',
    ],
    "wake": [
        '<path d="M12 3.5v7.5M7.2 6.2a8 8 0 1 0 9.6 0"/>',
        f'<path d="M18.8 4.6 20 6.6M20.8 9h1.6" {SECONDARY}/>',
    ],
}


def render(name: str, elements: list[str]) -> str:
    body = "\n  ".join(elements)
    return f'<svg {ROOT_ATTRS}>\n  {body}\n</svg>\n'



def generate_desktop_icons() -> None:
    DESKTOP_ICONS_OUTPUT.mkdir(parents=True, exist_ok=True)
    expected = {f"{name}.svg" for name in ICONS}
    for existing in DESKTOP_ICONS_OUTPUT.glob("*.svg"):
        if existing.name not in expected:
            raise SystemExit(f"unexpected icon asset not in generator: {existing.name}")
    for name, elements in ICONS.items():
        (DESKTOP_ICONS_OUTPUT / f"{name}.svg").write_text(
            render(name, elements), encoding="utf-8"
        )
    print(f"Generated {len(ICONS)} desktop icons in {DESKTOP_ICONS_OUTPUT}")


def main() -> None:
    args = set(sys.argv[1:])
    if "--desktop-icons-only" in args:
        generate_desktop_icons()
        return
    ensure_dirs()
    write_svg_assets()
    generate_desktop_icons()

    full_master = make_app_icon(SOURCE_SIZE, full_bleed=True, compact=False)
    rounded_master: Image.Image = make_rounded_app_master()
    full_compact = make_app_icon(128, full_bleed=True, compact=True)
    rounded_compact = make_app_icon(128, full_bleed=False, compact=True)

    generate_platform_icons(
        full_master,
        full_compact,
        rounded_master,
        rounded_compact,
    )
    generate_tray_icons()
    tray = make_colored_tray_icon(128)
    preview = make_preview(full_master, rounded_master, tray)

    print(f"Generated P2WLAN icons in {FLUTTER_ROOT}")
    print(f"Preview written to {preview}")


if __name__ == "__main__":
    main()
