"""Generate 1x and 2x branded drag-install backgrounds (660 x 400 points)."""

from __future__ import annotations

import argparse
import io
from pathlib import Path

import cairosvg
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
BACKGROUND = (7, 21, 33)


def render(scale: int) -> Image.Image:
    image = Image.new("RGB", (660 * scale, 400 * scale), BACKGROUND)
    draw = ImageDraw.Draw(image)

    def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
        weight = "SemiBold" if bold else "Regular"
        return ImageFont.truetype(
            str(ROOT / "assets" / "fonts" / f"PlusJakartaSans-{weight}.ttf"),
            size * scale,
        )

    mark = Image.open(io.BytesIO(cairosvg.svg2png(
        url=str(ROOT / "assets" / "branding" / "workinsight_mark.svg"),
        output_width=36 * scale,
        output_height=36 * scale,
    ))).convert("RGBA")
    image.paste(mark, (34 * scale, 27 * scale), mark)
    draw.text((84 * scale, 29 * scale), "WorkInsight Tracker",
              font=font(23, True), fill="white")
    draw.text((34 * scale, 87 * scale),
              "Drag WorkInsight Tracker to Applications",
              font=font(20, True), fill=(223, 235, 244))
    draw.line([(282 * scale, 216 * scale), (376 * scale, 216 * scale)],
              fill=(75, 197, 200), width=4 * scale)
    draw.line([(362 * scale, 202 * scale), (376 * scale, 216 * scale),
               (362 * scale, 230 * scale)],
              fill=(75, 197, 200), width=4 * scale)
    draw.text((330 * scale, 340 * scale), "Work smarter. Track clearly.",
              anchor="mm", font=font(13), fill=(156, 179, 196))
    return image


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "build" / "dmg-background")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for scale, suffix in ((1, ""), (2, "@2x")):
        path = args.output / f"background{suffix}.png"
        render(scale).save(path, optimize=True)
        print(f"Background: {path} ({660 * scale}x{400 * scale})")


if __name__ == "__main__":
    main()
