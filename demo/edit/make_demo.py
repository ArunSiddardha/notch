#!/usr/bin/env python3
"""Cut the raw Notch demo recording into the polished demo video.

Raw: demo/raw/demo-20261210-0557.mp4 (4K60 HEVC, Notch's own windows + sound only).
Out: demo/edit/notch-demo.mp4 (1080p60 H.264, AAC, -16 LUFS).
Title card, 6 chapters with a notch-cut chip, 0.5 s crossfades, end card with the photo credit.
"""
import subprocess, sys

P = "/Users/arun/projects/notch-agent/demo"
RAW = f"{P}/raw/demo-20261210-0557.mp4"
CARDS = f"{P}/edit/cards"
OUT = sys.argv[1] if len(sys.argv) > 1 else f"{P}/edit/notch-demo.mp4"
X = 0.5            # crossfade
TITLE, END = 3.5, 5.0

# (start, end, chip) in raw seconds; chip None = continue the chapter
SEGS = [(1.5, 33.5, "c1"), (34.0, 56.5, "c2"), (56.5, 89.0, "c3"), (90.5, 108.0, "c4"),
        (109.0, 116.5, "c5"), (123.0, 144.0, None), (145.0, 178.0, "c6")]

args = ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error"]
fc, vids, auds = [], [], []
# 0: title, 1: end
args += ["-loop", "1", "-t", str(TITLE), "-framerate", "60", "-i", f"{CARDS}/title.png"]
args += ["-loop", "1", "-t", str(END), "-framerate", "60", "-i", f"{CARDS}/end.png"]
n = 2
seg_in, chip_in = [], {}
for s, e, c in SEGS:
    args += ["-ss", f"{s}", "-t", f"{e - s}", "-i", RAW]; seg_in.append(n); n += 1
for s, e, c in SEGS:
    if c and c not in chip_in:
        args += ["-loop", "1", "-t", "4.2", "-framerate", "60", "-i", f"{CARDS}/{c}.png"]; chip_in[c] = n; n += 1

def card(i, d, lab):
    fc.append(f"[{i}:v]scale=1920:1080,format=yuv420p,fps=60,setsar=1[{lab}v]")
    fc.append(f"anullsrc=r=48000:cl=stereo,atrim=0:{d}[{lab}a]")
    vids.append((f"{lab}v", d)); auds.append(f"{lab}a")

card(0, TITLE, "t")
for k, ((s, e, c), i) in enumerate(zip(SEGS, seg_in)):
    d = e - s
    base = f"[{i}:v]scale=1920:1080:flags=lanczos,fps=60,setsar=1,format=yuv420p"
    if c:
        fc.append(f"{base}[b{k}]")
        fc.append(f"[{chip_in[c]}:v]format=rgba,fade=in:st=0.6:d=0.45:alpha=1,fade=out:st=3.6:d=0.5:alpha=1,setpts=PTS+0/TB[ch{k}]")
        fc.append(f"[b{k}][ch{k}]overlay=0:0:eof_action=pass:format=auto,format=yuv420p[s{k}v]")
    else:
        fc.append(f"{base}[s{k}v]")
    fc.append(f"[{i}:a]aresample=48000,aformat=channel_layouts=stereo[s{k}a]")
    vids.append((f"s{k}v", d)); auds.append(f"s{k}a")
card(1, END, "e")

# chain crossfades
cur, curlen = vids[0]
for j, (lab, d) in enumerate(vids[1:], 1):
    out = f"x{j}"
    fc.append(f"[{cur}][{lab}]xfade=transition=fade:duration={X}:offset={curlen - X:.3f}[{out}]")
    cur, curlen = out, curlen + d - X
acur = auds[0]
for j, lab in enumerate(auds[1:], 1):
    out = f"y{j}"
    fc.append(f"[{acur}][{lab}]acrossfade=d={X}:c1=tri:c2=tri[{out}]")
    acur = out
fc.append(f"[{acur}]loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000[aout]")

args += ["-filter_complex", ";".join(fc), "-map", f"[{cur}]", "-map", "[aout]",
         "-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", "-profile:v", "high",
         "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", OUT]
print(f"total ≈ {curlen:.1f} s")
subprocess.run(args, check=True)
print("wrote", OUT)
