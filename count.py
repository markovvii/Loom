import sys,zlib,os
frame=-1
for row in sys.stdin:
    if row.startswith('FRAME '):frame=int(row.split()[1])
    if frame in [48,49,50,51,60,61,62,75,92,115,116,140,159,165,196,239] and row.startswith(('FRAME','element ','ForEach ')): print(row.strip())