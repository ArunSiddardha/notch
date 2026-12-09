//
//  GraphicExampleStoryboard.swift
//  Reference graphic for STEPS / HOW-TO / PROCESSES: a hand-drawn storyboard, not a list. Each step is a panel
//  with a small ink drawing of what actually happens (the real objects), a big step number, a 2-4 word caption
//  and one chip with the real figure; curved arrows lead from panel to panel; panels pop in with the voice.
//

enum GraphicExampleStoryboard {
    static let passport = #"""
<svg viewBox="0 0 760 420" width="100%" height="100%">
<style>
 .panel{fill:#FFFDF7;stroke:var(--ink);stroke-width:2.2}
 .ink{fill:none;stroke:var(--ink);stroke-width:2.4;stroke-linecap:round;stroke-linejoin:round}
 .thin{fill:none;stroke:var(--ink);stroke-width:1.6;stroke-linecap:round}
 .cap{font-size:17px;fill:var(--ink)}
 .n{font-size:20px;fill:#fff;font-weight:700;text-anchor:middle}
 .chip{font:600 11.5px -apple-system,system-ui;text-anchor:middle}
 .arrow{fill:none;stroke:var(--muted);stroke-width:2;stroke-linecap:round;stroke-dasharray:3 6}
</style>

<!-- 1 · fill the form online -->
<g id="p1" class="pop" data-part="Fill the form online" filter="url(#rough)">
 <rect class="panel" x="20" y="20" width="220" height="180" rx="14"/>
 <rect x="70" y="52" width="120" height="76" rx="6" fill="var(--blue-f)" stroke="var(--blue)" stroke-width="2.4"/>
 <path class="ink" d="M58 136 L202 136 L190 146 L70 146 Z"/>
 <rect x="80" y="62" width="22" height="26" rx="3" fill="#fff" stroke="var(--blue)" stroke-width="1.6"/>
 <path class="thin" d="M110 66 H178 M110 76 H170 M110 86 H160 M82 100 H178 M82 110 H150"/>
 <circle cx="44" cy="44" r="15" fill="var(--blue)"/><text class="n" x="44" y="51">1</text>
 <text class="cap" x="130" y="176" text-anchor="middle">Fill the form online</text>
</g>
<g class="pop" id="c1"><rect x="96" y="185" width="68" height="20" rx="10" fill="var(--blue-f)" stroke="var(--blue)"/><text class="chip" x="130" y="199" style="fill:var(--blue)">20 min</text></g>

<!-- 2 · book a slot -->
<g id="p2" class="pop" data-part="Book a slot" filter="url(#rough)">
 <rect class="panel" x="270" y="20" width="220" height="180" rx="14"/>
 <rect x="320" y="48" width="120" height="94" rx="8" fill="#fff" stroke="var(--purple)" stroke-width="2.4"/>
 <rect x="320" y="48" width="120" height="22" rx="8" fill="var(--purple-f)" stroke="var(--purple)" stroke-width="2.4"/>
 <path class="ink" d="M342 42 V54 M418 42 V54"/>
 <g fill="var(--muted)"><circle cx="338" cy="86" r="2.4"/><circle cx="360" cy="86" r="2.4"/><circle cx="382" cy="86" r="2.4"/><circle cx="404" cy="86" r="2.4"/><circle cx="426" cy="86" r="2.4"/>
  <circle cx="338" cy="106" r="2.4"/><circle cx="360" cy="106" r="2.4"/><circle cx="404" cy="106" r="2.4"/><circle cx="426" cy="106" r="2.4"/>
  <circle cx="338" cy="126" r="2.4"/><circle cx="360" cy="126" r="2.4"/><circle cx="382" cy="126" r="2.4"/></g>
 <path class="draw s2" d="M370 96 C 392 90, 396 116, 380 117 C 364 118, 362 100, 376 96" fill="none" stroke="var(--salmon)" stroke-width="2.6" stroke-linecap="round"/>
 <circle cx="294" cy="44" r="15" fill="var(--purple)"/><text class="n" x="294" y="51">2</text>
 <text class="cap" x="380" y="176" text-anchor="middle">Book a slot</text>
</g>
<g class="pop" id="c2"><rect x="340" y="185" width="80" height="20" rx="10" fill="var(--purple-f)" stroke="var(--purple)"/><text class="chip" x="380" y="199" style="fill:var(--purple)">₹1,500 fee</text></g>

<!-- 3 · visit the passport office -->
<g id="p3" class="pop" data-part="Visit the office" filter="url(#rough)">
 <rect class="panel" x="520" y="20" width="220" height="180" rx="14"/>
 <path d="M560 82 L620 56 L680 82 Z" fill="var(--orange-f)" stroke="var(--orange)" stroke-width="2.4" stroke-linejoin="round"/>
 <path class="ink" d="M572 86 V128 M592 86 V128 M612 86 V128 M632 86 V128 M652 86 V128 M668 86 V128"/>
 <path class="ink" d="M556 132 H684"/>
 <g transform="translate(690 96)"><path class="thin" d="M-12 6 a12 12 0 0 1 24 0 M-8 6 a8 8 0 0 1 16 0 M-4 6 a4 4 0 0 1 8 0 M-12 12 q12 10 24 0"/></g>
 <circle cx="544" cy="44" r="15" fill="var(--orange)"/><text class="n" x="544" y="51">3</text>
 <text class="cap" x="630" y="176" text-anchor="middle">Visit the office</text>
</g>
<g class="pop" id="c3"><rect x="562" y="185" width="136" height="20" rx="10" fill="var(--orange-f)" stroke="var(--orange)"/><text class="chip" x="630" y="199" style="fill:var(--orange)">docs + fingerprints</text></g>

<!-- 4 · police check -->
<g id="p4" class="pop" data-part="Police check" filter="url(#rough)">
 <rect class="panel" x="145" y="226" width="220" height="166" rx="14"/>
 <path d="M255 250 L292 262 C 292 300, 278 318, 255 330 C 232 318, 218 300, 218 262 Z" fill="var(--green-f)" stroke="var(--green)" stroke-width="2.4" stroke-linejoin="round"/>
 <path class="draw s4" d="M238 290 L251 303 L274 276" fill="none" stroke="var(--green)" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>
 <circle cx="169" cy="250" r="15" fill="var(--green)"/><text class="n" x="169" y="257">4</text>
 <text class="cap" x="255" y="366" text-anchor="middle">Police check</text>
</g>
<g class="pop" id="c4"><rect x="215" y="376" width="80" height="20" rx="10" fill="var(--green-f)" stroke="var(--green)"/><text class="chip" x="255" y="390" style="fill:var(--green)">at your home</text></g>

<!-- 5 · passport arrives -->
<g id="p5" class="pop" data-part="Passport arrives" filter="url(#rough)">
 <rect class="panel" x="395" y="226" width="220" height="166" rx="14"/>
 <rect x="446" y="262" width="118" height="70" rx="6" fill="#fff" stroke="var(--ink)" stroke-width="2.2"/>
 <path class="ink" d="M446 266 L505 302 L564 266"/>
 <rect x="486" y="244" width="40" height="52" rx="5" fill="var(--blue)" stroke="var(--ink)" stroke-width="2"/>
 <circle cx="506" cy="266" r="9" fill="none" stroke="var(--yellow)" stroke-width="2"/>
 <circle cx="419" cy="250" r="15" fill="var(--blue)"/><text class="n" x="419" y="257">5</text>
 <text class="cap" x="505" y="366" text-anchor="middle">Passport arrives</text>
</g>
<g class="pop" id="c5"><rect x="465" y="376" width="80" height="20" rx="10" fill="var(--blue-f)" stroke="var(--blue)"/><text class="chip" x="505" y="390" style="fill:var(--blue)">≈ 2–4 weeks</text></g>

<!-- arrows between panels -->
<path id="a1" class="arrow" d="M240 92 C 252 84, 258 84, 268 92" marker-end="url(#arrow)"/>
<path id="a2" class="arrow" d="M490 92 C 502 84, 508 84, 518 92" marker-end="url(#arrow)"/>
<path id="a3" class="arrow" d="M630 206 C 630 232, 400 214, 368 246" marker-end="url(#arrow)"/>
<path id="a4" class="arrow" d="M365 310 C 377 302, 383 302, 393 310" marker-end="url(#arrow)"/>
</svg>
<script>
 const beat = (i, run) => () => { Kit.pop('#p' + i); Kit.pop('#c' + i, 0.25); if (i > 1) document.getElementById('a' + (i - 1)).style.opacity = 1; run && run(); };
 ['a1','a2','a3','a4'].forEach(id => document.getElementById(id).style.opacity = 0);
 document.querySelectorAll('.pop').forEach(e => e.style.opacity = 0);
 Kit.story([
  {at:0,   step:'1', say:'Fill the form on the Passport Seva site, about 20 minutes', run: beat(1)},
  {at:1.6, step:'2', say:'Book a slot and pay the fee online', show:'.s2', run: beat(2)},
  {at:3.2, step:'3', say:'Visit the office with your documents for fingerprints', run: beat(3)},
  {at:4.8, step:'4', say:'Police check your address at home', show:'.s4', run: beat(4)},
  {at:6.4, step:'5', say:'Your passport arrives by post, usually in a few weeks', run: beat(5)}
 ], 12);
</script>
"""#
}
