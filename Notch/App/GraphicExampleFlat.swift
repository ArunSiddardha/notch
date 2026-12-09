//
//  GraphicExampleFlat.swift
//  Reference graphic in the "flat" look (bold vector, like Kurzgesagt): every object
//  is a base shape + a lighter highlight shape + a darker shadow shape, no outlines,
//  a recognisable silhouette, small particles that carry the story, and labels on
//  thin leader lines that touch the part they name.
//

enum GraphicExampleFlat {
    static let leaf = #"""
<svg viewBox="0 0 760 330" width="100%" height="100%">
<style>.p{transition:opacity .4s}</style>
<!-- ground -->
<path d="M0 282 Q 380 262 760 282 V330 H0 Z" fill="#14113A"/>
<path d="M0 282 Q 380 262 760 282" fill="none" stroke="#3B3A78" stroke-width="3"/>
<!-- sun: base + highlight + rays -->
<g class="reveal s1">
 <path d="M150 70 L330 150 L300 190 Z" fill="var(--yellow)" opacity=".10"/>
 <path d="M150 70 L380 120 L350 165 Z" fill="var(--yellow)" opacity=".08"/>
 <g id="rays" stroke="var(--yellow)" stroke-width="5" stroke-linecap="round" opacity=".7">
  <path d="M110 18 V6 M110 134 V122 M58 70 H46 M174 70 H162 M73 33 L65 25 M147 107 L155 115 M147 33 L155 25 M73 107 L65 115"/>
 </g>
 <circle cx="110" cy="70" r="40" fill="var(--yellow)"/>
 <circle cx="98" cy="58" r="22" fill="#FFF3A8" opacity=".7"/>
 <path d="M110 110 a40 40 0 0 0 40 -40 a40 40 0 0 1 -40 28 Z" fill="#000" opacity=".12"/>
</g>
<!-- roots -->
<g class="reveal s2" data-part="Roots" stroke="#6B5FA8" stroke-width="4" stroke-linecap="round" fill="none">
 <path d="M380 282 C 380 300, 360 312, 340 322 M380 282 C 384 304, 404 312, 424 324 M380 290 C 378 306, 382 316, 380 328"/>
</g>
<!-- stem -->
<path id="stem" data-part="Stem" d="M380 300 C 378 250, 384 210, 380 170" fill="none" stroke="#2BB37C" stroke-width="12" stroke-linecap="round"/>
<path d="M383 296 C 382 250, 387 212, 384 176" fill="none" stroke="#7CF0BE" stroke-width="3" stroke-linecap="round" opacity=".5"/>
<!-- small leaf -->
<path d="M380 236 C 340 206, 290 210, 262 226 C 300 252, 346 256, 380 236 Z" fill="var(--green)"/>
<path d="M380 236 C 346 256, 300 252, 262 226 C 300 240, 346 244, 380 236 Z" fill="#000" opacity=".18"/>
<!-- big leaf: base, shadow half, highlight, midrib -->
<path id="leaf" data-part="Leaf" d="M382 186 C 430 112, 540 92, 616 112 C 566 172, 474 214, 382 186 Z" fill="var(--green)"/>
<path d="M382 186 C 474 214, 566 172, 616 112 C 556 160, 470 196, 382 186 Z" fill="#000" opacity=".2"/>
<path d="M410 160 C 450 124, 520 110, 570 114 C 520 124, 460 140, 410 160 Z" fill="#9BF5CF" opacity=".55"/>
<path d="M382 186 C 470 160, 540 136, 616 112" fill="none" stroke="#1E8F60" stroke-width="3" stroke-linecap="round"/>
<g id="parts"></g>
<!-- labels on leader lines -->
<g class="reveal s1"><text class="label" x="110" y="160" text-anchor="middle">Sunlight = energy</text></g>
<g class="reveal s2"><path class="lead" d="M378 272 L306 300"/><circle class="leaddot" cx="378" cy="272" r="3"/><text class="label" x="298" y="306" text-anchor="end">Water up from the roots</text></g>
<g class="reveal s3"><text class="label" x="722" y="212" text-anchor="end">CO₂ from the air</text></g>
<g class="reveal s4"><path class="lead" d="M500 150 L556 238"/><circle class="leaddot" cx="500" cy="150" r="3"/><text class="label" x="562" y="246">Sugar = the plant's food</text></g>
<g class="reveal s5"><text class="label" x="470" y="40" text-anchor="middle" style="fill:#BFEFFF">Oxygen out</text></g>
</svg>
<script>
 const stem=document.getElementById('stem'),SL=stem.getTotalLength(),G=document.getElementById('parts'),rays=document.getElementById('rays');
 const mk=(r,fill,txt)=>{const g=document.createElementNS(Kit.NS,'g');g.classList.add('p');g.style.opacity=0;
   const c=document.createElementNS(Kit.NS,'circle');c.setAttribute('r',r);c.setAttribute('fill',fill);g.appendChild(c);
   if(txt){const t=document.createElementNS(Kit.NS,'text');t.textContent=txt;t.setAttribute('text-anchor','middle');t.setAttribute('y','4');t.setAttribute('font-size','11');t.style.fill='#17143F';g.appendChild(t);}
   G.appendChild(g);return g;};
 const water=[...Array(5)].map(()=>mk(5,'var(--blue)'));
 const co2=[...Array(3)].map(()=>mk(13,'#C9C6F0','CO₂'));
 const sugar=[...Array(4)].map(()=>mk(6,'var(--yellow)'));
 const o2=[...Array(3)].map(()=>mk(12,'#BFEFFF','O₂'));
 const at=(g,x,y)=>g.setAttribute('transform',`translate(${x},${y})`);
 let beat=0;
 Kit.loop(t=>{
  rays.setAttribute('transform',`rotate(${t*12} 110 70)`);
  water.forEach((g,i)=>{const u=(t*0.35+i/5)%1,p=stem.getPointAtLength((1-u)*SL);at(g,p.x,p.y);g.style.opacity=beat>=2?1:0;});
  co2.forEach((g,i)=>{const u=(t*0.25+i/3)%1;at(g,700-u*190,180-u*40+6*Math.sin(t*2+i));g.style.opacity=beat>=3?(u<.85?1:0):0;});
  sugar.forEach((g,i)=>{const u=(t*0.3+i/4)%1;at(g,560-u*170,132+u*52);g.style.opacity=beat>=4?1:0;});
  o2.forEach((g,i)=>{const u=(t*0.22+i/3)%1;at(g,450+i*40,140-u*90);g.style.opacity=beat>=5?(1-u):0;});
 });
 Kit.story([
  {at:0,  step:'1',say:'Sunlight lands on the leaf',show:'.s1',run:()=>beat=1},
  {at:1.6,step:'2',say:'Roots pull water up the stem',show:'.s2',run:()=>beat=2},
  {at:3.2,step:'3',say:'The leaf breathes in carbon dioxide',show:'.s3',run:()=>beat=3},
  {at:4.8,step:'4',say:'Light joins them into sugar: food',show:'.s4',run:()=>beat=4},
  {at:6.4,step:'5',say:'Leftover oxygen goes out for us to breathe',show:'.s5',run:()=>beat=5}
 ],12);
</script>
"""#
}
