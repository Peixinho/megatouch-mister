"""Overwrite a file in the root directory of an ISO 9660 CD image (2048-byte sectors), in place.

Usage: python3 -I iso_replace_file.py IMG NAME NEWFILE
  e.g. iso_replace_file.py super5000_r5i_fixed.bin NAME.DAT NAME_fixed.DAT
The new data must fit in the sectors the old file occupies; the size is updated in every volume
descriptor's directory (ISO 9660 and Joliet). Work on a copy.
"""
import struct,sys
img,name,new=sys.argv[1],sys.argv[2].upper(),open(sys.argv[3],'rb').read()
f=open(img,'r+b')
def sec(n): f.seek(n*2048); return bytearray(f.read(2048))
for vd in range(16,32):
    v=sec(vd)
    if v[0]==255: break
    if v[1:6]!=b'CD001' or v[0] not in (1,2): continue
    enc=(lambda s:s.encode('utf-16-be')) if v[0]==2 else (lambda s:s.encode())
    rext,rlen=struct.unpack('<I',v[158:162])[0],struct.unpack('<I',v[166:170])[0]
    for s in range(rlen//2048):
        d=sec(rext+s); i=0
        while i<2048 and d[i]:
            L=d[i]; e=d[i:i+L]
            if bytes(e[33:33+e[32]]) in (enc(name+';1'), enc(name)):
                ext,size=struct.unpack('<I',e[2:6])[0],struct.unpack('<I',e[10:14])[0]
                assert -(-len(new)//2048) <= -(-size//2048), 'does not fit'
                d[i+10:i+18]=struct.pack('<I',len(new))+struct.pack('>I',len(new))
                f.seek((rext+s)*2048); f.write(d)
                f.seek(ext*2048); f.write(new+b'\0'*(-len(new)%2048))
                print('replaced',name,'vd',vd,'old size',size,'new',len(new))
            i+=L
