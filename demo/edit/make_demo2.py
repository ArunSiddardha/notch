#!/usr/bin/env python3
"""Notch demo v2: show-first, questions readable on a phone, music bed, chapter strip.

Shape (from research-library/notch/2026-12-10/best-product-demo-videos.md):
  open on the typed question (no logo first) -> one uncut take per interaction -> chapter strip with the
  current chapter lit -> plain ask at the end.
Zoom: each segment has keyframes (seconds into the segment, zoom). Zoom 1 = the whole screen; zoom ~1.6-2 =
  pushed in on the notch (top centre) so the question, the choices and the answer card read at phone size.
Sound: Notch's own voice and UI sounds from the recording, over "Orientation" (Silent Partner, YouTube Audio
  Library) ducked under the voice, mastered to -16 LUFS.
Usage: make_demo2.py segments.json [out.mp4]
"""
import json, subprocess, sys

P = "/Users/arun/projects/notch-agent/demo"
CARDS = f"{P}/edit/cards"
MUSIC = "/Users/arun/video-studio/assets/music_cinema_v2/atlas_A_hybrid_pulse/Orientation - Silent Partner.mp3"
X = 0.4            # crossfade between segments
END = 5.5

cfg = json.load(open(sys.argv[1]))
OUT = sys.argv[2] if len(sys.argv) > 2 else f"{P}/edit/notch-demo-v2.mp4"
SEGS = cfg["segments"]


def zoom_expr(keys):
    """Piecewise zoom with smoothstep easing between keyframes; t = seconds into the segment."""
    keys = sorted(keys)
    if len(keys) == 1:
        return f"{keys[0][1]}"
    expr = f"{keys[-1][1]}"
    for (t0, z0), (t1, z1) in reversed(list(zip(keys, keys[1:]))):
        u = f"clip((it-{t0})/{max(0.01, t1 - t0)},0,1)"
        seg = f"({z0}+({z1}-{z0})*{u}*{u}*(3-2*{u}))"
        expr = f"if(lt(it,{t1}),{seg},{expr})"
    return f"if(lt(it,{keys[0][0]}),{keys[0][1]},{expr})"


args = ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error"]
fc, vids, auds = [], [], []
n = 0
seg_in = []
for sg in SEGS:
    args += ["-ss", f"{sg['s']}", "-t", f"{sg['e'] - sg['s']}", "-i", f"{P}/raw/{sg['src']}"]
    seg_in.append(n); n += 1
overlay_in = {}
for sg in SEGS:
    for ov in sg.get("overlays", []):
        if ov["card"] not in overlay_in:
            args += ["-loop", "1", "-framerate", "60", "-i", f"{CARDS}/{ov['card']}.png"]
            overlay_in[ov["card"]] = n; n += 1
args += ["-loop", "1", "-t", str(END), "-framerate", "60", "-i", f"{CARDS}/end2.png"]; end_in = n; n += 1
args += ["-stream_loop", "1", "-i", MUSIC]; music_in = n; n += 1

