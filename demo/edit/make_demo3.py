#!/usr/bin/env python3
"""Notch demo v3: spoken questions, eased camera, sound layer.

Applies the installed demo skills:
- screenstudio-alt: a virtual camera over the 4K recording with smootherstep easing (zero velocity at both ends),
  zoompan driven by on/FPS (animated scale->crop wedges ffmpeg), crisp because it crops 4K down to 1080p.
  A target at the top edge (the notch) uses the edge floor cy >= H/(2z) so it stays framed, not clamped.
- product-demo: sound chosen by what happens, not by element: a click per press, a pop when a big result lands,
  a whoosh only when the screen changes (chapter). Gains 0.2-0.5; SFX never key the music ducking.
- demo-video: hook on the question within 3 s, one idea per shot, hold the result, plain ask at the end.

Segment camera: list of [t, z, cx, cy] keyframes (seconds into the segment, zoom, centre in 4K pixels).
Usage: make_demo3.py segments_v3.json [out.mp4]
"""
import json, os, subprocess, sys

P = "/Users/arun/projects/notch-agent/demo"
CARDS = f"{P}/edit/cards"
SFX = "/Users/arun/.claude/skills/sound-effects/sfx"
SOUNDS = {"click": f"{SFX}/click/kenney-interface-click-001.ogg",
          "pop": f"{SFX}/pop/fs-824189-pop-in-sfx.ogg",
          "whoosh": f"{SFX}/transition/fs-786514-swoosh-v2.ogg"}
MUSIC = "/Users/arun/video-studio/assets/music_cinema_v2/atlas_A_hybrid_pulse/Orientation - Silent Partner.mp3"
FFMPEG = "/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg"
FPS = 60
X = 0.4            # crossfade between segments
END = 5.5
W, H = 3840, 2160
# FLAT=1: no drawn laptop. Use the raw MacBook-screen recording (3024x1964) and output the screen's own shape
# (1920x1248, the Mac's 16:10-ish ratio). Camera keys stay in laptop-canvas pixels and are mapped onto the screen.
FLAT = os.environ.get("FLAT") == "1"
RAW_OF = {"lap4-error.mp4": "demo-20261212-185737.mp4", "lap4-jet.mp4": "demo-20261212-184838.mp4",
          "lap4-kyoto.mp4": "demo-20261212-184434.mp4", "lap4-landing.mp4": "demo-20261212-185032.mp4",
          "lap4-photo.mp4": "demo-20261212-185912.mp4", "lap5-kyoto.mp4": "demo-20261212-190752.mp4"}
SX, SY, SW = 680, 230, 2480           # where the screen sits on the laptop canvas
OW, OH = (1920, 1248) if FLAT else (1920, 1080)

cfg = json.load(open(sys.argv[1]))
END = cfg.get("end", END)
OUT = sys.argv[2] if len(sys.argv) > 2 else f"{P}/edit/notch-demo-v3.mp4"
SEGS = cfg["segments"]
SRC = cfg["sources"]
PRESETS = {"top": [2.4, W / 2, 450], "wide": [1.0, W / 2, H / 2]}


def keys_of(sg):
    cam = sg.get("cam", "wide")
    if isinstance(cam, str):
        cam = [[0] + PRESETS[cam]]
    return [[k[0]] + (PRESETS[k[1]] if isinstance(k[1], str) else k[1:]) for k in cam]


def eased(keys, idx):
    """Piecewise value over T (seconds) with smootherstep between keyframes."""
    keys = sorted(keys)
    if len(keys) == 1:
        return f"{keys[0][idx]}"
    expr = f"{keys[-1][idx]}"
    for a, b in reversed(list(zip(keys, keys[1:]))):
        t0, t1, v0, v1 = a[0], b[0], a[idx], b[idx]
        u = f"clip((T-{t0})/{max(0.01, t1 - t0)},0,1)"
        seg = f"({v0}+({v1}-{v0})*{u}*{u}*{u}*({u}*({u}*6-15)+10))"
        expr = f"if(lt(T,{t1}),{seg},{expr})"
    return f"if(lt(T,{keys[0][0]}),{keys[0][idx]},{expr})"


def flat_keys(keys):
    k2 = 3024 / SW
    return [[k[0], max(1.0, k[1] * SW / W), (k[2] - SX) * k2, (k[3] - SY) * k2] for k in keys]


