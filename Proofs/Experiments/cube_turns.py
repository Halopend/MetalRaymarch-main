"""Sorts turns of a cube level into the three kinds of Proofs/ThresholdProofs/Turn.lean.
python3 cube_turns.py"""

import itertools, math
def mul(a,b): return [[sum(a[i][k]*b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]
def T(a): return [list(r) for r in zip(*a)]
G=[]
for p in itertools.permutations(range(3)):
    for s in itertools.product((1,-1),repeat=3): G.append([[s[i] if p[i]==j else 0 for j in range(3)] for i in range(3)])
def inG(m): return all(min(abs(x),abs(abs(x)-1))<1e-9 for r in m for x in r)
def rot(ax,deg):
    n=math.sqrt(sum(a*a for a in ax)); x,y,z=(a/n for a in ax); c,s=math.cos(math.radians(deg)),math.sin(math.radians(deg)); C=1-c
    return [[c+x*x*C,x*y*C-z*s,x*z*C+y*s],[y*x*C+z*s,c+y*y*C,y*z*C-x*s],[z*x*C-y*s,z*y*C+x*s,c+z*z*C]]
def kind(Q,site):
    if inG(Q): return "free"
    stab=[h for h in G if all(abs(sum(h[i][j]*site[j] for j in range(3))-site[i])<1e-9 for i in range(3))]
    return "one region per site" if all(inG(mul(mul(T(Q),h),Q)) for h in stab) else "any turn"
print("group",len(G))
for name,site,axis in[("face site, about its axis",(1,0,0),(1,0,0)),("corner site, about its axis",(1,1,1),(1,1,1)),("edge site, about its axis",(1,1,0),(1,1,0)),("face site, tilted about y",(1,0,0),(0,1,0))]:
    r={}
    for d in range(0,361,5): r.setdefault(kind(rot(axis,d),site),[]).append(d)
    print(name,{k:(v if len(v)<14 else f"{len(v)} of 73 angles") for k,v in r.items()})
