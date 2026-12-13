#!/usr/bin/env python3
"""Generate a sleek AppIcon and Assets.xcassets for Rush (iOS)."""

import json
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter


def build_icon(size: int = 1024) -> Image.Image:
    # Deep twilight asphalt/midnight gradient background
    y = np.linspace(0.0, 1.0, size, dtype=np.float32)[:, None]
    x = np.linspace(0.0, 1.0, size, dtype=np.float32)[None, :]

    # Radial glow behind center
    cx, cy = 0.5, 0.44
    dist = np.sqrt((x - cx) ** 2 + (y - cy) ** 2)
    glow = np.exp(-((dist / 0.44) ** 2))

    r = 0.05 + 0.14 * (1.0 - y) + 0.36 * glow * np.clip(1.2 - y, 0.0, 1.0)
    g = 0.06 + 0.07 * (1.0 - y) + 0.08 * glow
    b = 0.11 + 0.16 * (1.0 - y) + 0.14 * glow

    # Horizon neon sunset streak
    horizon = np.exp(-(((y - 0.50) / 0.035) ** 2))
    r += 0.52 * horizon
    g += 0.14 * horizon
    b += 0.22 * horizon

    arr = (np.clip(np.stack([r, g, b], axis=-1), 0.0, 1.0) * 255).astype(np.uint8)
    img = Image.fromarray(arr).convert("RGBA")

    # Perspective highway lanes converging to vanishing point
    overlay = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    vx, vy = size * 0.5, size * 0.49

    # Dark highway surface trapezoid
    draw.polygon(
        [(vx - 60, vy), (vx + 60, vy), (size * 1.15, size), (-size * 0.15, size)],
        fill=(14, 16, 24, 235),
    )

    # Glowing highway shoulder rails (amber/red left, cyan/amber right)
    draw.line([(vx - 58, vy), (-size * 0.08, size)], fill=(255, 70, 50, 230), width=14)
    draw.line([(vx + 58, vy), (size * 1.08, size)], fill=(255, 70, 50, 230), width=14)

    # Speed light trails (taillight streaks carving between lanes!)
    for offset, color, w in [
        (-0.22, (255, 42, 68, 220), 18),
        (-0.14, (255, 110, 40, 210), 12),
        (0.14, (255, 110, 40, 210), 12),
        (0.22, (255, 42, 68, 220), 18),
    ]:
        pts = []
        for t in np.linspace(0.06, 1.0, 40):
            # Subtle S-curve weave!
            py = vy + t * (size - vy)
            weave = math.sin(t * math.pi * 1.15) * (size * 0.09) * t
            px = vx + offset * size * (0.12 + 1.1 * t) + weave
            pts.append((px, py))
        draw.line(pts, fill=color, width=w, joint="curve")

    # Center dashed white lines
    for i in range(6):
        t0 = 0.08 + i * 0.16
        t1 = t0 + 0.085
        y0 = vy + (t0 ** 1.35) * (size - vy)
        y1 = vy + (t1 ** 1.35) * (size - vy)
        w0 = max(3, int(6 + t0 * 14))
        draw.line([(vx, y0), (vx, y1)], fill=(245, 248, 255, 190), width=w0)

    # Glow bloom pass on trails
    glow_layer = overlay.filter(ImageFilter.GaussianBlur(radius=16))
    img = Image.alpha_composite(img, glow_layer)
    img = Image.alpha_composite(img, overlay)

    # Crisp stylized italic 'R' / speed chevron emblem in upper center
    emblem = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ed = ImageDraw.Draw(emblem)

    # Three aggressive forward speed chevrons
    for idx, (y_off, alpha, col) in enumerate([
        (-75, 245, (255, 255, 255)),
        (10, 220, (255, 92, 56)),
        (95, 180, (255, 42, 74)),
    ]):
        cy_c = int(size * 0.33 + y_off)
        w_half = 230 - idx * 34
        thick = 46 - idx * 5
        pts = [
            (size // 2, cy_c - 64),
            (size // 2 + w_half, cy_c + 44),
            (size // 2 + w_half - 56, cy_c + 44 + thick),
            (size // 2, cy_c - 64 + thick + 16),
            (size // 2 - w_half + 56, cy_c + 44 + thick),
            (size // 2 - w_half, cy_c + 44),
        ]
        ed.polygon(pts, fill=(*col, alpha))

    emblem_glow = emblem.filter(ImageFilter.GaussianBlur(radius=14))
    img = Image.alpha_composite(img, emblem_glow)
    img = Image.alpha_composite(img, emblem)

    return img.convert("RGB")


def main() -> None:
    assets_dir = Path("Rush/Resources/Assets.xcassets")
    icon_dir = assets_dir / "AppIcon.appiconset"
    accent_dir = assets_dir / "AccentColor.colorset"
    icon_dir.mkdir(parents=True, exist_ok=True)
    accent_dir.mkdir(parents=True, exist_ok=True)

    icon = build_icon(1024)
    icon.save(icon_dir / "AppIcon-1024.png", format="PNG")

    (assets_dir / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2),
        encoding="utf-8",
    )

    (icon_dir / "Contents.json").write_text(
        json.dumps(
            {
                "images": [
                    {
                        "filename": "AppIcon-1024.png",
                        "idiom": "universal",
                        "platform": "ios",
                        "size": "1024x1024",
                    }
                ],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    (accent_dir / "Contents.json").write_text(
        json.dumps(
            {
                "colors": [
                    {
                        "color": {
                            "color-space": "srgb",
                            "components": {
                                "alpha": "1.000",
                                "blue": "0.240",
                                "green": "0.330",
                                "red": "1.000",
                            },
                        },
                        "idiom": "universal",
                    }
                ],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    print("Generated Rush AppIcon and Assets.xcassets!")


if __name__ == "__main__":
    main()
