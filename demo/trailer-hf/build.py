#!/usr/bin/env python3
"""Writes the Notch launch trailer as a HyperFrames project: index.html + compositions/*.html.
Each beat: the black notch on a silver ground widens into a pill, Arun's question (AI-cloned voice) types in
word by word on its real timing, then the pill grows into the real recording of Notch answering.
Run: /usr/bin/python3 build.py  (then npx hyperframes check / snapshot / render)."""
import json, os

P = os.path.dirname(os.path.abspath(__file__))
os.makedirs(f"{P}/compositions", exist_ok=True)

GROUND, INK, ACCENT, GREY = "#E6E7EA", "#0B0B0D", "#3D7BFF", "#6B6C72"
PILL_W, PILL_H = 1560, 230            # open pill
REST_W, REST_H = 300, 38              # closed notch
LEAD, TAIL, GROW = 0.30, 0.25, 0.60   # voice starts LEAD s into the beat; pill grows TAIL s after it ends

# (id, voice file, voice length, [(word, start)], videos [(file, dur)], exit, extra)
BEATS = [
    ("jet", "q-jet.wav", 2.45,
     [("Hey", 0), ("Notch,", .16), ("how", .66), ("does", .98), ("a", 1.18), ("jet", 1.28), ("engine", 1.50), ("actually", 1.76), ("work?", 2.10)],
     [("v-jet.mp4", 5.8)], "shrink", {"hint": True}),
    ("land", "q-land.wav", 2.92,
     [("Build", .04), ("a", .32), ("landing", .42), ("page", .72), ("for", 1.04), ("my", 1.28), ("bakery,", 1.46), ("Crumb", 2.08), ("and", 2.44), ("Co.", 2.66)],
     [("v-land.mp4", 3.0), ("v-page.mp4", 2.8)], "whip", {"open": True}),
    ("error", "q-error.wav", 1.33,
     [("What", .04), ("does", .44), ("this", .60), ("error", .78), ("mean?", 1.04)],
     [("v-error.mp4", 4.8)], "shrink", {}),
    ("photo", "q-photo.wav", 2.34,
     [("How", .04), ("do", .36), ("I", .44), ("make", .54), ("this", .74), ("photo", .92), ("warmer", 1.18), ("and", 1.54), ("a", 1.76), ("bit", 1.84), ("brighter?", 1.98)],
     [("v-photo.mp4", 4.8)], "dip", {}),
    ("kyoto", "q-kyoto.wav", 3.20,
     [("I", .05), ("am", .11), ("in", .25), ("Kyoto", .39), ("on", .75), ("the", 1.03), ("18th.", 1.13), ("Plan", 1.85), ("two", 2.21), ("days", 2.45), ("for", 2.69), ("me.", 2.93)],
     [("v-route.mp4", 4.0)], "shrink", {}),
    ("stage", "q-stage.wav", 1.75,
     [("Show", .03), ("me", .61), ("that", .77), ("wooden", .97), ("stage.", 1.27)],
     [("v-stage.mp4", 8.0)], "shrink", {}),
]
CLAIM_D, END_D = 2.9, 7.0

def inset(w, h, r):
    """clip-path for a notch-shaped rect of w x h hanging from the top centre (flat top, rounded bottom)."""
    side = (1920 - w) / 2
    return f"inset(0px {side:.1f}px {1080 - h:.1f}px {side:.1f}px round 0px 0px {r}px {r}px)"

FULL = "inset(0px 0px 0px 0px round 0px 0px 0px 0px)"
OPEN = inset(PILL_W, PILL_H, 56)
REST = inset(REST_W, REST_H, 22)

BASE_CSS = f"""
#root {{ position:absolute; inset:0; background:{GROUND}; overflow:hidden; font-family:Inter, sans-serif; }}
.notch {{ position:absolute; left:50%; top:0; width:{REST_W}px; height:{REST_H}px; margin-left:-{REST_W//2}px;
         background:#000; border-radius:0 0 22px 22px; }}
"""

