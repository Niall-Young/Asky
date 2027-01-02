// All layout in 1920x1080 film coordinates. One beat is exactly 25 frames.
import fs from 'node:fs'
import {createRequire} from 'node:module'
import {once} from 'node:events'
import path from 'node:path'
const require=createRequire(path.resolve('runtime.cjs'))
const {createCanvas,GlobalFonts,loadImage,Path2D,ImageData}=require('@napi-rs/canvas')
const pf=fs.globSync('/System/Library/AssetsV2/com_apple_MobileAsset_Font*/**/PingFang.ttc')[0]
if(pf)GlobalFonts.registerFromPath(pf,'SC')
const weights=['Regular','Medium','Semibold','Bold','Heavy','Black']
weights.forEach((w,i)=>GlobalFonts.registerFromPath('/Library/Fonts/SF-Pro-Display-'+w+'.otf','Face'+i))
const icon=await loadImage('../../docs/assets/icon.png')
const markSVG=fs.readFileSync('../../App/Branding/AskyNative.icon/Assets/Mark.svg','utf8')
const [markX,markY,markSize]=markSVG.match(/viewBox="([^"]+)"/)[1].split(/\s+/).map(Number)
const mark=new Path2D(Array.from(markSVG.matchAll(/ d="([^"]+)"/g),m=>m[1]).join(' '))
const film=createCanvas(1920,1080),halo=createCanvas(480,270),glass=createCanvas(1152,1152)
const {sin,cos,PI,abs,floor,min,max}=Math,TAU=2*PI
const paper='#f6f7f9',ink='#202124',azure='#336fcd',swatch='#C4D7F0'
let b=0,c=film.getContext('2d'),hit=0,index=-1
const sat=x=>max(0,min(1,x)),lerp=(a,z,t)=>a+(z-a)*t
function ramp(a,d,u=b){return sat((u-a)/(d-a))}
function soft(a,d,u=b){let k=ramp(a,d,u);return k*k*(3-2*k)}
// Approach the beat over six frames, peak on the kick and settle before the next one.
function beatPulse(frame){
 const phase=frame%25
 return phase>=19?soft(19,25,phase):1-soft(0,14,phase)
}
function ease(a,d,u=b){let k=ramp(a,d,u);return k<.5?8*k**4:1-8*(1-k)**4}
function pop(a,d,u=b){return 1-(1-ramp(a,d,u))**4}
function push(fn){c.save();fn();c.restore()}
function pos(x,y,s,fn,r=0,alpha=1,sy=s){
 if(alpha<=0||s===0||sy===0)return
 push(()=>{c.translate(x,y);c.rotate(r);c.scale(s,sy);c.globalAlpha*=sat(alpha);fn()})
}
function center(s,fn,r=0,alpha=1){pos(960,540,s,fn,r,alpha)}
function glow(x,y,r,col){
 const g=c.createRadialGradient(x,y,0,x,y,r)
 ;[col,col+'aa',col+'00'].forEach((v,i)=>g.addColorStop([0,.35,1][i],v))
 c.fillStyle=g;c.fillRect(x-r,y-r,2*r,2*r)
}
function lineGrad(x,y,X,Y,...list){
 let g=c.createLinearGradient(x,y,X,Y);list.forEach((v,i)=>g.addColorStop(i/(list.length-1),v));return g
}
function fill(col){c.fillStyle=col;c.fill()}
function stroke(col,w){c.strokeStyle=col;c.lineWidth=w;c.lineJoin='round';c.lineCap='round';c.stroke()}
function rect(x,y,w,h,r,col,edge,width=2){
 c.beginPath();c.roundRect(x,y,w,h,r);if(col)fill(col);if(edge)stroke(edge,width)
}
function dot(x,y,r,col){c.beginPath();c.arc(x,y,r,0,TAU);fill(col)}
function line(x,y,X,Y,col,w){c.beginPath();c.moveTo(x,y);c.lineTo(X,Y);stroke(col,w)}
function curve(d,col,w=0){let p=new Path2D(d);if(w){c.lineCap='round';c.lineJoin='round';c.strokeStyle=col;c.lineWidth=w;c.stroke(p)}else{c.fillStyle=col;c.fill(p)}}
function shade(blur,y,color,fn){push(()=>{c.shadowColor=color;c.shadowBlur=blur;c.shadowOffsetY=y;fn()})}
function font(sz,weight=2){c.font=(weight>=3?600:weight>=1?500:400)+' '+sz+'px "Face'+weight+'", "SC", "Hiragino Sans GB", sans-serif';c.textAlign='center';c.textBaseline='middle'}
function txt(str,x,y,sz,col=ink,weight=2,align='center',outline=0){
 font(sz,weight);c.textAlign=align;c.fillStyle=col
 if(outline){c.lineWidth=outline;c.strokeStyle=col;c.strokeText(str,x,y)}
 else c.fillText(str,x,y)
}
function width(str,sz,w){font(sz,w);return c.measureText(str).width}
function symbol(x,y,size,col){
 pos(x,y,size/markSize,()=>{c.translate(-markX-markSize/2,-markY-markSize/2);c.fillStyle=col;c.fill(mark)})
}
function sculpture(x,y,size,rot=0,frame=roundFrame(b),alpha=1){
 if(alpha<=0)return
 const f=((frame%200)+200)%200
 if(index!==f){
 const data=fs.readFileSync('chrome-'+String(f).padStart(3,'0')+'.rgba')
 glass.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(data.buffer,data.byteOffset,data.length),1152,1152),0,0)
 index=f
 }
 pos(x,y,size/1152,()=>c.drawImage(glass,-576,-576),rot,alpha)
}
function roundFrame(beat){return Math.round(beat*25)}
// The background stays neutral. Soft light travels behind the active element.
function field(strength=.12){
 const base=c
 c=halo.getContext('2d')
 rect(0,0,480,270,0,paper)
 push(()=>{
 const x=240+155*sin(b*.54),y=138+94*cos(b*.62)
 c.globalAlpha=strength
 glow(x,y,146,'#d2e3fb')
 glow(480-x,270-y,137,'#efe4dc')
 })
 c=base;c.drawImage(halo,0,0,1920,1080)
}
function words(parts,size,start,delta=.23,weight=2){
 const w=parts.map(([str])=>width(str,size,weight)),sum=w.reduce((a,n)=>a+n,0)
 let x=-sum/2
 parts.forEach(([str,col],i)=>{
 let k=pop(start+i*delta,start+i*delta+.56)
 pos(x+w[i]/2,32*(1-k),.97+.03*k,()=>txt(str,0,0,size,col||ink,weight),0,k)
 x+=w[i]})
}
function intro(){
 field(.14)
 const size=217
 if(b<4){
 const str=['A','As','Ask','Asky'][min(3,floor(b*2))]
 const w=width(str,size,2),k=pop(0,.58),zoom=soft(3.28,4)
 center((.88+.12*k)*(1+.095*zoom),()=>{
 txt(str,0,-7,size,ink,2)
 const a=1-soft(1.82,2.48)
 if(a>0)pos(w/2+14,-9,1,()=>rect(0,-94,9,188,5,azure),0,a)
 },0,.37+.63*k)
 return
 }
 // Echo a single line of type. Keep focus on the word that becomes the mark.
 const open=soft(4,4.9),fold=soft(6.16,7.6),travel=soft(4,7.4)
 const spacing=lerp(264,173,travel)
 const sz=spacing*.9
 for(let j=-4;j<=4;j++){
 if(j===0)continue
 const dir=j%2===0?1:-1
 const y=j*spacing
 for(let i=-2;i<=2;i++){
 const x=i*spacing*2.56+dir*travel*480
 const angle=.075*cos(.0024*x+b*1.4)
 const alpha=.27*open*(1-fold)*(1-Math.min(1,abs(y)/790))
 pos(960+x,540+y+26*sin(x*.0024+b*1.4),1,()=>txt('Asky',0,-7,sz,'#6c798b',2),angle,alpha)
 }
 }
 const trim=soft(6.3,7.42)
 // The clipping edge reveals the logo without overprinting the word.
 center(1,()=>{
 const edge=lerp(-232,232,trim)
 push(()=>{rect(edge,-143,540,286,0);c.clip();txt('Asky',0,-7,sz,ink,2)})
 push(()=>{rect(edge-540,-143,540,286,0);c.clip();symbol(0,0,259,ink)})
 if(trim>0 && trim<1)rect(edge-4,-97,8,194,4,azure)
 })
}
function magnify(x,y,s,col){pos(x,y,s,()=>{c.beginPath();c.arc(-3,-3,11,0,TAU);stroke(col,3);line(5,5,14,14,col,3)})}
function surface(w,h,r){
 shade(54,18,'#23344f2c',()=>rect(0,0,w,h,r,'#ffffffea'))
 rect(1,1,w-2,h-2,r,lineGrad(0,0,w,h,'#ffffffcc','#ffffff1a','#edf2fa4d'),'#ffffff',2)
 rect(0,0,w,h,r,null,'#242d400e',1.4)
}
function rim(w,h,r){
 const x=w*(.5+.52*sin(b*1.1))
 const col=lineGrad(x-w*.45,0,x+w*.45,h,'#84cace93','#5491e9ba','#a7a9f09a','#eec3a59e')
 shade(24,0,'#8ab4fa9b',()=>rect(-1,-1,w+2,h+2,r,null,col,3))
}
function file(x,y,k){
 pos(x,y,1,()=>{
 if(k===0){rect(-29,-29,58,58,12,'#eef2f9');sculpture(0,0,60,0,0);return}
 if(k===1){rect(-29,-22,32,21,5,'#1996f2');rect(-29,-15,58,39,6,lineGrad(0,-15,0,22,'#83e3ff','#16a2f1'));return}
 if(k===2){rect(-27,-27,54,54,12,azure);for(let j=-3;j<4;j++)line(j*6,-(16-abs(j)*3),j*6,16-abs(j)*3,'white',3);return}
 curve('M-20 -27 H7 L21 -13 V27 H-20Z','#fff');curve('M-20 -27 H7 L21 -13 V27 H-20Z','#b6bad1',1.4)
 curve('M7 -27 V-13 H21Z','#b6bad1');for(let i=0;i<3;i++)line(-11,-6+i*9,10,-6+i*9,'#656c81',2)
 })
}
function foot(x,y,label,w,more=false){
 rect(x,y,w,55,27,'#ffffff99','#20284926',1.5)
 txt(label,x+19,y+27,24,ink,1,'left')
 if(more)txt('⌘ K',x+w-48,y+27,22,ink,1)
 else pos(x+w-37,y+26,1,()=>curve('M11 -9 V4 H-11 L-5 -3 M-11 4 L-5 11',ink,2.4))
}
// A perspective turn around the vertical axis, with a separate camera roll.
function tilt(x,y,s,angle,roll,fn,alpha=1){
 pos(x,y,s,()=>{c.transform(cos(angle),-.21*sin(angle),.05*sin(angle),1,0,0);fn()},roll,alpha)
}
function shortcut(u){
 const a=pop(0,.64,u),z=ease(1.23,2.1,u)
 pos(960,540,(.61+.39*a)*(1+.014*hit+.19*z),()=>{
 let w=lerp(732,1220,z),h=lerp(255,146,z)
 pos(-w/2,-h/2,1,()=>{rim(w,h,h/2);surface(w,h,h/2)})
 push(()=>{c.globalAlpha*=1-z
 pos(-221,0,.88,()=>curve('M-71 -42 H-32 L30 42 H72 M21 -42 H72',ink,15))
 txt('Space',95,-4,120,ink,1)})
 },-.16*(1-a))
}
function search(u){
 const open=ease(3.88,4.75,u),h=146+564*open,w=1220
 const zoom=1.19-.13*open+.11*soft(4.6,6.5,u),e=ease(6.57,8.2,u)
 const q='pulse'.slice(0,max(0,min(5,1+floor((u-2.06)/.375))))
 tilt(960+e*1055,540+e*256,zoom+1.62*e,.43*sin(open*PI)-.18*open,-.042*sin(open*PI)+.025*open,()=>{
 c.translate(-610,-h/2)
 rim(w,h,66);surface(w,h,66)
 push(()=>{rect(0,0,w,h,66);c.clip()
 txt(q,64,68,51,ink,1,'left')
 if(u<5.65||u%1<.6)rect(68+width(q,51,1),42,5,58,3,'#2262ff')
 magnify(1139,73,1.45,'#606777')
 line(64,145,1156,145,'#09172a22',1.6)
 txt('文件文档',65,193,27,'#61697e',2,'left')
 let s=ease(4.96,5.48,u)
 rect(30,226+101*(1-s),1160,98,29,'#eaf1fc')
 ;[['PULSE.png','PNG'],['Pulse Studio','文件夹'],['Pulse 01.wav','WAV'],['Pulse 演出清单.md','MD']].forEach(([name,type],i)=>{
 let k=pop(4.09+i*.1,4.66+i*.1,u)
 pos(91,275+101*i+50*(1-k),1,()=>{file(0,0,i);txt(name,62,0,35,ink,1,'left');txt(type,1060,0,25,'#61697e',1,'right')},0,k)
 })
 foot(35,637,'打开',128);foot(1029,637,'更多',152,true)
 })
 })
}
// Color belongs to the artwork inside the product, not to the surrounding stage.
function poster(mode=0,live=true){
 const n=live?b:16+mode
 const bg=['#e4edf9','#eee9e5','#e1eeed'][mode]
 push(()=>{
 rect(-960,-540,1920,1080,0,lineGrad(-960,540,960,-540,bg,'#f7f9fc',bg));c.clip()
 const size=live?1110+42*hit:1080
 const x=418+27*sin(n*1.14)
 pos(x,443,1,()=>glow(0,0,395,'#becde4'),0,.57,.15)
 sculpture(x,-6,size,.24*sin(n),live?roundFrame(b):mode*41)
 txt('PULSE',-435,-4,216,ink,2)
 })
}
function searchSequence(){
 const u=b-8
 if(u<2){
 field(.45)
 shortcut(u)
 }else if(u<8){
 field(.45)
 search(u)
 }else if(u<12){
 const p=pop(8,8.92,u),z=ease(11.18,12,u)
 field(.23)
 tilt(960,540,(.55+.27*p)*(1-.88*z),.49*(1-p),-.12*(1-p)+.17*z,()=>{
 shade(52,23,'#25375521',()=>rect(-960,-540,1920,1080,42,paper))
 push(()=>{rect(-960,-540,1920,1080,42);c.clip();poster(0)})
 },1-z)
 }else{
 field()
 const i=u<13.25?0:u<14.45?1:2
 const q=pop([12,13.25,14.45][i],[12.61,13.85,15.04][i],u)
 const str=['文件','应用','标签页'][i],sz=114,l=width(str,sz,1)
 center(1+.012*hit,()=>{
 txt('搜',-l/2,0,sz,ink,1)
 push(()=>{rect(sz/2-l/2,-86,l+24,172,0);c.clip()
 pos(sz/2,138*(1-q),1,()=>txt(str,0,0,sz,i===1?ink:azure,1))
 })
 })
 }
}
function deck(){
 field()
 const open=pop(24,24.72),fly=soft(25.89,28.09)
 for(let i=0;i<9;i++){
 let a=i*TAU/9-.28*(b-24)+1.3*fly
 let x=773*cos(a),y=405*sin(a),w=.147+.026*sin(a)
 tilt(960+x*(open+1.88*fly),540+y*(open+1.88*fly),w*open,.61*sin(a+b),.27*cos(a-b*.4),()=>{
 shade(24,12,'#34455d24',()=>rect(-960,-540,1920,1080,75,paper))
 push(()=>{rect(-960,-540,1920,1080,75);c.clip();poster(i%3,false)})
 },open*(1-fly))
 }
 center(1+fly*.18,()=>words([['刚才'],['复制'],['的图呢？']],101,24.06,.32,1),0,1-fly)
}
const posterScale=624/1920,fullScale=1.078
function clipboard(u){
 const a=pop(0,.94,u),pick=soft(1.25,1.8,u),z=soft(3.06,4.72,u)
 const s=lerp(.95+.071*a,fullScale/posterScale,z)
 field(.42)
 // Keep the preview on a straight path into the full-screen poster.
 const offset=fullScale/posterScale*z
 tilt(960+1197*(1-a)-offset*269,540+83*offset,s,.6*(1-a),-.15*(1-a)+.03*(1-z),()=>{
 c.translate(-632,-470);surface(1264,940,57)
 txt('搜索剪贴板内容',59,59,33,'#747981',1,'left');rect(52,39,4,40,2,azure)
 line(55,112,1209,112,'#2021241e',1.5);line(538,139,538,798,'#2021241e',1.5)
 rect(26,139+pick*88,480,82,21,'#e9eff9')
 ;[swatch,'PULSE.png','Pulse 演出清单.md','入场时间 20:00'].forEach((s,i)=>{
 let y=180+i*88
 if(!i)rect(58,y-23,46,46,9,swatch)
 else pos(81,y,.82,()=>file(0,0,i===1?0:3))
 txt(s,133,y,29,ink,1,'left')
 })
 pos(901,387,posterScale,()=>{
 rect(-960,-540,1920,1080,0,swatch);c.clip()
 if(pick<1)txt(swatch,0,0,190,ink,1)
 pos(0,(1-pick)*1080,1,()=>poster(0),0,pick)
 })
 line(589,614,1213,614,'#2021241e',2)
 ;[['类型',pick>.5?'PNG 图像':'文本'],[pick>.5?'尺寸':'字符数',pick>.5?'1920 × 1080 px':'7'],['复制时间','今天 18:36']].forEach(([l,r],i)=>{
 txt(l,590,659+i*58,24,'#6e737c',1,'left');txt(r,1213,659+i*58,24,ink,1,'right')})
 txt('粘贴到光标位置',59,877,26,ink,2,'left');txt('更多   ⌘ K',1199,877,26,ink,2,'right')
 })
}
function found(){
 const z=soft(35.13,36),a=soft(32.72,33.83)
 field()
 pos(960-439*a-1110*z,540,1,()=>{
 const s=lerp(fullScale,.456,a)
 const h=1080*s
 const r=32*a
 shade(48,20,'#2339581c',()=>rect(-960*s,-h/2,1920*s,h,r,paper))
 push(()=>{rect(-960*s,-h/2,1920*s,h,r);c.clip();pos(0,0,s,()=>poster(0))})
 })
 pos(1440+260*(1-a)-428*z,540,1,()=>words([['找'],['回来']],108,33.32,.2,1),0,a*(1-z))
}
function question(){
 field()
 const fade=ease(39.24,40)
 center(1+.13*fade,()=>{
 words([['还差'],['一句'],['开场白',azure]],102,36,.4,1)
 },0,1-fade)
}
const prompt='给 PULSE 音乐节写一句开场白',answer='把心跳，交给低音'
function composer(q,w){
 rect(-w/2,-65,w,130,65,'#ffffffed','#36334122',1.6)
 dot(-w/2+64,0,39,'#eeeff8')
 line(-w/2+48,0,-w/2+80,0,ink,4);line(-w/2+64,-16,-w/2+64,16,ink,4)
 txt(q||'输入消息',-w/2+137,0,41,q?ink:'#9496a6',1,'left')
 if(q)rect(-w/2+142+width(q,41,1),-25,4,51,2,azure)
 dot(w/2-64,0,39,q?'#6a4fe0':'#c0c7db')
 pos(w/2-64,0,1,()=>curve('M0 18 V-16 M-15 0 L0 -16 L16 0','white',5))
}
function ai(u){
 const a=pop(0,.87,u),q=prompt.slice(0,floor(ramp(.57,4.06,u)*prompt.length))
 const open=soft(4.52,5.48,u),p=soft(7.26,8,u)
 field(.25+.14*open)
 tilt(960+355*p,540+30*p,.76+.63*a-.32*open+.99*p,-.43*(1-a),.16*(1-a)-.035*open,()=>{
 if(open>0){
 const h=188+642*open
 pos(-657,-h/2,1,()=>{
 surface(1314,h,78)
 push(()=>{rect(0,0,1314,h,78);c.clip()
 for(let i=0;i<3;i++)line(65,67+i*11,i===2?87:98,67+i*11,ink,3)
 txt('Asky',657,78,38,ink,3)
 line(1209,78,1247,78,ink,4);line(1228,59,1228,97,ink,4)
 const w=width(prompt,38,1)+94
 rect(1250-w,174,w,112,56,'#e5e2fa')
 txt(prompt,1250-w/2,230,38,ink,1)
 let k=pop(5.46,6.19,u)
 rect(62,362,lerp(169,width(answer,43,2)+92,k),118,59,'#ffffffcd')
 if(u<5.9){for(let i=0;i<3;i++)dot(112+38*i,419+sin(i+u*13)*6,10,azure)}
 else txt(answer.slice(0,Math.ceil(ramp(5.9,6.92,u)*answer.length)),108,422,43,ink,2,'left')
 })
 },0,open)
 }
 pos(0,open*310,1,()=>{
 if(open<.98)pos(-614,-65,1,()=>rim(1228,130,65),0,1-open)
 composer(open>.12?'':q,1228)
 })
 },a)
}
function drop(){
 const bass=b>=52,u=b-(bass?52:48)
 field(.16)
 const str=bass?'交给低音':'把心跳',sz=bass?155:138
 const reveal=soft(0,.43,u),leave=soft(3.32,4,u)
 // A single pen stroke follows the cadence of the words.
 const trace=soft(.61,2.41,u),tail=soft(2.2,3.71,u)
 if(trace>tail){
 c.beginPath()
 for(let i=0;i<=144;i++){
 const x=lerp(tail,trace,i/144)
 const gain=Math.sin(PI*x)**4
 const y=675+gain*(bass?34:17)*sin(x*TAU*3-u*2.45)*(1+.46*hit)
 c.lineTo(960+(x-.5)*sz*str.length*1.1,y)
 }
 stroke(lineGrad(640,0,1280,0,'#b5d3f4','#6a9ce3','#b1c3eb'),6)
 }
 center((.95+.05*reveal+.018*hit)*(1+.13*leave),()=>{
 for(let i=0;i<str.length;i++){
 const k=pop(.28*i,.28*i+.5,u)
 const x=(i-(str.length-1)*.5)*sz
 pos(x,36*(1-k),1,()=>txt(str[i],0,0,sz,bass&&i>1?azure:ink,1),0,k)
 }
 },0,1-leave)
}
function stage(){
 const u=b-56
 field(.2)
 // Fold the two halves of the bundled mark together, then reveal the word.
 const close=soft(1.48,3.7,u),open=soft(0,.81,u),slide=soft(3.96,5.12,u)
 const exit=soft(7.28,8,u)
 center(1-.08*exit,()=>{
 for(const side of [-1,1]){
 const x=side*lerp(330,0,close)-238*slide
 const size=lerp(313+39*hit*(1-close),207,slide)
 for(let j=9;j>=0;j--){
 const d=j/9,gap=d*(1-close)
 const y=gap*84*sin(u*3.1+d*4.3)
 pos(x+side*gap*570,y,1,()=>{
 rect(side<0?-230:0,-150,230,300,0);c.clip()
 symbol(0,0,size,j===0?ink:'#8fb1dc')
 },0,j===0?1:(1-close)*(.44-.4*d))
 }
 }
 if(slide>.45){
 push(()=>{
 const edge=lerp(102,-129,slide)
 rect(edge,-150,560,300,0);c.clip()
 c.globalAlpha*=soft(.45,.95,slide)
 txt('Asky',lerp(-132,105,slide),-8,196,ink,2)
 })
 }
 },0,open*(1-exit))
}
function recap(){
 let i=floor((b-64)/2),u=(b-64)%2
 if(i===3){
 field();shortcut(u);return
 }
 if(u<.99){
 field()
 const words=['搜文件','翻剪贴板','问 AI']
 center(.88+.12*pop(0,.28,u),()=>txt(words[i],0,0,122,ink,1))
 }else{
 if(i===0){field(.4);search(4.96+.99*(u-1))}
 if(i===1)clipboard(1.2+1.1*(u-1))
 if(i===2)ai(6.18+u-1)
 }
}
function endcard(){
 const a=pop(72,72.89),x=ease(73,74.22),late=pop(74.2,75.19)
 field(.08)
 center(1,()=>{
 pos(-204*x,-43*x,1+1.1*(1-a),()=>{
 shade(29,12,'#02043729',()=>c.drawImage(icon,-100,-100,200,200))
 },-.76*(1-a),a)
 pos(133+180*(1-x),-56*x,1,()=>txt('Asky',0,0,181,ink,3),0,soft(.38,.98,x))
 pos(0,165+18*(1-late),1,()=>txt('Mac 上的搜索、剪贴板与 AI',0,0,46,ink,1),0,late)
 pos(0,390,1,()=>txt('asky.work',0,0,36,'#60656e',1),0,soft(75.34,76.09))
 })
}
function draw(frame){
 b=frame/25;hit=beatPulse(frame)
 if(b<8)intro()
 else if(b<24)searchSequence()
 else if(b<28)deck()
 else if(b<32.72)clipboard(b-28)
 else if(b<36)found()
 else if(b<40)question()
 else if(b<48)ai(b-40)
 else if(b<56)drop()
 else if(b<64)stage()
 else if(b<72)recap()
 else endcard()
}
if(process.argv[2]==='proof'){
 const stills=process.argv.slice(3).map(Number)
 const grid=createCanvas(1600,Math.ceil(stills.length/4)*225)
 const g=grid.getContext('2d')
 for(let [i,t] of stills.entries()){
 draw(roundFrame(t));g.drawImage(film,(i%4)*400,225*floor(i/4),400,225)
 }
 fs.writeFileSync('grid.jpg',grid.toBuffer('image/jpeg',94))
}else{
 for(let n=Number(process.argv[2]);n<Number(process.argv[3]);n++){
 draw(n)
 if(!process.stdout.write(film.data()))await once(process.stdout,'drain')
 }
}
