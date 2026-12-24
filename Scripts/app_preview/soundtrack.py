import numpy as np, json
from scipy.signal import butter, sosfilt, fftconvolve
from scipy.io import wavfile
SR=48000; BPM=120; B=60/BPM; DUR=29.5; N=int(SR*DUR)
rng=np.random.default_rng(7)
def env(n,a,d,p=1.0):
    t=np.arange(n)/SR; return np.minimum(1,t/max(a,1e-4))*np.exp(-t/d)**p
def lp(x,f,o=2,k='low'): return sosfilt(butter(o,np.array(f)/(SR/2),k,output='sos'),x)
def buf(): return np.zeros((N,2))
def add(b,t,x,g=1,pan=0):
    i=int(t*SR); 
    if i>=N: return
    x=x[:N-i]; b[i:i+len(x),0]+=x*g*np.cos((pan+1)*np.pi/4)*1.2; b[i:i+len(x),1]+=x*g*np.sin((pan+1)*np.pi/4)*1.2
f=lambda m:440*2**((m-69)/12)
def saw(fr,n,det=0): 
    t=np.arange(n)/SR; return 2*((t*fr*(1+det)+rng.random())%1)-1
def kick():
    n=int(.42*SR); t=np.arange(n)/SR
    ph=2*np.pi*np.cumsum(46+130*np.exp(-t*38))/SR
    return np.tanh(1.8*np.sin(ph)*np.exp(-t*7.5))+.25*rng.standard_normal(n)*np.exp(-t*400)
def clap():
    n=int(.3*SR); x=rng.standard_normal(n); t=np.arange(n)/SR
    e=sum(np.where(t>=d,np.exp(-(t-d)*(180 if d<.02 else 22)),0) for d in(0,.01,.021)); return lp(x*e,[900,7000],2,'band')
def hat(d=.03): n=int(.2*SR); return lp(rng.standard_normal(n)*env(n,.0005,d),7500,4,'high')
def impact():
    n=int(3*SR); t=np.arange(n)/SR
    return np.tanh(2*np.sin(2*np.pi*np.cumsum(34+60*np.exp(-t*9))/SR)*np.exp(-t*1.7))+.35*lp(rng.standard_normal(n)*np.exp(-t*3),2500)
def riser(d):
    n=int(d*SR); t=np.arange(n)/n; x=rng.standard_normal(n); o=np.zeros(n); H=2048
    for i in range(0,n,H):
        s=x[max(0,i-4096):i+H]; c=300*(30**(i/n)); y=lp(s,[c,min(c*2.2,20000)],2,'band'); o[i:i+H]=y[-len(o[i:i+H]):]
    return o*t**2+.12*np.sin(2*np.pi*np.cumsum(200*2**(t*2.5))/SR)*t**2
