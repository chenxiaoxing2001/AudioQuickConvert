"""Pack the two verified Mac checkpoints in index order. Never unpickle model files."""
from pathlib import Path
import hashlib, re, os
import numpy as np

root=Path(__file__).resolve().parent.parent
models=root/'分离模型'
for index,source,folder,name in [
    ('InstV2','melband_roformer_inst_v2/melband_roformer_inst_v2.ckpt','伴奏分离模型','inst_v2.fp16.bin'),
    ('Karaoke','mel_band_roformer_karaoke_aufr33_viperx/mel_band_roformer_karaoke_aufr33_viperx_sdr_10.1956.ckpt','和声分离模型','karaoke.fp16.bin')]:
    spec=(root/'Source'/(index+'.h')).read_text()
    expected=re.search('checkpointHash\\[\\]="(.*?)"',spec).group(1)
    tensors=[(int(a),int(b)) for a,b in re.findall(r'{(\d+),(\d+)}',spec)]
    data=np.memmap(models/source,mode='r',dtype='uint8')
    if hashlib.sha256(data).hexdigest()!=expected:raise ValueError(source)
    target=models/'精简版'/folder/name
    target.parent.mkdir(parents=True,exist_ok=True)
    tmp=target.with_suffix('.tmp')
    h=hashlib.sha256()
    with tmp.open('xb') as f:
        for i,(start,size) in enumerate(tensors):
            # Preserve the two rotary frequency vectors in FP32 just as in the GPU path.
            v=data[start:start+size].view('<f4')
            x=v if i in (0,12) else v.astype('<f2')
            if not np.isfinite(x).all():raise ValueError(i)
            f.write(x);h.update(x)
    if target.exists() and hashlib.sha256(np.memmap(target,mode='r',dtype='uint8')).digest()!=h.digest():
        raise FileExistsError(target)
    os.replace(tmp,target)
    print(index,len(tensors),target.stat().st_size,h.hexdigest())
