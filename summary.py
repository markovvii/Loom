import statistics as st,sys,re
from pathlib import Path
out={}
for i in range(1,21):
 for k in ('before','after'):
  s=(Path(sys.argv[1])/(k+'.'+str(i)+'.txt')).read_text()
  for l in s.splitlines():
   if 'SAMPLE ' not in l: continue
   n,c,*rest = l.split('SAMPLE ')[1].split()
   out.setdefault((n,c),{'before':[],'after':[]})[k].append(tuple(map(int,rest)))
print("20 pairs, p50 p95 max in ns per preparation, medians of batch averages, 80 frames x 96 batches, 96 warmup frames per run")
for kind,sides in out.items():
 print(*kind)
 for k,v in sides.items():
  assert len(v)==20 and len(set(t[:3] for t in v))==1
  print(k,'packet bytes/draw bytes/operations:',*v[0][:3], 'ns:',*(st.median(r) for r in list(zip(*v))[3:]),'global max',max(t[5] for t in v))
 print('lower median in',sum(a[3]<b[3] for a,b in zip(sides['after'],sides['before'])),'of 20')