drums,bass,mus,fx=buf(),buf(),buf(),buf()
# Dm - Bb - F - C(ish), one bar each
ch=[(38,[62,65,69,72,76]),(34,[58,62,65,69,74]),(41,[60,65,69,72,79]),(36,[60,64,67,71,74])]
K=[]
for bar in range(14):
    t0=bar*4*B; root,notes=ch[bar%4]
    full= 2<=bar<6 or bar>=8
    brk = bar in(6,7)
    for b in range(4):
        if not brk and not(bar==13 and b>=2):
            add(drums,t0+b*B,kick(),.95); K.append(t0+b*B)
        elif brk and b==0: add(drums,t0,kick(),.8); K.append(t0)
        if full and b%2==1: add(drums,t0+b*B,clap(),.6)
        for s in range(4):
            if full or bar==1 or (bar==7): add(drums,t0+(b+s/4)*B,hat(.07 if s==2 else .018),.28 if s==2 else .16,.3*(-1)**s)
    if bar==7:
        for i in range(16): add(drums,t0+2*B+i*B/8,clap(),.1+.4*i/16)
    if bar==13:
        for i in range(4): add(drums,t0+2*B+i*B/2,kick(),.7); K.append(t0+2*B+i*B/2)
    # bass 16ths
    if not brk and bar>0:
        for s in range(16):
            if s%4==0: continue
            n=int(B/4*SR*1.05); fr=f(root+(12 if s%8==6 else 0)); x=saw(fr,n)+saw(fr,n,.006)+1.2*np.sin(2*np.pi*fr*np.arange(n)/SR)
            add(bass,t0+s*B/4,lp(np.tanh(x),500+1400*(bar/13)+400*(s%3))*env(n,.004,.14),.42)
    # pad
    n=int(4*B*SR*1.08); p=np.zeros(n)
    for m in notes: 
        for d in(-.006,.0,.007): p+=saw(f(m-12),n,d)
    cut=700 if bar<2 else 1600 if not brk else 1100
    e=np.minimum(1,np.arange(n)/(.05*SR))*np.minimum(1,(n-np.arange(n))/(.1*SR))
    add(mus,t0,lp(p,cut)*e,.045,-.25); add(mus,t0+.011,lp(p,cut)*e,.045,.25)
    # arp
    if bar>=1:
        pat=[0,2,4,1,3,2,4,3]
        for s in range(16):
            m=notes[pat[s%8]]+(12 if (s//8)%2 else 0); n=int(.32*SR); t=np.arange(n)/SR
            x=np.sin(2*np.pi*f(m)*t+2.2*np.exp(-t*14)*np.sin(2*np.pi*f(m)*2*t))*env(n,.002,.09)
            add(mus,t0+s*B/4,x,(.1 if bar<8 else .15),.6*np.sin(s*1.3))
            add(mus,t0+s*B/4+.75*B,x,.045,-.6*np.sin(s*1.3))
for t in(0,4,16,28): add(fx,t,impact(),.75 if t else .6)
add(fx,2,riser(2),.35); add(fx,12.5,riser(3.5),.5); add(fx,26,riser(2),.3)
end,_=ch[0]
n=int(1.5*SR)
for m in[38,50,57,62,65,69,76]: add(mus,28,(saw(f(m),n)+saw(f(m),n,.005))*np.exp(-np.arange(n)/SR*2.2)*.5,.09,rng.uniform(-.5,.5))
# sidechain
t=np.arange(N)/SR; sc=np.ones(N)
for k in K:
    i=int(k*SR); m=min(N-i,int(.32*SR)); sc[i:i+m]=np.minimum(sc[i:i+m],.18+.82*(np.arange(m)/m)**1.3)
ir=rng.standard_normal((int(1.8*SR),2))*np.exp(-np.arange(int(1.8*SR))/SR*3.2)[:,None]; ir/=np.sqrt((ir**2).sum(0))
wet=np.stack([fftconvolve((mus+.5*fx+.12*drums)[:,c],ir[:,c])[:N] for c in(0,1)],1); wet=np.stack([lp(wet[:,c],250,2,'high') for c in(0,1)],1)
mix=drums+bass*sc[:,None]*1.1+mus*(.3+.7*sc[:,None])*1.7+fx+wet*.55*(.4+.6*sc[:,None])
mix[int(28*SR):]*=np.linspace(1,0,N-int(28*SR))[:,None]**1.4
mix=np.tanh(mix*1.15); mix*=.89/np.abs(mix).max()
wavfile.write('track.wav',SR,(mix*32767).astype(np.int16))
# features at 30 fps: what the analyzer would feed the scene
x=mix.mean(1); W=4096; hop=SR//30; fr=[]
win=np.hanning(W); F=np.fft.rfftfreq(W,1/SR); prev=None
for i in range(int(DUR*30)):
    c=i*hop; s=np.zeros(W); a=x[max(0,c-W//2):c+W//2]; s[:len(a)]=a
    m=np.abs(np.fft.rfft(s*win)); e=[np.sqrt((m[(F>=l)&(F<h)]**2).mean()) for l,h in((20,160),(160,2000),(2000,12000))]
    fl=0 if prev is None else np.maximum(np.log1p(m)-np.log1p(prev),0).mean(); prev=m; fr.append(e+[fl])
fr=np.array(fr); fr=np.clip(fr/np.percentile(fr,97,axis=0),0,1)
fr=np.c_[fr,np.clip(.5*fr[:,0]+.3*fr[:,1]+.2*fr[:,2],0,1)]
json.dump([[round(float(v),4) for v in r] for r in fr],open('features.json','w')); print(fr[:8].round(2), fr.mean(0))