def beat_html(b):
    bid, wav, vdur, words, vids, exit_kind, extra = b
    g = LEAD + vdur + TAIL
    dv = sum(d for _, d in vids)
    dur = round(g + dv, 3)
    w_html = " ".join(f'<span class="w" id="{bid}-w{i}">{w}</span>' for i, (w, _) in enumerate(words))
    vid_tags, t = [], g
    for i, (f, d) in enumerate(vids):
        vid_tags.append(f'<video id="{bid}-v{i}" class="clip vid" data-start="{t:.3f}" data-duration="{d:.3f}" data-track-index="2" '
                        f'src="assets/{f}" muted playsinline></video>')
        t += d
    hint = (f'<div id="{bid}-hint" class="hint">Hold <b>Control</b> + <b>Option</b> and ask</div>' if extra.get("hint") else "")
    css = BASE_CSS + f"""
#{bid}-pill {{ position:absolute; left:50%; top:0; width:{REST_W}px; height:{REST_H}px; transform:translateX(-50%);
  background:#000; border-radius:0 0 22px 22px; display:flex; align-items:center; overflow:hidden; }}
#root {{ background:#111 url(assets/bg-{bid}.jpg) center/cover no-repeat; }}
#{bid}-text {{ position:absolute; left:96px; right:150px; top:0; bottom:0; display:flex; align-items:center; color:#6e6f76; font-weight:700; font-size:62px; line-height:1.12; letter-spacing:-0.01em; opacity:0; }}
#{bid}-dot {{ position:absolute; right:64px; top:50%; width:26px; height:26px; margin-top:-13px; border-radius:50%; background:{ACCENT}; opacity:0; }}
.q {{ margin:0; text-wrap:balance; width:100%; }}
.w {{ display:inline; }}
.hint {{ position:absolute; left:0; right:0; top:300px; text-align:center; font-size:42px; font-weight:400; color:rgba(255,255,255,0.82); opacity:0; }}
.hint b {{ font-weight:700; color:#fff; }}
#{bid}-wrap {{ position:absolute; inset:0; clip-path:{OPEN}; opacity:0; z-index:5; }}
.vid {{ position:absolute; left:0; top:0; width:1920px; height:1080px; object-fit:cover; }}
#{bid}-dim {{ position:absolute; inset:0; background:#000; opacity:0; z-index:6; }}
"""
    first = extra.get("hint")
    pw0, ph0, r0 = (PILL_W, PILL_H, 56) if first else (REST_W, REST_H, 22)
    js = [f'tl.fromTo("#{bid}-pill", {{width:{pw0}, height:{ph0}, borderRadius:"0px 0px {r0}px {r0}px"}}, '
          f'{{width:{PILL_W}, height:{PILL_H}, borderRadius:"0px 0px 56px 56px", duration:0.34, ease:"power3.out"}}, 0.02);',
          f'tl.fromTo("#{bid}-text", {{opacity:{1 if first else 0}}}, {{opacity:1, duration:0.12}}, 0.22);',
          f'tl.fromTo("#{bid}-dot", {{opacity:{1 if first else 0}, scale:{1 if first else 0.4}}}, {{opacity:1, scale:1, duration:0.2, ease:"power3.out"}}, 0.22);']
    for i, (_, s) in enumerate(words):
        js.append(f'tl.fromTo("#{bid}-w{i}", {{color:"#6e6f76"}}, {{color:"#ffffff", duration:0.09, ease:"none"}}, {LEAD + s:.3f});')
    if extra.get("hint"):
        js.append(f'tl.fromTo("#{bid}-hint", {{opacity:1, filter:"blur(0px)"}}, {{opacity:1, filter:"blur(0px)", duration:0.01}}, 0);')
        js.append(f'tl.to("#{bid}-hint", {{opacity:0, filter:"blur(6px)", duration:0.18, ease:"power2.in"}}, {g - 0.2:.3f});')
    # the pill grows into the recording
    js.append(f'tl.to("#{bid}-text, #{bid}-dot", {{opacity:0, duration:0.15, ease:"power2.in"}}, {g:.3f});')
    js.append(f'tl.fromTo("#{bid}-wrap", {{clipPath:"{OPEN}", opacity:0}}, {{clipPath:"{FULL}", opacity:1, duration:{GROW}, ease:"power2.inOut"}}, {g:.3f});')
    # exit, inside the beat's last 0.5 s
    if exit_kind == "shrink":
        js.append(f'tl.to("#{bid}-wrap", {{clipPath:"{REST}", duration:0.5, ease:"power3.in"}}, {dur - 0.5:.3f});')
    elif exit_kind == "whip":
        js.append(f'tl.to("#{bid}-wrap", {{y:-1080, filter:"blur(18px)", duration:0.3, ease:"power3.in"}}, {dur - 0.3:.3f});')
    elif exit_kind == "dip":
        js.append(f'tl.to("#{bid}-dim", {{opacity:0.4, duration:0.1, ease:"none"}}, {dur - 0.1:.3f});')
    open_audio = ""
    if extra.get("open"):
        t_open = g + vids[0][1] - 0.6
        open_audio = f'<audio id="{bid}-open" class="clip" data-start="{t_open:.3f}" data-duration="0.54" data-track-index="4" src="assets/q-open.wav" data-volume="1"></audio>'
    html = f"""<template>
  <style>{css}</style>
  <div id="root" data-composition-id="{bid}" data-width="1920" data-height="1080">
    <div id="{bid}-pill"><div id="{bid}-text"><p class="q">{w_html}</p></div><div id="{bid}-dot"></div></div>
    {hint}
    <div id="{bid}-wrap">
      {chr(10).join('      ' + v for v in vid_tags)}
    </div>
    <div id="{bid}-dim"></div>
    <audio id="{bid}-q" class="clip" data-start="{LEAD}" data-duration="{vdur}" data-track-index="3" src="assets/{wav}" data-volume="1"></audio>
    {open_audio}
  </div>
  <script>
    const tl = gsap.timeline({{ paused: true }});
    {chr(10).join('    ' + j for j in js)}
    window.__timelines["{bid}"] = tl;
  </script>
</template>
"""
    open(f"{P}/compositions/{bid}.html", "w").write(html)
    return dur

