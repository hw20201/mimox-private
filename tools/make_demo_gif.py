"""Builds docs/images/resize.gif from the frames of `mimox.exe --demo --tour DIR`
(DIR/frames: raw RGBA frames at the screen's resolution, and times.txt with
"<name> <width> <height> <ms>" per frame): each frame centred on a plain
background, with rounded corners and a soft shadow, timed as recorded.

    python tools/make_demo_gif.py DIR docs/images/resize.gif
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

BG = (236, 239, 247)
WIDTH = 840  # the widest frame, in the GIF
PAD = 30
RADIUS = 16
STEP = 110  # ms between GIF frames


def main(src, out):
    fdir = os.path.join(src, 'frames')
    rows = [l.split() for l in open(os.path.join(fdir, 'times.txt'), encoding='utf-8') if l.strip()]
    # Every frame at least STEP ms after the last one kept (the recording
    # runs at about 30 fps; the GIF does not need that).
    kept, last = [], -10**9
    for r in rows:
        if int(r[3]) - last >= STEP or r is rows[-1]:
            kept.append(r)
            last = int(r[3])
    rows = kept
    frames, times = [], []
    for name, w, h, t in rows:
        w, h = int(w), int(h)
        raw = open(os.path.join(fdir, name + '.rgba'), 'rb').read()
        frames.append(Image.frombytes('RGBA', (w, h), raw).convert('RGB'))
        times.append(int(t))
    scale = WIDTH / max(f.width for f in frames)
    frames = [f.resize((round(f.width * scale), round(f.height * scale)), Image.LANCZOS) for f in frames]
    cw = max(f.width for f in frames) + 2 * PAD
    ch = max(f.height for f in frames) + 2 * PAD
    out_frames = []
    for f in frames:
        canvas = Image.new('RGB', (cw, ch), BG)
        x, y = (cw - f.width) // 2, (ch - f.height) // 2
        shadow = Image.new('L', (cw, ch), 0)
        ImageDraw.Draw(shadow).rounded_rectangle((x, y + 8, x + f.width, y + f.height + 8), RADIUS, fill=80)
        canvas.paste((140, 146, 172), (0, 0), shadow.filter(ImageFilter.GaussianBlur(14)))
        mask = Image.new('L', f.size, 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, f.width - 1, f.height - 1), RADIUS, fill=255)
        canvas.paste(f, (x, y), mask)
        out_frames.append(canvas.quantize(colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE))
    # As recorded (GIF delays are in 10 ms steps); a longer first and last frame.
    durations = [max(20, round((times[i + 1] - times[i]) / 10) * 10) for i in range(len(times) - 1)] + [1800]
    durations[0] = max(durations[0], 1200)
    out_frames[0].save(out, save_all=True, append_images=out_frames[1:], duration=durations, loop=0, optimize=True, disposal=1)
    print(out, len(out_frames), 'frames', os.path.getsize(out) // 1024, 'KB', (cw, ch), f'{sum(durations) / 1000:.1f}s')


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
