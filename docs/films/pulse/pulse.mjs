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
const mark=new Path2D(fs.readFileSync('../../App/Branding/AskyNative.icon/Assets/Mark.svg','utf8').match(/ d="([^"]+)"/)[1])
const film=createCanvas(1920,1080),halo=createCanvas(480,270),metal=createCanvas(1152,1152)
const {sin,cos,PI,abs,pow,floor,min,max}=Math,TAU=2*PI
const paper='#f6f7fb',ink='#0b0c12',lime='#d4ff39',azure='#2347ff',iris='#7c3cff',pink='#ff439d'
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
function spectrum(w,s=0){const x=w*.24*sin(1.7*b+s);return lineGrad(-w/2+x,-30,w/2+x,30,'#00bfec',azure,'#8329ff','#fc459b','#ff7737')}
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
 pos(x,y,size/32,()=>{c.translate(-16,-15.25);c.fillStyle=col;c.fill(mark)})
}
function metalAt(x,y,size,rot=0,frame=roundFrame(b),alpha=1){
 if(alpha<=0)return
 const f=((frame%200)+200)%200
 if(index!==f){
 const data=fs.readFileSync('chrome-'+String(f).padStart(3,'0')+'.rgba')
 metal.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(data.buffer,data.byteOffset,data.length),1152,1152),0,0)
 index=f
 }
 pos(x,y,size/1152,()=>c.drawImage(metal,-576,-576),rot,alpha)
}
function roundFrame(beat){return Math.round(beat*25)}
function field(style=0,amount=1){
 const base=c
 c=halo.getContext('2d')
 const palettes=[[paper,'#9aa9ff','#ffa6ee','#9afaff','#becbff'],['#0811d5','#00cfff','#5731ff','#ff39f9','#10103f'],['#05060b','#3118be','#03156b','#552eef','#092480'],['#ccff35','#64ffaf','#edfe59','#98fe07','#73e951']]
 const colors=palettes[style]
 rect(0,0,480,270,0,colors[0]);push(()=>{c.globalAlpha=amount
 for(let i=0;i<4;i++){
 let a=b*.38+i*1.57
 glow(243+214*cos(a)+64*sin(a*2),138+166*sin(a+.4),155+42*sin(1.73*a)+hit*13,colors[i+1])
 }})
 c=base;c.drawImage(halo,0,0,1920,1080)
}
function solid(col){rect(0,0,1920,1080,0,col)}
function ripple(x,y,phase,col){
 for(let i=0;i<7;i++){
 let q=sat((phase-i*.065)/1.12)
 if(q===0||q===1)continue
 push(()=>{c.globalAlpha*=1-q;c.beginPath();c.arc(x,y,33+q*1350,0,TAU);stroke(col,13-11*q)})
 }
}
// A rolling path through space. Width, speed and occlusion come from its depth.
function ribbon(u,offset=0){
 const last=sat(u)*172,first=max(0,last-81)
 let prev
 for(let n=first;n<=last;n++){
 let q=n/172,a=TAU*(1.36*q-.37)+offset,z=sin(a+.4)
 let x=960+cos(a)*695+(q-.5)*1900,y=540+sin(a*1.4)*460+(q-.5)*620
 const w=(56+48*z)*min(1,(n-first)/31)
 if(prev)line(prev.x,prev.y,x,y,'hsl('+Math.round(182+q*164)+',96%,64%)',w+.3)
 prev={x,y}
 }
}
function words(parts,size,start,delta=.23,weight=2){
 const w=parts.map(([str])=>width(str,size,weight)),sum=w.reduce((a,n)=>a+n,0)
 let x=-sum/2
 parts.forEach(([str,col],i)=>{
 let k=pop(start+i*delta,start+i*delta+.56)
 pos(x+w[i]/2,62*(1-k),.88+.12*k,()=>txt(str,0,0,size,col==='grad'?spectrum(w[i]):col||ink,weight),-.05*(1-k),k)
 x+=w[i]})
}
function intro(){
 field(0,.22)
 if(b<1.5){
 let str=['A','As','Ask'][floor(b*2)]
 const w=width(str,310,3),a=pop(0,.43)
 center(.52+.48*a,()=>{
 txt(str,-10,0,310,ink,3)
 rect(w/2+14,-133,17,266,9,spectrum(240))
 },0,.48+a)
 }else if(b<4){
 const q=pop(1.5,2.36),go=ease(3.4,4)
 ribbon(ramp(1.48,3.86))
 center(.95+.08*q+.86*go,()=>{
 txt('Asky',0,-14,319,paper,3,'center',15)
 txt('Asky',0,-14,319,spectrum(751),3)
 },-.08*go)
 }else{
 // Rows are projected along a rolling cylinder. The center line resolves into the shortcut.
 const u=(b-4)/4,z=ease(6.9,7.97),scroll=364*u+940*u**3
 center(1-.42*u+.36*z,()=>{
 for(let j=-10;j<=10;j++){
 let y=j*199,sz=180
 for(let i=-6;i<=6;i++){
 let x=i*516+((j%2===0?1:-1)*scroll)%516
 let f=1+abs(x)*.00019+abs(y)*.00010
 pos(x,y*f+65*sin(x*.0026+u*TAU),f,()=>txt('Asky',0,0,sz,(j+i)%3===0?ink:spectrum(436,i+j),4),.16*cos(x*.0026+u*TAU))
 }}
 },.08-.23*sin(PI*u)-1.04*z,1-z)
 center(.04+1.1*z,()=>symbol(0,0,1020,ink),1.24*(1-z),z)
 }
}
function magnify(x,y,s,col){pos(x,y,s,()=>{c.beginPath();c.arc(-3,-3,11,0,TAU);stroke(col,3);line(5,5,14,14,col,3)})}
function surface(w,h,r,dark=false){
 shade(58,26,dark?'#06112766':'#1d2e6f32',()=>rect(0,0,w,h,r,dark?'#101321ee':'#f8faffed'))
 rect(1,1,w-2,h-2,r,lineGrad(0,0,w,h,...(dark?['#ffffff23','#ffffff04','#7d8bff22']:['#ffffffd0','#ffffff28','#c1cfff52'])),dark?'#ffffff77':'#ffffff',2.5)
}
function rim(w,h,r){
 for(let i=0;i<3;i++){
 const col=spectrum(w,i*.08)
 shade(29+i*14,0,['#286bffdd','#f538c697','#46daff98'][i],()=>rect(-1,-1,w+2,h+2,r,null,col,5-i))
 }
}
function file(x,y,k){
 pos(x,y,1,()=>{
 if(k===0){rect(-29,-29,58,58,12,ink);metalAt(0,0,57,0,0);return}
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
 pos(960,540,(.61+.39*a)*(1+.045*hit+.19*z),()=>{
 let w=lerp(732,1220,z),h=lerp(255,146,z)
 pos(-w/2,-h/2,1,()=>{rim(w,h,h/2);surface(w,h,h/2)})
 push(()=>{c.globalAlpha*=1-z
 pos(-221,0,.88,()=>curve('M-71 -42 H-32 L30 42 H72 M21 -42 H72',ink,15))
 txt('Space',95,-4,130,ink,3)})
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
 rect(30,226+101*(1-s),1160,98,29,'#2f4fa813')
 ;[['PULSE.png','PNG'],['Pulse Studio','文件夹'],['Pulse 01.wav','WAV'],['Pulse 演出清单.md','MD']].forEach(([name,type],i)=>{
 let k=pop(4.09+i*.1,4.66+i*.1,u)
 pos(91,275+101*i+50*(1-k),1,()=>{file(0,0,i);txt(name,62,0,35,ink,1,'left');txt(type,1060,0,25,'#61697e',1,'right')},0,k)
 })
 foot(35,637,'打开',128);foot(1029,637,'更多',152,true)
 })
 })
}
function poster(mode=0,live=true){
 const dark=mode===0,bg=[ink,lime,azure][mode],fg=dark?lime:mode===1?ink:'#fff'
 push(()=>{rect(-960,-540,1920,1080,0,bg);c.clip()
 const n=live?b:16
 for(let j=0;j<3;j++){
 let sz=494,y=(j-1)*389
 const off=live?sin(n*1.14+j)*61:0
 txt('PULSE',off,y-12,sz,fg,5,'center',j===1?0:3)
 }
 let size=live?1238+131*hit:1120
 metalAt(0,0,size,.32*sin(n),live?roundFrame(b):0)
 txt('PULSE',live?sin(n*1.14+1)*61:0,-12,494,fg,5,'center',3)
 })
}
function searchSequence(){
 const u=b-8
 if(u<2){
 field(1);pos(0,0,1,()=>field(0,.6),0,soft(1.41,2,u));metalAt(960,543,2100-510*pop(0,2,u),.4*u)
 ripple(960,540,u,'#ffffffc4');shortcut(u)
 }else if(u<8){
 field(0,.6)
 if(u<2.91)metalAt(960,540,1570+2300*ease(2,2.85,u),.8,roundFrame(b),1-soft(2,2.79,u))
 search(u)
 }else if(u<12){
 const p=pop(8,8.92,u),z=ease(11.18,12,u)
 field(0,.43)
 tilt(960,540,(.65+.46*p)*(1-.91*z),.6*(1-p),-.17*(1-p)+.4*z,()=>poster(0),1-z)
 }else{
 field(0,.11)
 let i=u<13.25?0:u<14.45?1:2
 let q=pop([12,13.25,14.45][i],[12.61,13.85,15.04][i],u)
 const str=['文件','应用','标签页'][i]
 center(1+.06*hit,()=>{
 const l=width(str,159,3)
 txt('搜',-l/2,0,159,ink,3)
 push(()=>{rect(79-l/2,-113,l+50,226,0);c.clip()
 pos(82,180*(1-q),1,()=>txt(str,0,0,159,spectrum(l),3))
 })
 })
 }
}
function deck(){
 field(0,.32)
 const open=pop(24,24.72),fly=soft(25.89,28.09)
 for(let i=0;i<9;i++){
 let a=i*TAU/9-.28*(b-24)+1.3*fly
 let x=1100*cos(a),y=600*sin(a),w=.173+.05*sin(a)
 tilt(960+x*(open+1.38*fly),540+y*(open+1.38*fly),w*open,.61*sin(a+b),.27*cos(a-b*.4),()=>{
 shade(40,27,'#02145933',()=>rect(-960,-540,1920,1080,75,ink))
 push(()=>{rect(-960,-540,1920,1080,75);c.clip();poster(i%3,false)})
 },open*(1-fly))
 }
 center(1+fly*.64,()=>words([['刚才'],['复制','grad'],['的图呢？']],113,24.06,.32,3),0,1-fly)
}
const posterScale=624/1920,fullScale=1.078
function clipboard(u){
 const a=pop(0,.94,u),pick=soft(1.25,1.8,u),z=soft(3.06,4.72,u)
 const s=lerp(.95+.071*a,fullScale/posterScale,z)
 field(1,.85)
 // Keep the preview on a straight path into the full-screen poster.
 const offset=fullScale/posterScale*z
 tilt(960+1197*(1-a)-offset*269,540+83*offset,s,.6*(1-a),-.15*(1-a)+.03*(1-z),()=>{
 c.translate(-632,-470);surface(1264,940,57,true)
 txt('搜索剪贴板内容',59,59,33,'#b5bdd1',1,'left');rect(52,39,4,40,2,'#5a9fff')
 line(55,112,1209,112,'#ffffff26',1.5);line(538,139,538,798,'#ffffff26',1.5)
 rect(26,139+pick*88,480,82,21,'#ffffff1b')
 ;['#D4FF39','PULSE.png','Pulse 演出清单.md','入场时间 20:00'].forEach((s,i)=>{
 let y=180+i*88
 if(!i)rect(58,y-23,46,46,9,lime)
 else pos(81,y,.82,()=>file(0,0,i===1?0:3))
 txt(s,133,y,29,'white',1,'left')
 })
 pos(901,387,posterScale,()=>{
 rect(-960,-540,1920,1080,0,lime);c.clip()
 if(pick<1)txt('#D4FF39',0,0,231,ink,4)
 pos(0,(1-pick)*1080,1,()=>poster(0),0,pick)
 })
 line(589,614,1213,614,'#ffffff26',2)
 ;[['类型',pick>.5?'PNG 图像':'文本'],[pick>.5?'尺寸':'字符数',pick>.5?'1920 × 1080 px':'7'],['复制时间','今天 18:36']].forEach(([l,r],i)=>{
 txt(l,590,659+i*58,24,'#adb4cd',1,'left');txt(r,1213,659+i*58,24,'white',1,'right')})
 txt('粘贴到光标位置',59,877,26,'white',2,'left');txt('更多   ⌘ K',1199,877,26,'white',2,'right')
 })
}
function found(){
 const z=soft(35.13,36),a=soft(32.72,33.83)
 field(0,.2)
 pos(960-480*a-1020*z,540,1,()=>{
 const s=lerp(fullScale,.5,a)
 rect(-960*s,-560,1920*s,1120,0,ink);c.clip()
 pos(0,0,s,()=>{
 txt('PULSE',0,-803,421,lime,5,'center',4)
 txt('PULSE',0,803,421,lime,5,'center',4)
 poster(0)
 })
 })
 pos(1440+260*(1-a)-428*z,540,1,()=>words([['找','grad'],['回来']],132,33.32,.2,3),0,a*(1-z))
}
function question(){
 field(0,.2)
 const fade=ease(39.24,40)
 center(1+.13*fade,()=>{
 words([['还差'],['一句'],['开场白','grad']],125,36,.4,3)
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
 field(0,.3+.19*open)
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
 if(u<5.9){for(let i=0;i<3;i++)dot(112+38*i,419+sin(i+u*13)*6,10,iris)}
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
function wave(bass){
 const phase=b-48
 let col=bass?lime:azure
 for(let i=0;i<29;i++){
 c.beginPath()
 for(let x=-36;x<1960;x+=6){
 let d=x/1920,amp=(.52+.48*sin(d*5+phase*1.25))*(130+148*hit)
 let y=540+amp*sin(13*d+phase*3+i*.084)*cos(3*d-phase*1.36)+sin(5*d+phase*2+i*.11)*133
 c.lineTo(x,y)
 }
 stroke(i%7===0?col:col+'83',i%7===0?3.8:1.52)
 }
}
function drop(){
 let bass=b>=52,u=b-(bass?52:48)
 if(bass)field(2,.82);else solid(paper)
 pos(960,540,1,()=>{c.translate(-960,-540);wave(bass)},0,.59)
 let str=bass?'交给低音':'把心跳'
 const sz=bass?244:287
 const shift=(str.length-1)*.5
 center(1+.07*hit,()=>{
 for(let i=0;i<str.length;i++){
 let d=.36*i,k=pop(d,d+.47,u)
 let x=(i-shift)*sz
 pos(x,135*(1-k),(1.45-.45*k),()=>{
 const col=bass?(i>1?lime:'#fff'):(i===0?ink:azure)
 shade(47,0,bass?'#070815':'#ffffff',()=>txt(str[i],0,0,sz,col,4))
 },(k-1)*.28,k)
 }
 })
 if(u>2.9)pos(960,540,1,()=>{
 const k=soft(2.89,4,u)
 metalAt(1760-1550*k,60,1340*k+1020,.5*k)
 },0,soft(2.92,3.31,u))
}
function stage(){
 const u=b-56
 if(u<4){
 field(1)
 const z=ease(1.59,2.35,u)
 center(1.08+.09*hit,()=>poster(1),0,1-z)
 if(z>0)center(.14+z*.86,()=>{
 metalAt(0,0,1570+175*hit,.38*b)
 symbol(0,0,770,'white')
 },.83*(1-z),z)
 }else{
 field(2,.88)
 center(1,()=>{
 for(let i=0;i<64;i++){
 let a=i*TAU/64+.65*b
 let r=280+hit*138+52*sin(i*1.2+b*4)
 line(r*cos(a),r*sin(a),1540*cos(a+.45),1540*sin(a+.45),i%4===0?lime:'#908bff',i%4===0?6:2)
 }
 metalAt(0,0,1310+hit*325,.5*b)
 shade(28,4,'#12103fab',()=>txt('Asky',0,-20,457,'white',4))
 },-.17+.27*sin(u))
 }
}
function recap(){
 let i=floor((b-64)/2),u=(b-64)%2
 if(i===3){
 field(0,.27);shortcut(u);return
 }
 if(u<.99){
 field(0,.18)
 const words=['搜文件','翻剪贴板','问 AI']
 center(.88+.12*pop(0,.28,u),()=>txt(words[i],0,0,166,i===1?spectrum(717):ink,3))
 }else{
 if(i===0){field(0,.81);search(4.96+.99*(u-1))}
 if(i===1)clipboard(1.2+1.1*(u-1))
 if(i===2)ai(6.18+u-1)
 }
}
function endcard(){
 const a=pop(72,72.89),x=ease(73,74.22),late=pop(74.2,75.19)
 field(0,.195)
 center(1,()=>{
 pos(-204*x,-43*x,1+1.1*(1-a),()=>{
 shade(29,12,'#02043729',()=>c.drawImage(icon,-100,-100,200,200))
 },-.76*(1-a),a)
 pos(133+180*(1-x),-56*x,1,()=>txt('Asky',0,0,181,ink,3),0,soft(.38,.98,x))
 pos(0,165+18*(1-late),1,()=>txt('Mac 上的搜索、剪贴板与 AI',0,0,46,ink,1),0,late)
 pos(0,390,1,()=>txt('asky.work',0,0,36,azure,2),0,soft(75.34,76.09))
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
