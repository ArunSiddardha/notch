"""Draws the MacBook frame layers for laptopify (3840x2160 canvas)."""
from PIL import Image, ImageDraw, ImageFilter
import numpy as np
D='/Users/arun/projects/notch-agent/demo/edit/laptop/'
W,H=3840,2160
S=0.82                       # recording (3024x1964) -> screen
SW,SH=round(3024*S),round(1964*S)
SX=(W-SW)//2; SY=230
BZ=30; CHIN=44
LX0,LY0,LX1,LY1=SX-BZ,SY-BZ,SX+SW+BZ,SY+SH+CHIN
# background: deep navy radial glow
y,x=np.mgrid[0:H,0:W]
d=np.sqrt(((x-W/2)/W)**2+((y-H*0.45)/H)**2)
g=np.clip(1-d*1.6,0,1)
bg=np.stack([10+22*g,12+26*g,20+48*g],-1).astype(np.uint8)
Image.fromarray(bg).save(D+'bg.png')
# lid + base, with transparent screen hole
f=Image.new('RGBA',(W,H),(0,0,0,0)); dr=ImageDraw.Draw(f)
# soft shadow under the laptop
sh=Image.new('L',(W,H),0); ImageDraw.Draw(sh).ellipse([LX0-120,LY1+30,LX1+120,LY1+150],fill=150)
sh=sh.filter(ImageFilter.GaussianBlur(40))
f.paste(Image.new('RGBA',(W,H),(0,0,0,255)),(0,0),sh)
dr.rounded_rectangle([LX0-3,LY0-3,LX1+3,LY1+3],radius=58,fill=(70,72,78,255))       # aluminium rim
dr.rounded_rectangle([LX0,LY0,LX1,LY1],radius=55,fill=(8,8,10,255))                 # black bezel
# base: thin aluminium deck, wider than the lid, with the thumb scoop
BX0,BX1=LX0-150,LX1+150; BY0,BY1=LY1+2,LY1+46
base=Image.new('RGBA',(W,H),(0,0,0,0)); bd=ImageDraw.Draw(base)
bd.rounded_rectangle([BX0,BY0,BX1,BY1],radius=22,fill=(178,180,186,255))
arr=np.array(base).astype(float)
grad=np.linspace(1.15,0.55,BY1-BY0+1)[:,None]
arr[BY0:BY1+1,:,:3]*=grad[...,None]; arr=np.clip(arr,0,255).astype(np.uint8)
base=Image.fromarray(arr); bd=ImageDraw.Draw(base)
bd.rectangle([BX0,BY0,BX1,BY0+3],fill=(220,222,228,255))
bd.rounded_rectangle([W//2-190,BY0,W//2+190,BY0+16],radius=8,fill=(120,122,128,255))
f=Image.alpha_composite(f,base); dr=ImageDraw.Draw(f)
# punch the screen hole (rounded top corners like a MacBook display)
hole=Image.new('L',(W,H),0); hd=ImageDraw.Draw(hole)
hd.rounded_rectangle([SX,SY,SX+SW,SY+SH],radius=26,fill=255)
fa=np.array(f); fa[...,3]=np.where(np.array(hole)>0,0,fa[...,3]); f=Image.fromarray(fa)
# camera notch (MacBook Pro 14": ~185x32 pt -> 370x64 px, scaled)
NW,NH=round(370*S),round(64*S); nd=ImageDraw.Draw(f)
nd.rounded_rectangle([W//2-NW//2,SY-10,W//2+NW//2,SY+NH],radius=round(16*S*1.6),fill=(0,0,0,255))
nd.rectangle([W//2-NW//2,SY-10,W//2+NW//2,SY+10],fill=(0,0,0,255))
nd.ellipse([W//2-7,SY-BZ//2-7,W//2+7,SY-BZ//2+7],fill=(22,24,30,255))             # camera dot in bezel
f.save(D+'frame.png')
# screen mask for the video (same rounded corners)
m=Image.new('L',(SW,SH),0); ImageDraw.Draw(m).rounded_rectangle([0,0,SW-1,SH-1],radius=26,fill=255); m.save(D+'mask.png')
open(D+'geom.txt','w').write(f'{SX} {SY} {SW} {SH}\n')
print(SX,SY,SW,SH)
