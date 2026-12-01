"""Render the WorkInsight mark into the macOS app icon set.

Requires CairoSVG and Pillow. By default this writes only a preview under build/;
pass --write-icons only after reviewing and approving that preview.
"""

from __future__ import annotations

import argparse
import io
import json
from pathlib import Path

import cairosvg
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
MARK_SVG = ROOT / "assets" / "branding" / "workinsight_mark.svg"
ICONSET = ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
CONTENTS = ICONSET / "Contents.json"
CANVAS_SIZE = 1024
SQUARE_BOUNDS = (100, 100, 924, 924)
CORNER_RADIUS = 185
BACKGROUND = (7, 21, 33, 255)
MARK_SIZE = 480


def build_icon() -> Image.Image:
    canvas = Image.new("RGBA", (CANVAS_SIZE, CANVAS_SIZE), (0, 0, 0, 0))

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_draw.rounded_rectangle(
        (SQUARE_BOUNDS[0], SQUARE_BOUNDS[1] + 14,
         SQUARE_BOUNDS[2], SQUARE_BOUNDS[3] + 14),
        radius=CORNER_RADIUS,
        fill=(0, 0, 0, 64),
    )
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(22)))

    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle(
        SQUARE_BOUNDS,
        radius=CORNER_RADIUS,
        fill=BACKGROUND,
    )

    mark_png = cairosvg.svg2png(
        url=str(MARK_SVG),
        output_width=MARK_SIZE,
        output_height=MARK_SIZE,
    )
    mark = Image.open(io.BytesIO(mark_png)).convert("RGBA")
    position = ((CANVAS_SIZE - MARK_SIZE) // 2, (CANVAS_SIZE - MARK_SIZE) // 2)
    canvas.alpha_composite(mark, position)
    return canvas


def expected_icon_sizes() -> dict[str, int]:
    manifest = json.loads(CONTENTS.read_text(encoding="utf-8"))
    expected: dict[str, int] = {}
    for image in manifest["images"]:
        logical_size = int(image["size"].split("x", maxsplit=1)[0])
        scale = int(image["scale"].removesuffix("x"))
        expected[image["filename"]] = max(
            expected.get(image["filename"], 0), logical_size * scale
        )
    return expected


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--preview",
        type=Path,
        default=ROOT / "build" / "macos_icon_preview.png",
        help="Preview output path (does not replace app icon files).",
    )
    parser.add_argument(
        "--write-icons",
        action="store_true",
        help="Overwrite the existing app_icon_*.png files after preview approval.",
    )
    args = parser.parse_args()

    master = build_icon()
    args.preview.parent.mkdir(parents=True, exist_ok=True)
    master.save(args.preview, format="PNG", optimize=True)
    print(f"preview={args.preview} size={CANVAS_SIZE}x{CANVAS_SIZE}")

    if not args.write_icons:
        print("Existing AppIcon files were not changed.")
        return

    for filename, size in expected_icon_sizes().items():
        image = master.resize((size, size), Image.Resampling.LANCZOS)
        image.save(ICONSET / filename, format="PNG", optimize=True)
        print(f"wrote={filename} size={size}x{size}")


if __name__ == "__main__":
    main()