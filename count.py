from collections import Counter
import sys
a=Counter()
frame=0
for row in sys.stdin:
    if row.startswith('FRAME '):
        frame=int(row.split()[1])
    elif frame>=48:
        a[row.strip()]+=1
for row,i in a.most_common():
    print(f'{i/(frame-47):.3f} {row}')
