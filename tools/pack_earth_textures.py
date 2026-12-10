#!/usr/bin/env python3
"""Pack the checked-in grayscale night/cloud sources without resampling.

Requires Pillow (verified with 13.0.0). Run from any directory:
    python3 tools/pack_earth_textures.py
    python3 tools/pack_earth_textures.py --check
"""

import argparse
import hashlib
import io
from pathlib import Path

from PIL import Image


EARTH = Path(__file__).resolve().parents[1] / "assets" / "earth"
TARGET = EARTH / "night_clouds.png"
SIZE = (2048, 1024)


def pack() -> bytes:
    channels = []
    for name in ("night.jpg", "clouds.jpg"):
        with Image.open(EARTH / name) as source:
            if source.mode != "L" or source.size != SIZE:
                raise ValueError(f"{name}: expected L {SIZE}, got {source.mode} {source.size}")
            channels.append(source.copy())
    night, clouds = channels
    with Image.new("L", SIZE, 0) as blue:
        with Image.merge("RGB", (night, clouds, blue)) as packed:
            output = io.BytesIO()
            packed.save(output, format="PNG", optimize=False, compress_level=9)
    # Reopen the encoded image: lossless R/G and implicit alpha=255 prevent
    # Flutter's premultiplied decode from changing either scalar field.
    with Image.open(io.BytesIO(output.getvalue())) as encoded:
        red, green, blue = encoded.split()
        if red.tobytes() != night.tobytes() or green.tobytes() != clouds.tobytes():
            raise ValueError("PNG channels differ from the decoded grayscale inputs")
        if blue.getextrema() != (0, 0):
            raise ValueError("PNG blue channel must be zero")
    night.close()
    clouds.close()
    return output.getvalue()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the checked-in output without writing")
    args = parser.parse_args()
    content = pack()
    if args.check:
        if TARGET.read_bytes() != content:
            raise SystemExit("night_clouds.png differs; regenerate with the same Pillow version")
    else:
        TARGET.write_bytes(content)
    print(f"{TARGET.name}: RGB {SIZE[0]}x{SIZE[1]}, {len(content)} bytes")
    print(f"sha256 {hashlib.sha256(content).hexdigest()}")
    print("R=night.jpg, G=clouds.jpg: every decoded pixel matches; B=0, alpha=255")


if __name__ == "__main__":
    main()
