# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# strip.py FRAMEDIR OUTDIR NAME... : NAME_00.png.. -> OUTDIR/NAME.png (frames side by side)
import zlib,struct,sys
def read(p):
    d=open(p,'rb').read(); i=8; idat=b''
    while i<len(d):
        n=struct.unpack('>I',d[i:i+4])[0]; t=d[i+4:i+8]
        if t==b'IHDR': w,h,bd,ct=struct.unpack('>IIBB',d[i+8:i+18])
        if t==b'IDAT': idat+=d[i+8:i+8+n]
        i+=12+n
    raw=zlib.decompress(idat); bpp=4*bd//8; s=w*bpp; rows=[]; prev=bytearray(s); k=0
    for y in range(h):
        f=raw[k]; line=bytearray(raw[k+1:k+1+s]); k+=s+1
        for x in range(s):
            a=line[x-bpp] if x>=bpp else 0; b=prev[x]; c=prev[x-bpp] if x>=bpp else 0
            if f==1: line[x]=(line[x]+a)&255
            elif f==2: line[x]=(line[x]+b)&255
            elif f==3: line[x]=(line[x]+(a+b)//2)&255
            elif f==4:
                q=a+b-c; pa,pb,pc=abs(q-a),abs(q-b),abs(q-c)
                line[x]=(line[x]+(a if pa<=pb and pa<=pc else b if pb<=pc else c))&255
        rows.append(line); prev=line
    return w,h,bpp,rows

indir, outdir = sys.argv[1], sys.argv[2]
for n in sys.argv[3:]:
    ims=[read('%s/%s_%02d.png'%(indir,n,i)) for i in range(24)]
    w,h,_,_=ims[0]; out=bytearray()
    for y in range(h):
        out.append(0)
        for _,_,b,rows in ims:
            r=rows[y]
            out+=r if b==4 else bytes(r[i] for i in range(0,len(r),2))
    ch=lambda t,d: struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d))
    open('%s/%s.png'%(outdir,n),'wb').write(b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w*24,h,8,6,0,0,0))+ch(b'IDAT',zlib.compress(bytes(out),9))+ch(b'IEND',b''))