for k, (sg, i) in enumerate(zip(SEGS, seg_in)):
    d = sg["e"] - sg["s"]
    z = sg.get("zoom", 1)
    if z == "notch":
        # close-up on the notch: the strip under it (1640x500 of the 4K frame) enlarged and centred,
        # over a dark, blurred copy of the whole screen
        fc.append(f"[{i}:v]fps=60,setsar=1,trim=duration={d:.3f},setpts=PTS-STARTPTS,split=2[bg{k}][fg{k}]")
        fc.append(f"[bg{k}]scale=960:540,boxblur=24:2,eq=brightness=-0.12:saturation=1.1,scale=1920:1080[bgs{k}]")
        fc.append(f"[fg{k}]crop=1640:500:1100:0,scale=1900:580:flags=lanczos[fgs{k}]")
        fc.append(f"[bgs{k}][fgs{k}]overlay=10:190,format=yuv420p[b{k}]")
    elif isinstance(z, dict):
        # a framed region of the 4K screen: x, y, w (16:9)
        cw = int(z["w"]) // 2 * 2; ch = int(cw * 9 / 16) // 2 * 2
        fc.append(f"[{i}:v]fps=60,setsar=1,crop={cw}:{ch}:{int(z['x'])}:{int(z['y'])},scale=1920:1080:flags=lanczos,"
                  f"format=yuv420p,trim=duration={d:.3f},setpts=PTS-STARTPTS[b{k}]")
    else:
        z = float(z)
        # 4K -> 1080p; zoom > 1 = pushed in at the top centre, a fixed crop (no per-frame drift)
        cw, ch = int(3840 / z) // 2 * 2, int(2160 / z) // 2 * 2
        fc.append(f"[{i}:v]fps=60,setsar=1,crop={cw}:{ch}:{(3840 - cw) // 2}:0,scale=1920:1080:flags=lanczos,"
                  f"format=yuv420p,trim=duration={d:.3f},setpts=PTS-STARTPTS[b{k}]")
    cur = f"b{k}"
    for j, ov in enumerate(sg.get("overlays", [])):
        st, en = ov.get("from", 0), min(ov.get("to", d), d)
        fi, fo = ov.get("fade", 0.4), ov.get("fade", 0.4)
        fc.append(f"[{overlay_in[ov['card']]}:v]format=rgba,trim=duration={d:.3f},setpts=PTS-STARTPTS,"
                  f"fade=in:st={st}:d={fi}:alpha=1,fade=out:st={max(st, en - fo):.3f}:d={fo}:alpha=1[o{k}_{j}]")
        fc.append(f"[{cur}][o{k}_{j}]overlay=0:0:format=auto,format=yuv420p[v{k}_{j}]")
        cur = f"v{k}_{j}"
    vids.append((cur, d))
    mute = ",volume=0" if sg.get("mute") else ""
    fc.append(f"[{i}:a]aresample=48000,aformat=channel_layouts=stereo,atrim=duration={d:.3f},asetpts=PTS-STARTPTS{mute},apad=whole_dur={d:.3f}[a{k}]")
    auds.append(f"a{k}")

fc.append(f"[{end_in}:v]scale=1920:1080,format=yuv420p,fps=60,setsar=1[endv]")
fc.append(f"anullsrc=r=48000:cl=stereo,atrim=0:{END}[enda]")
vids.append(("endv", END)); auds.append("enda")

cur, total = vids[0]
for j, (lab, d) in enumerate(vids[1:], 1):
    fc.append(f"[{cur}][{lab}]xfade=transition=fade:duration={X}:offset={total - X:.3f}[x{j}]")
    cur, total = f"x{j}", total + d - X
acur = auds[0]
for j, lab in enumerate(auds[1:], 1):
    fc.append(f"[{acur}][{lab}]acrossfade=d={X}:c1=tri:c2=tri[y{j}]")
    acur = f"y{j}"

# Notch's voice (lifted a little), the music ducked under it, music swells into the end card
fc.append(f"[{acur}]volume=1.6,asplit=2[voice][key]")
mstart = cfg.get("music_start", 0)
fc.append(f"[{music_in}:a]aresample=48000,aformat=channel_layouts=stereo,atrim=start={mstart}:duration={total:.3f},"
          f"asetpts=PTS-STARTPTS,highpass=f=70,lowshelf=g=-4:f=120,volume={cfg.get('music_gain', 0.32)},afade=in:st=0:d=1.2,afade=out:st={total - 2.5:.3f}:d=2.5[m0]")
fc.append("[m0][key]sidechaincompress=threshold=0.008:ratio=16:attack=10:release=700:makeup=1[mduck]")
fc.append("[voice][mduck]amix=inputs=2:duration=first:normalize=0,loudnorm=I=-16:TP=-1.5:LRA=11,aresample=48000[aout]")

args += ["-filter_complex", ";".join(fc), "-map", f"[{cur}]", "-map", "[aout]", "-t", f"{total:.3f}",
         "-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", "-profile:v", "high",
         "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", OUT]
print(f"total ≈ {total:.1f} s")
subprocess.run(args, check=True)
print("wrote", OUT)
