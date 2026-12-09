//
//  GraphicExampleCutaway.swift
//  Reference graphic in the "cutaway" look (dark technical illustration, like
//  Animagraffs / Real Engineering): a real silhouette in side view, part of the
//  casing cut away, metal gradients, glowing hot parts, crisp uppercase labels on
//  thin leader lines, things that move only where the motion explains.
//

enum GraphicExampleCutaway {
    static let rocket = #"""
<svg viewBox="0 0 760 330" width="100%" height="100%">
<style>
 .shock{fill:#FFF4CF;opacity:.0}
 .pipe{fill:none;stroke-width:5;stroke-linecap:round}
</style>
<!-- exhaust plume (behind everything) -->
<g id="plume" class="reveal s4">
 <path d="M132 128 Q 70 140 6 165 Q 70 190 132 202 Z" fill="url(#gPlume)" filter="url(#bloom)"/>
 <path d="M132 146 Q 90 155 40 165 Q 90 175 132 184 Z" fill="#FFF1C2" opacity=".85"/>
 <path class="shock" d="M112 165 l10 -9 l10 9 l-10 9 Z"/><path class="shock" d="M84 165 l9 -8 l9 8 l-9 8 Z"/><path class="shock" d="M58 165 l8 -7 l8 7 l-8 7 Z"/>
</g>
<g id="rocket">
 <!-- fins -->
 <path d="M214 127 L262 127 L238 96 L206 96 Z M214 203 L262 203 L238 234 L206 234 Z" fill="url(#gMetalDark)"/>
 <!-- inside wall (seen through the cut) -->
 <rect x="210" y="125" width="382" height="80" rx="6" fill="#0B0F15"/>
 <!-- tanks: fuel (aft) and liquid oxygen (forward) -->
 <g class="reveal s1">
  <rect data-part="Fuel tank" x="300" y="133" width="134" height="64" rx="28" fill="url(#gFuel)"/>
  <rect data-part="Liquid oxygen tank" x="446" y="133" width="134" height="64" rx="28" fill="url(#gLox)"/>
  <path d="M312 142 H422 M458 142 H568" stroke="#fff" stroke-opacity=".35" stroke-width="2" stroke-linecap="round"/>
 </g>
 <!-- feed lines + pump -->
 <path id="fuelLine" class="draw s2 pipe" d="M300 165 L278 165" stroke="#E0A24A"/>
 <path id="loxLine" class="draw s2 pipe" d="M452 192 C 440 202, 330 203, 280 177" stroke="#5CB8E8"/>
 <g class="reveal s2" data-part="Turbopump"><circle cx="262" cy="165" r="17" fill="url(#gMetal)"/><g id="imp"><path d="M262 152 V178 M249 165 H275 M253 156 L271 174 M271 156 L253 174" stroke="#2B323D" stroke-width="2.4" stroke-linecap="round"/></g></g>
 <g id="dots"></g>
 <!-- casing: the part that is not cut away -->
 <path d="M210 165 V199 a6 6 0 0 0 6 6 H586 a6 6 0 0 0 6 -6 V165 H580 V200 H246 V165 Z" fill="url(#gMetal)" opacity=".95"/>
 <path d="M210 165 V131 a6 6 0 0 1 6 -6 H238 L246 133 V165 Z" fill="url(#gMetal)"/>
 <path d="M246 133 L238 125 M580 133 L592 125" stroke="#E8EDF3" stroke-width="1.2" opacity=".6"/>
 <!-- nose -->
 <path d="M592 125 C 640 128, 682 150, 706 165 C 682 180, 640 202, 592 205 Z" fill="url(#gMetal)"/>
 <!-- chamber + bell nozzle -->
 <circle id="heat" class="reveal s3" cx="228" cy="165" r="30" fill="url(#gHot)" filter="url(#bloom)"/>
 <rect data-part="Combustion chamber" x="212" y="148" width="34" height="34" rx="9" fill="url(#gMetalDark)"/>
 <path data-part="Nozzle" d="M212 157 C 190 157, 168 140, 132 120 L 132 210 C 168 190, 190 173, 212 173 Z" fill="url(#gMetalDark)"/>
 <path d="M132 120 L 132 210" stroke="#C9D1DC" stroke-width="2"/>
</g>
<!-- labels -->
<g class="reveal s1">
 <text class="tag" x="367" y="58" text-anchor="middle">Fuel</text><text class="tag-sub" x="367" y="74" text-anchor="middle">kerosene</text>
 <path class="lead" d="M367 80 V150"/><circle class="leaddot" cx="367" cy="150" r="3"/>
 <text class="tag" x="513" y="58" text-anchor="middle">Liquid oxygen</text><text class="tag-sub" x="513" y="74" text-anchor="middle">−183 °C</text>
 <path class="lead" d="M513 80 V150"/><circle class="leaddot" cx="513" cy="150" r="3"/>
</g>
<g class="reveal s2"><text class="tag" x="262" y="272" text-anchor="middle">Turbopump</text><path class="lead" d="M262 260 V184"/><circle class="leaddot" cx="262" cy="184" r="3"/></g>
<g class="reveal s3"><text class="tag" x="236" y="58" text-anchor="end">Combustion</text><text class="tag-sub" x="236" y="74" text-anchor="end">over 3,000 °C</text>
 <path class="lead" d="M228 80 V150"/><circle class="leaddot" cx="228" cy="150" r="3"/></g>
<g class="reveal s4"><text class="tag" x="150" y="272" text-anchor="middle">Nozzle</text><path class="lead" d="M150 260 V206"/><circle class="leaddot" cx="150" cy="206" r="3"/></g>
<!-- payoff: action / reaction -->
<g class="reveal s5">
 <path d="M120 304 H24" stroke="var(--orange)" stroke-width="3" stroke-linecap="round" marker-end="url(#arrowHot)"/>
 <text class="tag" x="128" y="308" style="fill:var(--orange)">gas goes back</text>
 <path d="M600 304 H716" stroke="var(--blue)" stroke-width="3" stroke-linecap="round" marker-end="url(#arrowCool)"/>
 <text class="tag" x="592" y="308" text-anchor="end" style="fill:var(--blue)">rocket goes forward</text>
</g>
</svg>
<script>
 const imp=document.getElementById('imp'), rocket=document.getElementById('rocket'), heat=document.getElementById('heat');
 const lines=[['fuelLine','#FFC46B',3],['loxLine','#8FDBFF',6]].map(([id,c,n])=>{const p=document.getElementById(id);
   const ds=[...Array(n)].map(()=>{const d=document.createElementNS(Kit.NS,'circle');d.setAttribute('r','2.6');d.setAttribute('fill',c);d.style.opacity=0;document.getElementById('dots').appendChild(d);return d;});return {p,ds,L:p.getTotalLength()};});
 const shocks=[...document.querySelectorAll('.shock')];
 let feeding=false, firing=false, moving=false;
 Kit.loop(t=>{
  if(feeding) imp.setAttribute('transform',`rotate(${(t*540)%360} 262 165)`);
  lines.forEach(l=>l.ds.forEach((d,i)=>{const pt=l.p.getPointAtLength(((t*0.9+i/l.ds.length)%1)*l.L);d.setAttribute('cx',pt.x);d.setAttribute('cy',pt.y);d.style.opacity=feeding?1:0;}));
  heat.style.opacity=firing?(0.85+0.15*Math.sin(t*23)):0;
  shocks.forEach((s,i)=>s.style.opacity=firing?(0.55+0.35*Math.sin(t*30+i)):0);
  rocket.setAttribute('transform',moving?`translate(${2.5*Math.sin(t*2)},0)`:'');
 });
 Kit.story([
  {at:0,  step:'1',say:'Two tanks: fuel, and oxygen to burn it (space has no air)',show:'.s1',run:()=>{feeding=firing=moving=false}},
  {at:1.6,step:'2',say:'A turbopump forces both into the engine',show:'.s2',run:()=>{feeding=true}},
  {at:3.2,step:'3',say:'They burn at over 3,000 °C',show:'.s3',run:()=>{firing=true}},
  {at:4.8,step:'4',say:'The bell nozzle shoots the gas out very fast',show:'.s4'},
  {at:6.4,step:'5',say:'Gas goes back, so the rocket goes forward',show:'.s5',run:()=>{moving=true}}
 ],12);
</script>
"""#
}