def camera(keys):
    if FLAT:
        keys = flat_keys(keys)
    T = f"(on/{FPS})"
    z = eased(keys, 1).replace("T", T)
    cx = eased(keys, 2).replace("T", T)
    cy = eased(keys, 3).replace("T", T)
    x = f"clip(({cx})-iw/zoom/2,0,iw-iw/zoom)"
    y = f"clip(({cy})-ih/zoom/2,0,ih-ih/zoom)"
    return f"zoompan=z='{z}':x='{x}':y='{y}':d=1:s={OW}x{OH}:fps={FPS}"


import os
TMP = f"{P}/edit/_v3seg" + ("_flat" if FLAT else "")
os.makedirs(TMP, exist_ok=True)
# pass 1: each segment on its own (one 4K decode at a time), camera applied, to a 1080p intermediate
for k, sg in enumerate(SEGS):
    out_k = f"{TMP}/seg{k:02d}.mov"
    sig = json.dumps(dict(sg, _file=SRC[sg["src"]]), sort_keys=True)  # source file is part of the cache key
    if os.path.exists(out_k) and os.path.exists(out_k + ".json") and open(out_k + ".json").read() == sig:
        continue
    d = sg["e"] - sg["s"]
    hold = sg.get("hold", 0)
    if sg.get("cam") == "notch":
        # the strip under the notch, enlarged and centred over a dark blurred copy of the whole screen,
        # easing in from 96% to 100% (an entrance, not a jump)
        notch_crop = "crop=2000:270:512:0,scale=1900:257" if FLAT else "crop=1640:415:1100:0,scale=1900:481"
        g = (f"[0:v]fps={FPS},setsar=1,split=2[bg][fg];[bg]scale=960:540,boxblur=24:2,colorchannelmixer=rr=0.22:gg=0.22:bb=0.28,scale={OW}:{OH}[bgs];"
             f"[fg]{notch_crop}:flags=lanczos[fgs];[bgs][fgs]overlay=10:(H-h)/2,format=yuv420p,"
             f"trim=duration={d:.3f},setpts=PTS-STARTPTS[v]")
    else:
        g = f"[0:v]fps={FPS},setsar=1,{camera(keys_of(sg))},format=yuv420p,trim=duration={d:.3f},setpts=PTS-STARTPTS[v]"
    if hold:
        # freeze the last frame for `hold` s (the moment to read), voice faded out under it
        g = g[:-3] + f",tpad=stop_mode=clone:stop_duration={hold}[v];[0:a]afade=out:st={d - 0.6:.3f}:d=0.6,apad=pad_dur={hold}[a]"
    subprocess.run([FFMPEG, "-y", "-hide_banner", "-loglevel", "error", "-ss", f"{sg['s']}", "-t", f"{d}",
                    "-i", f"{P}/raw/{RAW_OF[SRC[sg['src']]] if FLAT else SRC[sg['src']]}", "-filter_complex", g,
                    "-map", "[v]", "-map", "[a]" if hold else "0:a", "-c:v", "libx264", "-preset", "fast", "-crf", "12", "-c:a", "pcm_s16le", out_k], check=True)
    open(out_k + ".json", "w").write(sig)
    print("segment", k, "done", flush=True)

args = [FFMPEG, "-y", "-hide_banner", "-loglevel", "error"]
fc, vids, auds = [], [], []
n = 0
seg_in = []
for k, sg in enumerate(SEGS):
    args += ["-i", f"{TMP}/seg{k:02d}.mov"]
    seg_in.append(n); n += 1
overlay_in = {}
for sg in SEGS:
    for ov in sg.get("overlays", []):
        if ov["card"] not in overlay_in:
            args += ["-loop", "1", "-framerate", str(FPS), "-i", f"{CARDS}/{ov['card']}.png"]  # 1920x1080 cards: centred on the taller frame
            overlay_in[ov["card"]] = n; n += 1
args += ["-loop", "1", "-t", str(END), "-framerate", str(FPS), "-i", f"{CARDS}/end2-mac.png" if FLAT else f"{CARDS}/end2.png"]; end_in = n; n += 1
args += ["-stream_loop", "1", "-i", MUSIC]; music_in = n; n += 1
sfx_in = {}
for name, path in SOUNDS.items():
    args += ["-i", path]; sfx_in[name] = n; n += 1

