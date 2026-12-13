"""PULSE • 144 bpm • 20 bars. Times in quarter notes. No samples."""
import numpy as np
import wave, sys

SR = 48000
B = 60 / 144
rng = np.random.default_rng(1227)
tau = np.pi * 2
s = np.zeros((round(84*B*SR), 2))
echo = np.zeros_like(s)
drums = np.zeros_like(s)
duck = np.ones(len(s))
def axis(seconds):
    return np.arange(round(seconds*SR))/SR
def pitch(n):
    return 440*2**((n-69)/12)
def env(t, rise=.002, fall=.14, tail=.012):
    return (1-np.exp(-t/rise))*np.exp(-t/fall)*np.clip((t[-1]-t)/tail,0,1)
def play(b, audio, pan=0, send=0, drum=False):
    i=round(b*B*SR)
    length=min(len(audio),len(s)-i)
    if length<=0 or i<0: return
    dst=drums if drum else s
    for ch,amp in enumerate([1-pan,1+pan]):
        v=audio[:length]*np.sqrt(amp)
        dst[i:i+length,ch]+=v
        if send: echo[i:i+length,ch]+=send*v
def noise(t,lo,hi):
    f=np.fft.rfftfreq(len(t),1/SR)
    h=(1-np.exp(-(f/lo)**4))*np.exp(-(f/hi)**4)
    z=np.fft.irfft(np.fft.rfft(rng.normal(size=len(t)))*h,n=len(t))
    return z/(z.std()+1e-9)
def kick(b,g=1):
    t=axis(.34)
    p=tau*(52*t+2.65*(1-np.exp(-t*44))+.55*(1-np.exp(-t*450)))
    body=np.tanh(1.87*np.sin(p)*np.exp(-t*14))
    play(b,g*(body*env(t,.0003,.32)+noise(t,1100,6400)*env(t,.0001,.004)*.21),drum=True)
    i=int(b*SR*B)
    duck[i:i+len(t)]=np.minimum(duck[i:i+len(t)],1-.99*np.exp(-t*13))
def bass(b,n,l,slide=0):
    t=axis(l*B)
    port=np.clip((t-t[-1]+min(.145,t[-1]*.65))*11,0,1)
    f=pitch(n)*2**(slide*port/12)*(1+.86*np.exp(-t*65))
    p=tau*np.cumsum(f)/SR
    x=np.sin(p)+.27*np.sin(2*p+.22)+.09*np.sin(3*p)+.052*np.sin(5*p)
    x=.62*np.tanh(x*2.3)+.39*np.sin(p)
    play(b,.85*x*env(t,.005,1.05,.032))
def snare(b,g=1,shift=0):
    t=axis(.33)
    f=186*2**(shift/12)
    x=.76*np.sin(tau*(f*t+.93*(1-np.exp(-84*t))))*env(t,.0003,.07)
    x+=noise(t,1050,10500)*env(t,.0008,.08)*.25
    for off in [0,.009,.017,.024]:
        x+=noise(t,690,3400)*env(np.maximum(0,t-off),.0003,.012)*.39
    play(b,.76*g*np.tanh(x*1.7),send=.18,drum=True)
def hat(b,g=.1,op=False,shift=0):
    t=axis(.33 if op else .116)
    h=noise(t,6500+shift*180,14700+shift*200)
    p=np.array([5211,7323,9349,11353,12107])*2**(shift/12)
    h+=sum(.21*np.sign(np.sin(t*tau*i)) for i in p)
    play(b,h*env(t,.0004,.108 if op else .021)*g,rng.uniform(-.45,.45),.048,True)
def zap(b,nn,g=.18):
    t=axis(.115)
    p=tau*pitch(nn)*(t+.002*(1-np.exp(-400*t)))
    play(b,g*(np.sin(p)+.39*np.sin(2.03*p)+.29*noise(t,2400,9600))*env(t,.0003,.023),.26,.25,True)
def sweep(b,length,reverse=True,amp=.17):
    t=axis(length*B)
    for pan in [-.78,.78]:
        phase=t/t[-1] if reverse else 1-t/t[-1]
        x=(noise(t,210,1250)*.7+noise(t,3400,14700)*.29*phase)*phase**2.7
        play(b,x*amp*env(t,.005,8,.01),pan,.2)
def lead(b,n,d,g,mode=0,bend=0):
    t=axis(d*B)
    ratio=2**((bend*np.exp(-t*32)+.17*np.sin(t*36)*np.minimum(1,t*7))/12)
    p=tau*np.cumsum(ratio*pitch(n))/SR
    if mode==0: # glassy mallet + metallic chirp
        x=np.sin(p+2.45*np.exp(-27*t)*np.sin(2.007*p))+.42*np.sin(1.999*p)*np.exp(-t*14)
        x+=.32*np.sin(p*.5)+.14*np.sin(3.01*p)
        play(b,g*x*env(t,.0015,.16,.02),.11,.86)
    elif mode==1: # bent, detuned brass stab
        for pan in [-.53,.53]:
            y=p*(1+.006*pan)
            v=sum(np.sin(y*k+.29*np.sin(t*23))*np.exp(-k*(.09+t*1.8))/k for k in range(1,17))
            v+=.56*np.sin(y*.5)+.31*np.sin(y*2.01)
            play(b,np.tanh(1.64*v)*g*env(t,.009,.27,.03),pan,.39)
    elif mode==2: # gated formant synth
        wob=np.sin(p+.25*np.sin(t*22))
        x=np.sin(2*p+1.3*wob)+.4*np.sin(4*p+2.7*wob)+.46*np.sin(p)
        play(b,g*np.tanh(x)*env(t,.006,.15,.014),-.21,.64)
    else:
        for pan in [-.74,.74]:
            x=np.sin(p*(1+.007*pan))+.33*np.sin(1.997*p+pan)
            play(b,x*g*env(t,.135,1.4,.14),pan,.62)

