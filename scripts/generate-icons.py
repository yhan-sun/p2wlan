#!/usr/bin/env python3
"""Generate P2WLAN brand app, tray, and desktop icons.

Restored original P2WLAN visual identity:
- app/Dock icons use the softly shaded white rounded tile with the glossy
  blue -> green infinity mark; rounded platforms retain transparent corners;
- tray/taskbar icons use the infinity mark on a transparent canvas; macOS
  menu-bar templates stay pure RGB 0 + alpha with distinct static state
  silhouettes (off / busy / on / attention);
- tray art uses its own optical master at small sizes, and platform
  size/opacity contracts remain enforced (iOS opaque RGB, macOS/Android/Harmony
  original rounded-tile alpha, pure-alpha macOS templates).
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
SUPERSAMPLE = 4
BLUE = (70, 174, 235)
GREEN = (110, 225, 146)
MENU_WHITE = (246, 247, 249)
CONNECTED_GREEN = (46, 213, 126)
ATTENTION_RED = (248, 96, 116)
TEMPLATE_INK = (0, 0, 0, 255)
OFF_TRAY_GREY = (145, 165, 184, 255)


APP_ICON_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
  <defs>
    <linearGradient id="tile" x1="82" y1="82" x2="430" y2="430" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#ffffff"/>
      <stop offset="0.46" stop-color="#f8fdff"/>
      <stop offset="1" stop-color="#f3fff6"/>
    </linearGradient>
    <linearGradient id="mark" x1="142" y1="256" x2="370" y2="256" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#46aeeb"/>
      <stop offset="1" stop-color="#6ee192"/>
    </linearGradient>
    <filter id="softShadow" x="-18%" y="-16%" width="136%" height="140%">
      <feDropShadow dx="0" dy="14" stdDeviation="13" flood-color="#1f2937" flood-opacity="0.16"/>
    </filter>
  </defs>
  <rect width="512" height="512" fill="none"/>
  <rect x="62" y="62" width="388" height="388" rx="92" fill="url(#tile)" filter="url(#softShadow)"/>
  <rect x="66" y="66" width="380" height="380" rx="88" fill="none" stroke="#e8edf0" stroke-width="3"/>
  <path
    d="M256 256
       C282 166 372 188 372 256
       C372 324 282 346 256 256
       C230 166 140 188 140 256
       C140 324 230 346 256 256"
    fill="none"
    stroke="url(#mark)"
    stroke-width="50"
    stroke-linecap="round"
    stroke-linejoin="round"/>
</svg>
"""


def ensure_dirs() -> None:
    for directory in [
        FLUTTER_ASSETS,
        MACOS_APPICON_DIR,
        IOS_APPICON_DIR,
        ANDROID_RES_DIR,
        WINDOWS_RES_DIR,
        HARMONY_APPICON.parent,
        CLIENT_TRAY_ASSETS,
    ]:
        directory.mkdir(parents=True, exist_ok=True)