starts, total = [], 0.0
for k, (sg, i) in enumerate(zip(SEGS, seg_in)):
    d = sg["e"] - sg["s"] + sg.get("hold", 0)
    starts.append(total if k == 0 else total - X)
    total = d if k == 0 else total + d - X
    fc.append(f"[{i}:v]fps={FPS},setsar=1,format=yuv420p,trim=duration={d:.3f},setpts=PTS-STARTPTS[b{k}]")
    cur = f"b{k}"
    for j, ov in enumerate(sg.get("overlays", [])):
        st, en = ov.get("from", 0), min(ov.get("to", d), d)
        f = ov.get("fade", 0.3)
        fc.append(f"[{overlay_in[ov['card']]}:v]format=rgba,trim=duration={d:.3f},setpts=PTS-STARTPTS,"
                  f"fade=in:st={st}:d={f}:alpha=1,fade=out:st={max(st, en - f):.3f}:d={f}:alpha=1[o{k}_{j}]")
        fc.append(f"[{cur}][o{k}_{j}]overlay=0:(H-h)/2:format=auto,format=yuv420p[v{k}_{j}]")
        cur = f"v{k}_{j}"
    vids.append((cur, d))
    mute = ",volume=0" if sg.get("mute") else ""
    fc.append(f"[{i}:a]aresample=48000,aformat=channel_layouts=stereo,atrim=duration={d:.3f},asetpts=PTS-STARTPTS{mute},apad=whole_dur={d:.3f}[a{k}]")
    auds.append(f"a{k}")

fc.append(f"[{end_in}:v]scale={OW}:{OH}:force_original_aspect_ratio=decrease,pad={OW}:{OH}:(ow-iw)/2:(oh-ih)/2:color=0x0B0B0F,format=yuv420p,fps={FPS},setsar=1[endv]")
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

# sound layer: every event placed at its output time
events = []
for k, sg in enumerate(SEGS):
    for t, name, g in sg.get("sfx", []):
        events.append((starts[k] + t, name, g))
uses = {}
for t, name, g in events:
    uses.setdefault(name, []).append((t, g))
sfx_labels = []
for name, lst in uses.items():
    fc.append(f"[{sfx_in[name]}:a]aresample=48000,aformat=channel_layouts=stereo,asplit={len(lst)}" + "".join(f"[{name}{q}]" for q in range(len(lst))))
    for q, (t, g) in enumerate(lst):
        ms = int(t * 1000)
        fc.append(f"[{name}{q}]adelay={ms}|{ms},volume={g},apad=whole_dur={total:.3f}[fx_{name}{q}]")
        sfx_labels.append(f"[fx_{name}{q}]")

fc.append(f"[{acur}]volume=1.6,asplit=2[voice][key]")
mstart = cfg.get("music_start", 0)
fc.append(f"[{music_in}:a]aresample=48000,aformat=channel_layouts=stereo,atrim=start={mstart}:duration={total:.3f},"
          f"asetpts=PTS-STARTPTS,highpass=f=70,lowshelf=g=-4:f=120,volume={cfg.get('music_gain', 0.07)},afade=in:st=0:d=1.2,afade=out:st={total - 2.5:.3f}:d=2.5[m0]")
fc.append("[m0][key]sidechaincompress=threshold=0.008:ratio=16:attack=10:release=700:makeup=1[mduck]")
mix_in = "[voice][mduck]" + "".join(sfx_labels)
fc.append(f"{mix_in}amix=inputs={2 + len(sfx_labels)}:duration=first:normalize=0,alimiter=limit=0.95,loudnorm=I=-14:TP=-1.0:LRA=11,aresample=48000[aout]")

args += ["-filter_complex", ";".join(fc), "-map", f"[{cur}]", "-map", "[aout]", "-t", f"{total:.3f}",
         "-c:v", "libx264", "-preset", "medium", "-crf", "17", "-pix_fmt", "yuv420p", "-profile:v", "high",
         "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", OUT]
print(f"total ≈ {total:.1f} s, {len(events)} sound events")
subprocess.run(args, check=True)
print("wrote", OUT)
