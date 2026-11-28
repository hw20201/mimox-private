"""Builds docs/images/resize.gif from the frames of `mimox.exe --demo --tour DIR`
(DIR/frames/*.png): each frame centred on a plain background, with rounded
corners and a soft shadow.

    python tools/make_demo_gif.py DIR docs/images/resize.gif
"""
import glob
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

BG = (236, 239, 247)
SCALE = 0.62
PAD = 28
RADIUS = 14


def rounded(img, r):
    mask = Image.new('L', img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, img.size[0] - 1, img.size[1] - 1), r, fill=255)
    return mask


def main(src, out):
    files = sorted(glob.glob(os.path.join(src, 'frames', '*.png')))
    frames = [Image.open(f).convert('RGB') for f in files]
    frames = [f.resize((round(f.width * SCALE), round(f.height * SCALE)), Image.LANCZOS) for f in frames]
    w = max(f.width for f in frames) + 2 * PAD
    h = max(f.height for f in frames) + 2 * PAD
    out_frames = []
    for f in frames:
        canvas = Image.new('RGB', (w, h), BG)
        x, y = (w - f.width) // 2, (h - f.height) // 2
        shadow = Image.new('L', (w, h), 0)
        ImageDraw.Draw(shadow).rounded_rectangle((x, y + 6, x + f.width, y + f.height + 6), RADIUS, fill=90)
        shadow = shadow.filter(ImageFilter.GaussianBlur(12))
        canvas.paste((150, 156, 180), (0, 0), shadow)
        canvas.paste(f, (x, y), rounded(f, RADIUS))
        out_frames.append(canvas.quantize(colors=192, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE))
    durations = [100] * len(out_frames)
    durations[0] = 1200
    durations[-1] = 1500
    out_frames[0].save(out, save_all=True, append_images=out_frames[1:], duration=durations, loop=0, optimize=True, disposal=1)
    print(out, len(out_frames), 'frames', os.path.getsize(out) // 1024, 'KB', (w, h))


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