def mix(a: tuple[int, int, int], b: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def rounded_mask(size: int, box: tuple[int, int, int, int], radius: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle(box, radius=radius, fill=255)
    return mask


def alpha_from(image: Image.Image) -> Image.Image:
    return image.getchannel("A")


def offset_layer(layer: Image.Image, dx: int, dy: int) -> Image.Image:
    shifted = Image.new("RGBA", layer.size, (0, 0, 0, 0))
    shifted.alpha_composite(layer, (dx, dy))
    return shifted


def lemniscate_points(
    center: tuple[int, int],
    radius_x: int,
    radius_y: int,
    count: int = 680,
) -> list[tuple[int, int]]:
    cx, cy = center
    points: list[tuple[int, int]] = []
    # Start just past the center crossing so the rounded stroke cap is hidden by
    # the later crossing pass.
    for index in range(count + 1):
        t = (index / count) * math.tau + 0.022
        x = cx + radius_x * math.sin(t)
        y = cy + radius_y * math.sin(t) * math.cos(t)
        points.append((round(x), round(y)))
    return points


def gradient_image(
    size: int,
    start_color: tuple[int, int, int],
    end_color: tuple[int, int, int],
    alpha: int,
) -> Image.Image:
    image = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    px = image.load()
    for x in range(size):
        color = mix(start_color, end_color, x / max(1, size - 1))
        for y in range(size):
            px[x, y] = (*color, alpha)
    return image


def path_mask(size: int, points: list[tuple[int, int]], width: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    draw.line(points, fill=255, width=width, joint="curve")
    radius = width // 2
    for point in (points[0], points[-1]):
        draw.ellipse(
            (point[0] - radius, point[1] - radius, point[0] + radius, point[1] + radius),
            fill=255,
        )
    return mask


def draw_gradient_path(
    layer: Image.Image,
    points: list[tuple[int, int]],
    width: int,
    start_color: tuple[int, int, int],
    end_color: tuple[int, int, int],
    alpha: int = 255,
) -> None:
    mask = path_mask(layer.size[0], points, width)
    gradient = gradient_image(layer.size[0], start_color, end_color, alpha)
    gradient.putalpha(mask.point(lambda value: round(value * (alpha / 255))))
    layer.alpha_composite(gradient)


def make_mark_layer(
    size: int,
    *,
    center: tuple[int, int],
    radius_x: int,
    radius_y: int,
    width: int,
    start_color: tuple[int, int, int] = BLUE,
    end_color: tuple[int, int, int] = GREEN,
) -> Image.Image:
    mark = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    points = lemniscate_points(center, radius_x, radius_y)

    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw_gradient_path(glow, points, round(width * 1.24), start_color, end_color, 96)
    glow = glow.filter(ImageFilter.GaussianBlur(max(4, width // 8)))
    mark.alpha_composite(glow)

    draw_gradient_path(mark, points, width, start_color, end_color)

    highlight = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw_gradient_path(highlight, points, max(2, round(width * 0.32)), (255, 255, 255), (255, 255, 255), 70)
    highlight_mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(highlight_mask).rectangle((0, 0, size, center[1] - width // 5), fill=255)
    highlight.putalpha(Image.composite(alpha_from(highlight), Image.new("L", (size, size), 0), highlight_mask))
    mark.alpha_composite(highlight)

    return mark


def downsample(image: Image.Image, target_size: int) -> Image.Image:
    return image.resize((target_size, target_size), Image.Resampling.LANCZOS)


def make_app_icon(size: int = SOURCE_SIZE) -> Image.Image:
    canvas_size = size * SUPERSAMPLE
    scale = canvas_size / SOURCE_SIZE

    def u(value: float) -> int:
        return round(value * scale)

    canvas = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    tile_box = (u(110), u(110), u(914), u(914))
    tile_radius = u(198)

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_draw.rounded_rectangle(
        (tile_box[0], tile_box[1] + u(20), tile_box[2], tile_box[3] + u(20)),
        radius=tile_radius,
        fill=(20, 28, 44, 68),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(u(30)))
    canvas.alpha_composite(shadow)

    tile = Image.new("RGBA", canvas.size, (255, 255, 255, 0))
    tile_draw = ImageDraw.Draw(tile)
    tile_draw.rounded_rectangle(tile_box, radius=tile_radius, fill=(255, 255, 255, 255))

    wash = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    wash_draw = ImageDraw.Draw(wash)
    wash_draw.ellipse((u(-170), u(180), u(650), u(930)), fill=(69, 174, 235, 42))
    wash_draw.ellipse((u(360), u(85), u(1120), u(925)), fill=(112, 225, 146, 44))
    wash = wash.filter(ImageFilter.GaussianBlur(u(95)))
    tile.alpha_composite(wash)

    mask = rounded_mask(canvas_size, tile_box, tile_radius)
    clipped_tile = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    clipped_tile = Image.composite(tile, clipped_tile, mask)
    canvas.alpha_composite(clipped_tile)

    border = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    border_draw = ImageDraw.Draw(border)
    border_draw.rounded_rectangle(
        (u(114), u(114), u(910), u(910)),
        radius=u(194),
        outline=(226, 233, 237, 190),
        width=u(5),
    )
    border_draw.rounded_rectangle(
        (u(142), u(142), u(882), u(882)),
        radius=u(172),
        outline=(255, 255, 255, 185),
        width=u(3),
    )
    canvas.alpha_composite(border)

    mark = make_mark_layer(
        canvas_size,
        center=(u(512), u(528)),
        radius_x=u(226),
        radius_y=u(162),
        width=u(100),
    )
    mark_shadow = Image.new("RGBA", canvas.size, (25, 44, 55, 0))
    mark_shadow.putalpha(alpha_from(mark).point(lambda value: round(value * 0.18)))
    mark_shadow = offset_layer(mark_shadow.filter(ImageFilter.GaussianBlur(u(10))), 0, u(11))
    canvas.alpha_composite(mark_shadow)
    canvas.alpha_composite(mark)

    return downsample(canvas, size)


def make_tray_icon(
    size: int = 256,
    *,
    start_color: tuple[int, int, int] = BLUE,
    end_color: tuple[int, int, int] = GREEN,
    badge_color: tuple[int, int, int] | None = None,
    slash: bool = False,
) -> Image.Image:
    canvas_size = size * SUPERSAMPLE
    scale = canvas_size / 256

    def u(value: float) -> int:
        return round(value * scale)

    mark = make_mark_layer(
        canvas_size,
        center=(u(124), u(128)),
        radius_x=u(92),
        radius_y=u(66),
        width=u(44),
        start_color=start_color,
        end_color=end_color,
    )
    draw = ImageDraw.Draw(mark)
    if slash:
        draw.line((u(34), u(50), u(204), u(210)), fill=(255, 255, 255, 230), width=u(19))
        draw.line((u(40), u(56), u(198), u(204)), fill=(*MENU_WHITE, 255), width=u(12))
    if badge_color is not None:
        cx, cy = u(218), u(190)
        outer = u(23)
        inner = u(16)
        draw.ellipse((cx - outer, cy - outer, cx + outer, cy + outer), fill=(255, 255, 255, 245))
        draw.ellipse((cx - inner, cy - inner, cx + inner, cy + inner), fill=(*badge_color, 255))
    return downsample(mark, size)


def flatten_on_white(image: Image.Image) -> Image.Image:
    if image.getchannel("A").getextrema()[0] == 255:
        return image.convert("RGB")
    flattened = Image.new("RGB", image.size, (255, 255, 255))
    flattened.paste(image, mask=image.getchannel("A"))
    return flattened


def save_resized(source: Image.Image, path: Path, size: int, *, opaque: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image = source.resize((size, size), Image.Resampling.LANCZOS)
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


def generate_ico(
    source: Image.Image,
    path: Path,
    *,
    sizes: list[tuple[int, int]] | None = None,
) -> None:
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


def make_template_tray_icon(state: str, size: int = 256) -> Image.Image:
    """macOS menu-bar template: RGB 0 with alpha; AppKit tints the glyph.

    The original infinity silhouette is preserved while the four statuses stay
    distinguishable at 16-22 pt: plain mark (off), spinner ring (busy), solid
    dot (on), warning triangle (attention). All four are static templates.
    """
    if state not in {"off", "busy", "on", "attention"}:
        raise ValueError(f"unknown tray state: {state}")
    work = size * 4
    cx = work * 0.475
    cy = work * 0.455
    rx = work * 0.305
    ry = work * 0.198
    width = max(2, round(work * 0.13))
    points = lemniscate_points((cx, cy), rx, ry, count=680)
    mask = Image.new("L", (work, work), 0)
    draw_thick_path(ImageDraw.Draw(mask), points, width, 255)
    canvas = Image.merge(
        "RGBA",
        (
            Image.new("L", (work, work), 0),
            Image.new("L", (work, work), 0),
            Image.new("L", (work, work), 0),
            mask,
        ),
    )
    if state == "off":
        return canvas.resize((size, size), Image.Resampling.LANCZOS)
    draw = ImageDraw.Draw(canvas)
    bx = work * 0.785
    by = work * 0.755
    cut = work * 0.155
    draw.ellipse((bx - cut, by - cut, bx + cut, by + cut), fill=(0, 0, 0, 0))
    if state == "on":
        dot = work * 0.092
        draw.ellipse((bx - dot, by - dot, bx + dot, by + dot), fill=TEMPLATE_INK)
    elif state == "busy":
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
    if state not in {"off", "on"}:
        raise ValueError(f"unknown client tray state: {state}")
    if state == "off":
        icon = make_tray_icon(
            size,
            start_color=OFF_TRAY_GREY[:3],
            end_color=OFF_TRAY_GREY[:3],
        )
    else:
        icon = make_tray_icon(size)
    return icon.resize((32, 32), Image.Resampling.LANCZOS)


def generate_platform_icons(app_icon: Image.Image) -> None:
    # macOS/Android/Harmony keep the original rounded-tile alpha corners.
    for size in [16, 32, 64, 128, 256, 512, 1024]:
        save_resized(app_icon, MACOS_APPICON_DIR / f"app_icon_{size}.png", size)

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
        # iOS app icons must stay opaque; flatten the rounded tile on white.
        save_resized(
            app_icon,
            IOS_APPICON_DIR / filename,
            size,
            opaque=True,
        )

    generate_ico(app_icon, WINDOWS_RES_DIR / "app_icon.ico")

    android_sizes = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    for folder, size in android_sizes.items():
        save_resized(
            app_icon,
            ANDROID_RES_DIR / folder / "ic_launcher.png",
            size,
        )

    save_resized(app_icon, HARMONY_APPICON, 144)


def generate_tray_icons() -> None:
    tray = make_tray_icon()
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
        generate_ico(
            icon,
            CLIENT_TRAY_ASSETS / f"tray_icon_{state}.ico",
            sizes=[(32, 32)],
        )


def make_preview(app_icon: Image.Image, tray_icon: Image.Image) -> Path:
    preview = Image.new("RGBA", (1220, 560), (250, 248, 244, 255))
    draw = ImageDraw.Draw(preview)
    draw.rounded_rectangle((38, 38, 1182, 522), radius=38, fill=(255, 255, 255, 246), outline=(232, 226, 218, 255), width=2)
    draw.text((96, 468), "App icon", fill=(104, 99, 92, 255))
    draw.text((648, 468), "Transparent tray/taskbar icons", fill=(104, 99, 92, 255))

    preview.alpha_composite(app_icon.resize((300, 300), Image.Resampling.LANCZOS), (102, 118))
    for index, size in enumerate([96, 64, 48, 32, 24, 16]):
        x = 542 + index * 105
        y = 210 + (96 - size) // 2
        draw.rounded_rectangle((x - 16, 178, x + 112, 306), radius=20, fill=(246, 248, 250, 255))
        preview.alpha_composite(tray_icon.resize((size, size), Image.Resampling.LANCZOS), (x + (96 - size) // 2, y))
        draw.text((x + 22, 328), f"{size}px", fill=(104, 99, 92, 255))

    out = ROOT / "tmp" / "icon-preview.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    preview.convert("RGB").save(out)
    return out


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

    app_icon = make_app_icon()
    tray_icon = make_tray_icon()
    generate_platform_icons(app_icon)
    generate_tray_icons()
    preview = make_preview(app_icon, tray_icon)

    print(f"Generated P2WLAN icons in {FLUTTER_ROOT}")
    print(f"Preview written to {preview}")


if __name__ == "__main__":
    main()