def claim_html():
    css = BASE_CSS + f"""
.cl {{ position:absolute; left:0; right:0; text-align:center; font-weight:900; font-size:132px; letter-spacing:-0.035em; color:{INK}; line-height:1; }}
#cl-1 {{ top:360px; }} #cl-2 {{ top:520px; }}
.cl span {{ display:inline-block; opacity:0; }}
.acc {{ color:{ACCENT}; }}
"""
    l1 = ["Ask", "it", "anything."]
    l2 = [("It", ""), ("works", "acc"), ("with", "acc"), ("you.", "acc")]
    s1 = " ".join(f'<span id="cl-a{i}">{w}</span>' for i, w in enumerate(l1))
    s2 = " ".join(f'<span id="cl-b{i}" class="{c}">{w}</span>' for i, (w, c) in enumerate(l2))
    js = []
    for i in range(len(l1)):
        js.append(f'tl.fromTo("#cl-a{i}", {{opacity:0, filter:"blur(8px)"}}, {{opacity:1, filter:"blur(0px)", duration:0.14, ease:"power4.out"}}, {0.15 + i * 0.08:.3f});')
    for i in range(len(l2)):
        js.append(f'tl.fromTo("#cl-b{i}", {{opacity:0, filter:"blur(8px)"}}, {{opacity:1, filter:"blur(0px)", duration:0.14, ease:"power4.out"}}, {0.75 + i * 0.08:.3f});')
    js.append(f'tl.to(".cl span", {{opacity:0, filter:"blur(8px)", duration:0.2, ease:"power2.in"}}, {CLAIM_D - 0.22:.3f});')
    html = f"""<template>
  <style>{css}</style>
  <div id="root" data-composition-id="claim" data-width="1920" data-height="1080">
    <div class="notch"></div>
    <div id="cl-1" class="cl">{s1}</div>
    <div id="cl-2" class="cl">{s2}</div>
  </div>
  <script>
    const tl = gsap.timeline({{ paused: true }});
    {chr(10).join('    ' + j for j in js)}
    window.__timelines["claim"] = tl;
  </script>
</template>
"""
    open(f"{P}/compositions/claim.html", "w").write(html)

