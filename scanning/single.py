"""One-frame TripoSR baseline. No camera file goes to a provider."""
import os,sys
from pathlib import Path
import numpy as np
WEIGHTS=Path(os.environ.get('LOOK_ASSETS',Path(os.environ['LAB'])/'weights'))
import time,types,torch,trimesh
from skimage import measure
from omegaconf import OmegaConf
from PIL import Image
sys.path.insert(0,str(WEIGHTS/'code'))
# We supply masks separately and extract with skimage on the CPU.
sys.modules.setdefault('rembg',types.ModuleType('rembg'))
mc=types.ModuleType('torchmcubes');mc.marching_cubes=None
sys.modules.setdefault('torchmcubes',mc)
from tsr.system import TSR
import tsr.models.tokenizers.image as tokenizer
W=WEIGHTS/'tripo'
tokenizer.hf_hub_download=lambda **kwargs: str(W/'dino.json')
torch.set_num_threads(4)
def model():
 cfg=OmegaConf.load(W/'config.yaml');OmegaConf.resolve(cfg)
 module=TSR(cfg)
 values=torch.load(W/'model.ckpt',map_location='cpu',weights_only=True,mmap=True)
 print(module.load_state_dict(values))
 return module.to('mps').eval()
def cut(img,mask,fill=.83):
 b=np.where(mask>128)
 x0,x1,y0,y1=min(b[1]),max(b[1])+1,min(b[0]),max(b[0])+1
 d=int(max(x1-x0,y1-y0)/fill)
 bg=np.full((d,d,3),128,np.uint8)
 x=(d-(x1-x0))//2;y=(d-(y1-y0))//2
 bg[y:y+y1-y0,x:x+x1-x0]=np.where(mask[y0:y1,x0:x1,None]>128,img[y0:y1,x0:x1],128)
 return bg[:,:,::-1].copy()
@torch.inference_mode()
def generate(m,img,out,n=144,threshold=25):
 t0=time.time()
 z=m(img,'mps')[0]
 torch.mps.synchronize()
 t1=time.time()
 radius=m.renderer.cfg.radius
 def query(x,key):
  data=torch.from_numpy(np.ascontiguousarray(x,dtype=np.float32)).to('mps')
  return m.renderer.query_triplane(m.decoder,data,z)[key].cpu().numpy()
 grid=np.linspace(-radius,radius,n,dtype=np.float32)
 field=np.empty((n,n,n),np.float32)
 for i in range(0,n,4):
  pts=np.stack(np.meshgrid(grid[i:i+4],grid,grid,indexing='ij'),axis=-1)
  field[i:i+4]=query(pts.reshape(-1,3),'density_act').reshape(-1,n,n)
 if out is not None:print(out.stem,"field",np.nanmin(field),np.nanmax(field), 'encode',round(t1-t0,3),flush=True)
 v,f,_,_=measure.marching_cubes(field,threshold,allow_degenerate=False)
 v=v*2*radius/(n-1)-radius
 c=np.concatenate([query(chunk,'color') for chunk in np.array_split(v,1+len(v)//65536)])
 mesh=trimesh.Trimesh(vertices=v[:,[1,2,0]],faces=f,vertex_colors=c,process=False)
 if mesh.volume<0: mesh.invert()
 if out is None:return mesh
 mesh.export(out)
 print(out.name, len(v),len(f),mesh.extents, mesh.is_watertight, round(time.time()-t0,3),'seconds',flush=True)
 torch.mps.empty_cache()
