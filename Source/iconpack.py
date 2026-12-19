import struct,pathlib
data=b''
for name,sz in zip('icp4 icp5 icp6 ic07 ic08 ic09 ic10 ic11 ic12 ic13 ic14'.split(),[16,32,64,128,256,512,1024,32,64,256,512]):
    f=next(p for p in pathlib.Path('work/App.iconset').glob('*.png') if struct.unpack('>I',p.read_bytes()[16:20])[0]==sz)
    blob=f.read_bytes()
    data+=name.encode()+struct.pack('>I',len(blob)+8)+blob
pathlib.Path('Engines/App.icns').write_bytes(b'icns'+struct.pack('>I',len(data)+8)+data)
