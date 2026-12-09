//
//  GraphicExample.swift
//  A hand-made reference graphic in Notch's paper style. It shows Claude
//  what "good" looks like: a claim as the title, few calm elements, pastel
//  shapes with darker outlines of the same hue, hand-drawn wobble, ink
//  arrows, handwritten labels beside things (never on top), drawn piece by
//  piece in time with the explanation, and a one-line takeaway.
//

enum GraphicExample {
    static let solar = #"""
<svg viewBox="0 0 720 320" width="100%" height="100%">
<style>
 .ray{stroke:var(--yellow);stroke-width:3;stroke-linecap:round;stroke-dasharray:7 9;animation:flow .9s linear infinite}
 @keyframes flow{to{stroke-dashoffset:-16}}
</style>
<g class="reveal s1" filter="url(#rough)" data-part="Sunlight">
 <circle cx="100" cy="86" r="38" fill="var(--yellow-f)" stroke="var(--yellow)" stroke-width="3"/>
</g>
<text class="label reveal s1" x="100" y="150" text-anchor="middle">Sunlight</text>
<g class="reveal s1"><path class="ray" d="M140 100 L230 150"/><path class="ray" d="M132 118 L214 176"/></g>
<g class="reveal s1" filter="url(#rough)" data-part="Solar panel">
 <path d="M220 140 L380 140 L356 226 L196 226 Z" fill="var(--blue-f)" stroke="var(--blue)" stroke-width="3" stroke-linejoin="round"/>
 <path d="M273 140 L250 226 M327 140 L304 226 M208 183 L368 183" stroke="var(--blue)" stroke-width="1.6"/>
</g>
<text class="label reveal s1" x="288" y="256" text-anchor="middle">Solar panel</text>
<path id="wire" class="draw s2" d="M362 190 C 410 190, 420 236, 462 236 L 512 236" fill="none" stroke="var(--ink)" stroke-width="2.4" stroke-linecap="round"/>
<g id="electrons"></g>
<text class="label reveal s2" x="440" y="270" text-anchor="middle" fill="var(--green)">DC current</text>
<g class="reveal s3" filter="url(#rough)" data-part="Inverter">
 <rect x="512" y="214" width="66" height="46" rx="8" fill="var(--grey-f)" stroke="var(--grey)" stroke-width="3"/>
 <path d="M526 238 q 9 -13 18 0 t 18 0" fill="none" stroke="var(--ink)" stroke-width="2"/>
</g>
<text class="label reveal s3" x="545" y="290" text-anchor="middle">Inverter</text>
<path class="draw s4" d="M578 236 L 612 236 C 630 236, 640 200, 640 176" fill="none" stroke="var(--ink)" stroke-width="2.4" stroke-linecap="round" marker-end="url(#arrow)"/>
<g class="reveal s4" filter="url(#rough)" data-part="Your home">
 <path d="M604 168 L644 132 L684 168 L684 204 L604 204 Z" fill="var(--salmon-f)" stroke="var(--salmon)" stroke-width="3" stroke-linejoin="round"/>
 <rect x="634" y="180" width="18" height="24" fill="var(--yellow-f)" stroke="var(--salmon)" stroke-width="2"/>
</g>
<text class="label reveal s4" x="644" y="118" text-anchor="middle">Your home (AC)</text>
</svg>
<script>
 const wire=document.getElementById('wire'),L=wire.getTotalLength(),g=document.getElementById('electrons');
 const dots=[...Array(6)].map(()=>{const c=document.createElementNS(Kit.NS,'circle');c.setAttribute('r','4.5');c.setAttribute('fill','var(--green)');c.style.opacity=0;g.appendChild(c);return c;});
 let flowing=false;
 Kit.loop(t=>dots.forEach((c,i)=>{const p=wire.getPointAtLength(((t*0.25+i/dots.length)%1)*L);c.setAttribute('cx',p.x);c.setAttribute('cy',p.y);c.style.opacity=flowing?1:0;}));
 Kit.story([
  {at:0,  step:'1',say:'Sunlight hits the solar panel',show:'.s1',run:()=>{flowing=false}},
  {at:1.4,step:'2',say:'It knocks electrons loose: a DC current',show:'.s2',run:()=>{flowing=true}},
  {at:2.8,step:'3',say:'The inverter turns DC into AC',show:'.s3'},
  {at:4.2,step:'4',say:'Your lights run on sunshine',show:'.s4'}
 ],9);
</script>
"""#
}
