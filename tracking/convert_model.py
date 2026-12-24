import numpy as np
import torch,coremltools as ct
from transformers import SegformerConfig,SegformerForSemanticSegmentation
torch.set_num_threads(2)
class Eye(torch.nn.Module):
 def __init__(self):
  super().__init__()
  self.hf_model=SegformerForSemanticSegmentation(SegformerConfig(num_labels=2,decoder_hidden_size=256))
 def forward(self,grey):
  rgb=(grey-torch.tensor([.485,.456,.406]).view(1,3,1,1))/torch.tensor([.229,.224,.225]).view(1,3,1,1)
  logits=self.hf_model(pixel_values=rgb).logits
  return torch.sigmoid(torch.nn.functional.interpolate(logits,size=(112,112), mode='bilinear',align_corners=False))
model=Eye().eval()
model.load_state_dict(torch.load('meyelens/models/meye_default.pt',map_location='cpu',weights_only=True)['model_state'])
x=torch.rand(1,1,224,224)
with torch.no_grad():
 traced=torch.jit.trace(model,x,check_trace=False)
 ml=ct.convert(traced, inputs=[ct.TensorType(name='grey',shape=x.shape,dtype=np.float32)],outputs=[ct.TensorType(name='masks',dtype=np.float32)],minimum_deployment_target=ct.target.macOS13)
 ml.save("Pupil.mlpackage")
 import numpy as np
 print(abs(ml.predict({'grey':x.numpy()})['masks']-model(x).numpy()).max())
