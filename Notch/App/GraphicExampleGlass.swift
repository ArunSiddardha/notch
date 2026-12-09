//
//  GraphicExampleGlass.swift
//  Reference graphic in the "glass" look (Stripe / Linear product illustration):
//  one frosted card per component in a clean row, a small glyph in each, glowing
//  connectors with a packet travelling along them, ONE real number per hop, the
//  hero step (the one the explanation is about) brighter and larger.
//

enum GraphicExampleGlass {
    static let webpage = #"""
<svg viewBox="0 0 760 330" width="100%" height="100%">
<style>
 .card{fill:url(#gGlass);stroke:url(#gEdge);stroke-width:1.2}
 .glyph{fill:none;stroke:var(--ink);stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round;opacity:.9}
 .wire{fill:none;stroke:var(--line);stroke-width:1.5;stroke-dasharray:3 5}
 .ms{font:600 12px -apple-system,system-ui;fill:var(--green)}
</style>
<!-- connectors (drawn first, under the cards) -->
<path id="w1" class="wire draw s2" d="M150 150 H222"/>
<path id="w2" class="wire draw s3" d="M338 150 H410"/>
<path id="w3" class="wire draw s4" d="M526 150 H598"/>
<!-- 1 browser -->
<g class="reveal s1" data-part="Browser"><rect class="card" x="34" y="96" width="116" height="108" rx="14"/>
 <rect class="glyph" x="64" y="122" width="56" height="40" rx="5"/><path class="glyph" d="M64 132 H120"/><circle cx="71" cy="127" r="1.6" fill="var(--ink)"/>
 <text class="tag" x="92" y="188" text-anchor="middle">Browser</text></g>
<!-- 2 DNS -->
<g class="reveal s2" data-part="DNS"><rect class="card" x="222" y="96" width="116" height="108" rx="14"/>
 <circle class="glyph" cx="280" cy="140" r="20"/><path class="glyph" d="M260 140 H300 M280 120 C 270 130, 270 150, 280 160 M280 120 C 290 130, 290 150, 280 160"/>
 <text class="tag" x="280" y="188" text-anchor="middle">DNS</text>
 <text class="tag-sub" x="280" y="82" text-anchor="middle">name → address</text></g>
<text class="ms reveal s2" x="186" y="140" text-anchor="middle">20 ms</text>
<!-- 3 CDN (hero: brighter, bigger) -->
<g class="reveal s3" data-part="Nearby cache"><rect x="404" y="84" width="128" height="132" rx="16" fill="url(#gCool)" opacity=".25" filter="url(#bloom)"/>
 <rect class="card" x="410" y="90" width="116" height="120" rx="14" style="stroke-width:1.8"/>
 <path class="glyph" d="M440 150 a 16 16 0 0 1 4 -31 a 22 22 0 0 1 42 6 a 13 13 0 0 1 2 25 Z"/>
 <text class="tag" x="468" y="190" text-anchor="middle">Nearby cache</text>
 <text class="tag-sub" x="468" y="72" text-anchor="middle">a copy close to you</text></g>
<text class="ms reveal s3" x="374" y="140" text-anchor="middle">15 ms</text>
<!-- 4 origin server -->
<g class="reveal s4" data-part="Origin server"><rect class="card" x="598" y="96" width="128" height="108" rx="14" opacity=".75"/>
 <rect class="glyph" x="642" y="116" width="40" height="12" rx="3"/><rect class="glyph" x="642" y="132" width="40" height="12" rx="3"/><rect class="glyph" x="642" y="148" width="40" height="12" rx="3"/>
 <text class="tag" x="662" y="188" text-anchor="middle">Origin server</text>
 <text class="tag-sub" x="662" y="82" text-anchor="middle">only on a cache miss</text></g>
<text class="ms reveal s4" x="562" y="140" text-anchor="middle" style="fill:var(--salmon)">150 ms</text>
<!-- payoff -->
<g class="reveal s5">
 <path d="M468 222 C 468 262, 92 262, 92 212" fill="none" stroke="url(#gEdge)" stroke-width="2" marker-end="url(#arrowCool)"/>
 <text class="tag" x="280" y="290" text-anchor="middle" style="fill:var(--green)">Cache hit: page back in about 35 ms</text>
 <text class="tag-sub" x="280" y="308" text-anchor="middle">about 5× faster than the 185 ms trip to the origin</text>
</g>
<circle id="pkt" r="5" fill="#E6F8FF" filter="url(#bloom)" opacity="0"/>
</svg>
<script>
 const pkt=document.getElementById('pkt'), ws=['w1','w2','w3'].map(id=>document.getElementById(id));
 let hops=0;
 Kit.loop(t=>{
  if(!hops){pkt.setAttribute('opacity',0);return;}
  const u=(t*0.9)%hops, w=ws[Math.floor(u)], L=w.getTotalLength(), p=w.getPointAtLength((u%1)*L);
  pkt.setAttribute('cx',p.x);pkt.setAttribute('cy',p.y);pkt.setAttribute('opacity',1);
 });
 Kit.story([
  {at:0,  step:'1',say:'You type a web address',show:'.s1',run:()=>hops=0},
  {at:1.6,step:'2',say:'DNS turns the name into a server address',show:'.s2',run:()=>hops=1},
  {at:3.2,step:'3',say:'A cache near you usually already has the page',show:'.s3',run:()=>hops=2},
  {at:4.8,step:'4',say:'Only on a miss does it travel to the far-away origin',show:'.s4',run:()=>hops=3},
  {at:6.4,step:'5',say:'A cache hit brings the page back about 5× faster',show:'.s5',run:()=>hops=2}
 ],12);
</script>
"""#
}
