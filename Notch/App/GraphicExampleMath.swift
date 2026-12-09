//
//  GraphicExampleMath.swift
//  Reference math explanation: scaled dot-product attention on Arun's toy
//  example ("the cat sleeps", X = [[1,0,1,0],[0,1,1,1],[1,1,0,1]]). The formula
//  is built part by part in colour, the score grid fills in, then turns into
//  softmax weights — numbers computed in the script, never typed by hand.
//

enum GraphicExampleMath {
    static let attention = #"""
<div style="position:absolute;inset:0;padding:4px 22px">
 <div id="eq" style="text-align:center;margin-top:2px"></div>
 <div style="display:flex;gap:30px;align-items:center;justify-content:center;margin-top:8px">
  <div class="reveal s1" style="text-align:center">
   <div class="muted" style="font-size:14px;margin-bottom:6px">the sentence</div>
   <div id="toks"></div>
   <div class="muted" style="font-size:13px;margin-top:8px">each word → a query, a key, a value</div>
  </div>
  <div id="grid"></div>
 </div>
 <div id="note" style="text-align:center;margin-top:10px;font-size:17px;min-height:26px"></div>
</div>
<script>
 const X=[[1,0,1,0],[0,1,1,1],[1,1,0,1]], words=['the','cat','sleeps'];
 const S=Kit.matmul(X,Kit.T(X)), scaled=S.map(r=>r.map(v=>v/Math.sqrt(4))), W=scaled.map(Kit.softmax);
 Kit.tex('#eq','\\htmlClass{reveal s4}{\\mathrm{softmax}}\\left(\\frac{\\htmlClass{reveal s1 c-blue}{Q}\\,\\htmlClass{reveal s2 c-salmon}{K^{\\top}}}{\\htmlClass{reveal s4 c-purple}{\\sqrt{d_k}}}\\right)\\htmlClass{reveal s5 c-green}{V}');
 Kit.tokens('#toks', words);
 const g=Kit.grid('#grid',{rows:words, cols:words, values:S, color:'salmon', digits:0, show:'.s3', size:56}); g.classList.add('s3');
 const w=W[2].map(v=>v.toFixed(2));
 Kit.story([
  {at:0.3, step:'1', say:'Each word asks a question: its query, Q', show:'.s1'},
  {at:2.6, step:'2', say:'and offers a key, K, so others can find it', show:'.s2'},
  {at:4.8, step:'3', say:'Q × Kᵀ scores how well every word matches every other', show:'.s3'},
  {at:7.6, step:'4', say:'Scale by √dₖ, then softmax: each row becomes weights that add to 1', show:'.s4', run:()=>Kit.setGrid(g, W, 2)},
  {at:10.6, step:'5', say:'Blend the values V by those weights', show:'.s5',
   run:()=>{document.getElementById('note').innerHTML=`<span class="hl">“sleeps” listens: ${w[2]} itself · ${w[1]} cat · ${w[0]} the</span>`}}
 ], 16);
</script>
"""#
}