# Deliberate negative space before the first sub, the prompt and the last hit.
for i,root in enumerate([29,29,29,29,25,27,29,29,25,27,29,27,29,29,25,27,29,27,29,29]):
    b=4*i
    chord={29:[53,60,68],25:[49,56,65],27:[51,58,67]}[root]
    for n in chord: lead(b,n,3.8,.046 if i in [0,1,10,11,18] else .023,3)
    if i in [0,1,10,11,18,19]:continue
    if i in [2,6,12,16]: pattern=[(0,0,1.25,0),(1.5,0,.45,12),(2.75,7,.45,-7),(3.25,0,.66,0)]
    elif i in [3,7,13]:pattern=[(0,0,.95,0),(1.25,12,.7,-12),(2.5,0,.45,0),(3,0,.92,7)]
    elif root==25:pattern=[(0,12,1.44,0),(1.75,12,.62,-5),(2.5,12,.94,0),(3.5,12,.4,3)]
    else:pattern=[(0,12,.88,-5),(.97,7,.74,5),(2.5,12,.56,0),(3.25,7,.44,5)]
    for off,delta,l,slide in pattern:
        if i in [5,9,15,17] and off>2.7:continue
        if i==17 and off>=2:continue
        kick(b+off,.79 if off in [1.75,3.25] else 1)
        bass(b+off,root+delta,l,slide)
    snare(b+2)
    for k in range(16):
        if (i in [5,9,15,17] and k>=12):break
        if k%2==0 or k in [3,11,13]:
            hat(b+k/4+.019*(k%2),[.125,.052,.083,.064][k%4],k==6 and i%2==0,(k%3)-1)
    if i%2==1:
        for k in range(6):hat(b+1+k/12,.062+k*.012,False,4-k*2)
    if i in [2,4,8,12,14,16]:
        for k in range(4):hat(b+3.5+k/8,.071+.014*k,False,5-3*k)
    if i in [3,7,13]:
        snare(b+3.74,.32,7)
    # The off-beat phrase leaves room for the snare.
    key=12 if i>=12 else 0
    for at,n,d in [(0,53,.63),(.75,60,.41),(1.5,65,.36),(2.75,63,.25),(3.25,60,.35)]:
        if i%2 and at>2:continue
        m=n+(0 if root==29 else -2 if root==27 else -5)
        if i%2==1 and at==.75:m+=5
        lead(b+at,m+key,d,.147 if i<12 else .136,1 if at in [0,1.5,3.25] else 2,-4 if at==0 else 2)
    if i%2==1:
        for k,n in enumerate([80,79,77,72]):
            if i in [9,17] and k>=2:break
            lead(b+2.25+k*.25,n,.56,.156,0,2)
for b in [0,4,40,44,72]:
    for t,n in [(0,77),(.75,72),(1.5,80),(2.5,79),(2.75,77),(3.25,72)]:
        if b in [4,44,72] and t>1.6:break
        lead(b+t,n+(-12 if b==40 else 0),1.46,.23,0,4 if t==0 else 0)
for b in [0,4,40,44,72,76]:
    if b not in [40,44]:kick(b,.87)
    bass(b,29,1.72 if b!=76 else 3.35,-4 if b==76 else 0)
for b in [4,44]:
    for j in range(8):
        snare(b+j/4,.12+.034*j,j)
    for j in range(10):
        snare(b+2+j/8,.23+j*.045,j+6)
        hat(b+2+j/8,.097)
    sweep(b+.05,3.35)
for b in [8,12,16,24,32,40,48,56,64,72,76]:
    sweep(b-1.05,.84,True,.19)
    sweep(b,1.36,False,.145)
for b in [8,24,48,64,76]:
    for n in [41,48,53,60]:lead(b,n,1.25,.112,1,5)
    hat(b,.18,True)
for j,b in enumerate([.5,1,1.5,3,5,6,7.5,8.5,9,9.5,10,10.5,13.5,14,18,20,23.5,25,26,28,29.5,31.5,34,36,39,41,42,42.5,43,43.5,44,44.25,44.5,44.75,45,45.25,45.5,46,47,52,53,54,55,61,62,63,65,66,67,68,69,70,73,74,75,76]):
    zap(b,[74,77,81,86][j%4],.17)
# Stereo cross-feedback and short diffuse reflections
for i in range(1,6):
    off=round(.75*i*B*SR)
    s[off:]+=echo[:-off,::(-1 if i%2 else 1)]*(.39**i)
for j in range(16):
    off=int((.021+j*.0102+rng.random()*.006)*SR)
    s[off:,j%2]+=echo[:-off,1-j%2]*(.064*np.exp(-j/9))
x=s*duck[:,None]+drums
for hit in [8,24,40,48,64,72,76]:
    i=round(hit*B*SR)
    width=round(B*SR*(.45 if hit in [8,48,72,76] else .19))
    x[i-width:i]*=np.linspace(1,.035,width)[:,None]**3
x=x[:round(80*B*SR)]
x[-SR:]*=np.cos(np.linspace(0,np.pi/2,SR)[:,None])**2
x=np.tanh(x*1.34)*.91
with wave.open(sys.argv[1],'wb') as w:
    w.setparams((2,2,SR,0,'NONE','NONE'))
    w.writeframes((x*32767).astype('<i2').tobytes())
