#!/usr/bin/env python3
"""Generate the unified P2WLAN DesktopIcon SVG family.

All glyphs share one 24-unit optical grid, a 1.8 stroke, rounded caps/joins,
and at most one secondary tone. Common silhouettes remain adapted from
IconPark @icon-park/svg v1.4.2 (Apache-2.0; see assets/licenses/iconpark.txt);
the double-ring brand mark and connection-state glyphs are original P2WLAN
artwork. Output is deterministic and requires only the standard library.
"""

from __future__ import annotations

import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "apps" / "flutter_client" / "assets" / "desktop_icons"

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


def main() -> None:
    OUTPUT.mkdir(parents=True, exist_ok=True)
    expected = {f"{name}.svg" for name in ICONS}
    for existing in OUTPUT.glob("*.svg"):
        if existing.name not in expected:
            raise SystemExit(f"unexpected icon asset not in generator: {existing.name}")
    for name, elements in ICONS.items():
        (OUTPUT / f"{name}.svg").write_text(render(name, elements), encoding="utf-8")
    print(f"Generated {len(ICONS)} desktop icons in {OUTPUT}")


if __name__ == "__main__":
    main()