def end_html():
    css = BASE_CSS + f"""
#end-logo {{ position:absolute; left:50%; top:0; width:230px; height:230px; margin-left:-360px; z-index:1; }}
#end-name {{ position:absolute; left:50%; top:0; margin-left:-100px; font-weight:900; font-size:190px; letter-spacing:-0.045em; color:{INK}; line-height:230px; }}
.notch {{ z-index:3; }}
#end-sub {{ position:absolute; left:0; right:0; top:560px; text-align:center; font-weight:700; font-size:52px; color:{INK}; letter-spacing:-0.01em; }}
#end-url {{ position:absolute; left:0; right:0; top:650px; text-align:center; font-weight:700; font-size:46px; color:{ACCENT}; }}
#end-fine {{ position:absolute; left:200px; right:200px; top:900px; text-align:center; font-weight:400; font-size:28px; line-height:1.4; color:{GREY}; }}
"""
    js = [
        # the mark drops out of the notch and settles
        'tl.fromTo("#end-logo", {y:-240, scale:0.55}, {y:250, scale:1, duration:0.75, ease:"back.out(1.25)"}, 0.15);',
        'tl.fromTo("#end-name", {y:250, clipPath:"inset(0% 100% 0% 0%)"}, {y:250, clipPath:"inset(0% 0% 0% 0%)", duration:0.45, ease:"power3.out"}, 0.7);',
        'tl.fromTo("#end-sub", {opacity:0, filter:"blur(8px)"}, {opacity:1, filter:"blur(0px)", duration:0.18, ease:"power4.out"}, 1.25);',
        'tl.fromTo("#end-url", {opacity:0, filter:"blur(8px)"}, {opacity:1, filter:"blur(0px)", duration:0.18, ease:"power4.out"}, 1.55);',
        'tl.fromTo("#end-fine", {opacity:0}, {opacity:1, duration:0.3, ease:"none"}, 1.5);',
    ]
    html = f"""<template>
  <style>{css}</style>
  <div id="root" data-composition-id="end" data-width="1920" data-height="1080">
    <img id="end-logo" src="assets/logo.png" alt="Notch app icon" />
    <div class="notch"></div>
    <div id="end-name">Notch</div>
    <div id="end-sub">Free and open source, for Mac</div>
    <div id="end-url">github.com/ArunSiddardha/notch</div>
    <div id="end-fine">Real recordings, thinking time trimmed. Questions in my voice (AI clone). Music: “Orientation”, Silent Partner. Photo: “Tram 28, Lisbon”, Christine Zenino, CC BY 2.0.</div>
  </div>
  <script>
    const tl = gsap.timeline({{ paused: true }});
    {chr(10).join('    ' + j for j in js)}
    window.__timelines["end"] = tl;
  </script>
</template>
"""
    open(f"{P}/compositions/end.html", "w").write(html)

hosts, t = [], 0.0
for b in BEATS:
    d = beat_html(b)
    hosts.append((b[0], t, d)); t += d
claim_html(); hosts.append(("claim", t, CLAIM_D)); t += CLAIM_D
end_html(); hosts.append(("end", t, END_D)); t += END_D
total = round(t, 3)

host_tags = "\n".join(
    f'      <div id="{h}" data-composition-id="{h}" data-composition-src="compositions/{h}.html" data-start="{s:.3f}" '
    f'data-duration="{d:.3f}" data-track-index="1" data-track-kind="graphics" data-width="1920" data-height="1080"></div>'
    for h, s, d in hosts)
index = f"""<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=1920, height=1080" />
    <script src="https://cdn.jsdelivr.net/npm/gsap@3.15.0/dist/gsap.min.js"></script>
    <style>
      * {{ margin:0; padding:0; box-sizing:border-box; }}
      html, body {{ margin:0; width:1920px; height:1080px; overflow:hidden; background:{GROUND}; }}
      #root {{ position:relative; width:100%; height:100%; }}
      #ground {{ position:absolute; inset:0; background:{GROUND}; }}
    </style>
  </head>
  <body>
    <div id="root" data-composition-id="main" data-start="0" data-duration="{total}" data-width="1920" data-height="1080">
      <div id="ground"></div>
{host_tags}
      <audio id="music" class="clip" data-start="0" data-duration="{total}" data-track-index="5" src="assets/music.m4a" data-volume="0.22" data-fade-in="0.8" data-fade-out="2.5"></audio>
    </div>
    <script>
      const tl = gsap.timeline({{ paused: true }});
      window.__timelines["main"] = tl;
    </script>
  </body>
</html>
"""
open(f"{P}/index.html", "w").write(index)
print("total", total, [(h, round(s, 2), round(d, 2)) for h, s, d in hosts])
