//
//  GraphicExample3D.swift
//  Reference 3D scene (Kit3D v2 on three.js): a turbofan built from real parts in real materials
//  (steel fan and compressor blades, a hot combustor, a nozzle turned on a lathe), whose casing slices
//  open to show the inside, with chip labels on leader lines and 3D arrows for the air, revealed beat by
//  beat with the voice; the camera turns to the side view, then leans in on the part being explained.
//

enum GraphicExample3D {
    static let jet = #"""
<script>
 const s = Kit3D.scene({view:'3/4'});
 // casing: a turned shell (profile [radius, position along the engine]), sliced open on its near side
 const casing = s.lathe({profile:[[1.32,-3.1],[1.38,-2.6],[1.3,-1.2],[1.05,0.2],[1.0,1.6],[0.82,2.9],[0.8,3.05]],
                         axis:'x', mat:'aluminium', name:'Casing'});
 // inside, front to back
 const fan  = s.blades({count:22, r:1.22, inner:0.32, twist:0.6, chord:0.34, at:[-2.6,0,0], axis:'x', hidden:true, name:'Fan'});
 const cone = s.lathe({profile:[[0,-0.55],[0.18,-0.4],[0.3,-0.12],[0.33,0.05]], axis:'x', at:[-2.85,0,0], mat:'darksteel', hidden:true});
 const comp = [0,1,2,3,4].map(i => s.blades({count:30, r:0.98-i*0.07, inner:0.36, twist:0.4, chord:0.16, at:[-1.75+i*0.34,0,0], axis:'x', hidden:true, name:'Compressor'}));
 const burner = s.lathe({profile:[[0.5,-0.6],[0.62,-0.45],[0.64,0.4],[0.5,0.6]], axis:'x', at:[0.75,0,0], mat:'hot', hidden:true, name:'Combustor'});
 const turb = [0,1].map(i => s.blades({count:26, r:0.86, inner:0.34, twist:-0.6, chord:0.18, at:[1.75+i*0.32,0,0], axis:'x', mat:'darksteel', hidden:true, name:'Turbine'}));
 const shaft = s.cylinder({r:0.09, h:4.8, axis:'x', at:[-0.2,0,0], mat:'chrome', hidden:true});
 const nozzle = s.lathe({profile:[[0.72,-0.4],[0.6,0.2],[0.42,0.6]], axis:'x', at:[2.75,0,0], mat:'darksteel', hidden:true, name:'Nozzle'});
 s.cut(casing, {axis:'z', keep:'neg', instant:true});
 // air: cold in (blue), hot out (orange)
 const airIn  = s.arrow({from:[-4.6,0.55,0.2], via:[[-3.4,0.5,0.2]], to:[-2.9,0.45,0.2], r:0.09, color:'blue', hidden:true});
 const airMid = s.arrow({from:[-2.3,0.5,0.25], via:[[-0.8,0.42,0.25]], to:[0.2,0.32,0.25], r:0.07, color:'blue', hidden:true});
 const hotOut = s.arrow({from:[2.3,0.15,0.2], via:[[3.6,0.15,0.2]], to:[4.9,0.15,0.2], r:0.11, color:'orange', hidden:true});
 s.spin(fan, 3, 'y'); comp.forEach(c => s.spin(c, 5, 'y')); turb.forEach(t => s.spin(t, 5, 'y'));
 const lf = s.label(fan, 'Fan', {side:'top', hidden:true, color:'blue'});
 const lc = s.label(comp[2], 'Compressor', {side:'bottom', hidden:true, color:'purple'});
 const lb = s.label(burner, 'Burns fuel', {side:'top', hidden:true, color:'orange'});
 const lt = s.label(turb[0], 'Turbine', {side:'bottom', hidden:true, color:'salmon'});
 Kit.story([
  {at:0.2, step:'1', say:'The big fan at the front pulls air in', run:()=>{ s.show(fan, cone, shaft, airIn); lf.show(); }},
  {at:1.8, step:'2', say:'Rows of smaller blades squeeze that air tight', run:()=>{ s.view('side', {dur:1.2}); s.show(comp, airMid); lc.show(); }},
  {at:3.4, step:'3', say:'Fuel burns in the squeezed air, so it gets hot and expands', run:()=>{ s.focus(burner, {zoom:1.5}); s.show(burner); lb.show(); }},
  {at:5.0, step:'4', say:'The hot gas spins the turbine, then blasts out the back: that push is thrust', run:()=>{ s.view('3/4', {dur:1.3}); s.show(turb, nozzle, hotOut); lt.show(); }}
 ], 14);
</script>
"""#

    /// Reference for DEVICES and electronics: a Raspberry Pi 5 built from the component kit (board, chips with
    /// markings, ports, header, SMD parts) in its real layout, revealed by area with camera moves.
    static let pi = #"""
<script>
// Parts: board 85x56 mm (pcb, 4 holes), BCM2712 SoC (metal lid), RAM chip, RP1 I/O chip, PMIC, Wi-Fi can,
// 40-pin GPIO header, 2x USB 3 (blue) + 2x USB 2 stacks, Ethernet jack, USB-C power, 2x micro-HDMI,
// 2x camera/display FFC, fan header, microSD slot, power button, tiny SMD parts
const s = Kit3D.scene({view:'3/4'});
const pcb = s.board({w:8.5, d:5.6, holes:[[-3.9,-2.45],[1.9,-2.45],[-3.9,2.45],[1.9,2.45]], name:'Board'});
const soc = s.chip({w:1.6, d:1.6, h:0.2, lid:true, label:'BCM2712\n2.4 GHz', at:[-1.25,0.07,-0.15], name:'CPU (BCM2712)', hidden:true});
const ram = s.chip({w:1.4, d:1.0, h:0.12, label:'LPDDR4X\n8 GB', at:[0.55,0.07,-0.25], name:'RAM', hidden:true});
const rp1 = s.chip({w:1.0, d:1.0, h:0.1, label:'RP1', at:[1.85,0.07,0.6], name:'RP1 I/O chip', hidden:true});
const pmic = s.chip({w:0.6, d:0.6, h:0.08, label:'PMIC', at:[-2.6,0.07,1.3], hidden:true});
const wifi = s.chip({w:1.1, d:0.9, h:0.18, lid:true, label:'', at:[-3.3,0.07,-0.6], name:'Wi-Fi + Bluetooth', hidden:true});
const gpio = s.header({pins:40, rows:2, at:[-0.85,0.07,-2.45], name:'40-pin GPIO', hidden:true});
const usb3 = s.port({type:'usb3', at:[3.4,0.07,-0.95], name:'USB 3 ports', hidden:true});
const usb2 = s.port({type:'usb-a2', at:[3.4,0.07,0.75], name:'USB 2 ports', hidden:true});
const eth  = s.port({type:'ethernet', at:[3.5,0.07,-2.35], rot:[0,0,0], scale:[1,1,0.9], name:'Gigabit Ethernet', hidden:true});
const pwr  = s.port({type:'usb-c', at:[-3.5,0.07,2.55], rot:[0,-Math.PI/2,0], name:'USB-C power', hidden:true});
const hd0  = s.port({type:'micro-hdmi', at:[-2.0,0.07,2.6], rot:[0,-Math.PI/2,0], name:'Micro-HDMI', hidden:true});
const hd1  = s.port({type:'micro-hdmi', at:[-0.65,0.07,2.6], rot:[0,-Math.PI/2,0], hidden:true});
const cam0 = s.port({type:'ffc', at:[0.6,0.07,2.1], rot:[0,Math.PI/2,0], name:'Camera / display', hidden:true});
const cam1 = s.port({type:'ffc', at:[1.6,0.07,2.1], rot:[0,Math.PI/2,0], hidden:true});
const smd  = s.smd({area:[-2.8,-1.8,2.6,1.6], count:90, at:[0,0.07,0]});
const Lc = s.label(soc, 'CPU: 4 cores, 2.4 GHz', {color:'blue', hidden:true});
const Lr = s.label(ram, 'RAM', {color:'purple', hidden:true});
const Lg = s.label(gpio, '40-pin GPIO', {color:'yellow', hidden:true});
const Lu = s.label(usb3, 'USB 3 (blue)', {color:'blue', hidden:true});
const Le = s.label(eth, 'Ethernet', {color:'green', hidden:true});
const Lp = s.label(pwr, 'USB-C power', {color:'salmon', hidden:true});
Kit.story([
 {at:0.2, step:'1', say:'The brain is this Broadcom chip: four cores at 2.4 gigahertz', run:()=>{ s.show(soc, ram, pmic, wifi); Lc.show(); Lr.show(); }},
 {at:1.8, step:'2', say:'Along the top edge, 40 pins for wiring up your own electronics', run:()=>{ s.show(gpio); Lg.show(); }},
 {at:3.4, step:'3', say:'On the right, two blue USB 3 ports, two USB 2, and gigabit Ethernet', run:()=>{ s.view('front', {dur:1.2}); s.show(usb3, usb2, eth, rp1); Lu.show(); Le.show(); }},
 {at:5.2, step:'4', say:'Power comes in by USB-C, next to two micro-HDMI ports for two 4K screens', run:()=>{ s.view('3/4', {dur:1.2}); s.show(pwr, hd0, hd1, cam0, cam1); Lp.show(); }}
], 14);
</script>
"""#

    /// Reference for STRUCTURES (general toolkit: towers, cables with hangers, deck, ground).
    static let suspension = #"""
<script>
const s = Kit3D.scene({view:'3/4'});
s.ground({kind:'water', w:14, d:5});
const deck = s.box({w:10, h:0.14, d:1.1, at:[0,0.9,0], mat:'concrete', name:'Deck'});
s.ground({kind:'road', w:10, d:0.9, at:[0,0.975,0]});
const towers = s.box({w:0.25, h:3.4, d:0.25, at:[-2.6,1.7,0.5], mat:'paint:red', copies:{count:2, step:[5.2,0,0]}, mirror:'z', name:'Towers'});
s.box({w:0.25, h:0.2, d:1.25, at:[-2.6,3.1,0], mat:'paint:red', copies:{count:2, step:[5.2,0,0]}});
// main span between the saddles, side spans down to the anchorages
const main = s.cable({from:[-2.6,3.4,0.5], to:[2.6,3.4,0.5], sag:2.2, r:0.04, drops:{count:15, toY:0.97}, mirror:'z', name:'Main cables'});
s.cable({from:[-5,1.0,0.5], to:[-2.6,3.4,0.5], sag:0.3, r:0.04, drops:{count:5, toY:0.97}, mirror:'z'});
s.cable({from:[2.6,3.4,0.5], to:[5,1.0,0.5], sag:0.3, r:0.04, drops:{count:5, toY:0.97}, mirror:'z'});
s.box({w:0.6, h:0.6, d:1.4, at:[-5,0.75,0], mat:'stone', copies:{count:2, step:[10,0,0]}, name:'Anchorages'});
s.label(towers,'Towers',{side:'top'}); s.label(main,'Main cables + hangers'); s.label(deck,'Deck',{side:'bottom'});
</script>
"""#
    /// Reference for objects built from FROM/TO parts, arrays and wheels.
    static let bicycle = #"""
<script>
const s = Kit3D.scene({view:'side'});
const wheels = s.wheel({r:0.7, style:'bike', at:[-1.05,0.7,0], copies:{count:2, step:[2.1,0,0]}, name:'Wheels'});
const F = {r:0.045, mat:'paint:red'};
const bb=[0,0.55,0], seat=[-0.35,1.55,0], head=[0.75,1.5,0], rear=[-1.05,0.7,0], front=[1.05,0.7,0];
s.cylinder({...F, from:seat, to:bb, name:'Frame'}); s.cylinder({...F, from:head, to:bb}); s.cylinder({...F, from:seat, to:head});
s.cylinder({...F, r:0.03, from:bb, to:rear, mirror:'z'}); s.cylinder({...F, r:0.03, from:seat, to:rear});
s.cylinder({r:0.035, mat:'chrome', from:[0.82,1.75,0], to:front, name:'Fork'});
s.cylinder({r:0.025, mat:'chrome', from:[0.65,1.85,-0.35], to:[0.65,1.85,0.35], name:'Handlebar'});
s.capsule({r:0.07, h:0.4, axis:'x', at:[-0.42,1.66,0], mat:'leather', name:'Saddle'});
s.cylinder({r:0.22, h:0.04, axis:'z', at:bb, mat:'darksteel', bevel:0.01, name:'Chainring'});
s.spin(wheels, 2, 'z');
s.label(wheels, 'Wheels'); s.label(s.world.children.find(c=>c.userData.part==='Saddle'),'Saddle',{side:'top'});
</script>
"""#
    /// Reference for ANATOMY with real structure (eye, ear, tooth, joints): every part in its true place and
    /// proportion, the outer wall cut open to show the inside, light/flow as arrows through the real path.
    static let eye = #"""
<script>
 const s = Kit3D.scene({view:'3/4'});
 // the eyeball faces +x: a white wall (sclera) lined with the retina, both cut open on the near side to show the inside
 const sclera = s.sphere({r:1.2, mat:'ceramic', color:'#F3EEE6', name:'Sclera'});
 const retina = s.sphere({r:1.14, mat:'flesh', color:'#E07A6A', name:'Retina'});
 s.cut(sclera, {axis:'z', keep:'neg', instant:true}); s.cut(retina, {axis:'z', keep:'neg', instant:true});
 // the front: clear dome (cornea), coloured ring with a hole (iris + pupil), then the lens behind it
 const cornea = s.lathe({profile:[[0.62,0],[0.56,0.16],[0.38,0.3],[0,0.36]], axis:'x', at:[0.98,0,0], mat:'glass', name:'Cornea'});
 const iris = s.lathe({profile:[[0.2,0],[0.6,0],[0.6,0.03],[0.2,0.03]], axis:'x', at:[0.98,0,0], color:'#3F7FB8', name:'Iris'});
 const lens = s.lathe({profile:[[0,-0.2],[0.3,-0.1],[0.34,0],[0.3,0.1],[0,0.2]], axis:'x', at:[0.76,0,0], mat:'ice', name:'Lens', hidden:true});
 const nerve = s.cylinder({r:0.2, from:[-1.12,-0.05,0], to:[-2.3,-0.25,0], color:'#E8C547', name:'Optic nerve', hidden:true});
 // light from the world bends in the cornea and lens and lands, focused, on the retina at the back
 const rayA = s.arrow({from:[3.6,0.55,-0.05], via:[[1.45,0.16,-0.05],[0.76,0.1,-0.05]], to:[-1.08,-0.14,-0.05], r:0.04, color:'yellow', hidden:true});
 const rayB = s.arrow({from:[3.6,-0.55,-0.05], via:[[1.45,-0.16,-0.05],[0.76,-0.1,-0.05]], to:[-1.08,0.14,-0.05], r:0.04, color:'yellow', hidden:true});
 const Lc = s.label(cornea, 'Cornea: bends light first', {side:'top', color:'blue', hidden:true});
 const Li = s.label(iris, 'Iris: sizes the pupil', {side:'bottom', color:'purple', hidden:true});
 const Ll = s.label(lens, 'Lens: fine focus', {side:'top', color:'green', hidden:true});
 const Lr = s.label(retina, 'Retina: light to signals', {side:'left', color:'salmon', hidden:true});
 const Ln = s.label(nerve, 'Optic nerve: to the brain', {side:'bottom', color:'yellow', hidden:true});
 Kit.story([
  {at:0.2, step:'1', say:'Light enters through the clear cornea, which does most of the bending', run:()=>{ s.show(rayA, rayB); Lc.show(); }},
  {at:1.8, step:'2', say:'The iris opens or closes the pupil to let in just enough light', run:()=>{ Li.show(); }},
  {at:3.4, step:'3', say:'The lens changes shape to focus near or far', run:()=>{ s.focus(lens, {zoom:1.4}); s.show(lens); Ll.show(); }},
  {at:5.0, step:'4', say:'A sharp, upside-down image lands on the retina, and the optic nerve carries it to the brain', run:()=>{ s.view('3/4', {dur:1.2}); s.show(nerve); Lr.show(); Ln.show(); }}
 ], 14);
</script>
"""#
}
