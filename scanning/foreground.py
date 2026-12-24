"""Foreground segmentation shared by local and paired reconstruction."""
import json
import os
from pathlib import Path

import torch
from transformers import Sam2Config,Sam2Model,Sam2Processor,Sam2ImageProcessorFast
torch.set_num_threads(3)
class Segmenter:
 def __init__(self,device='mps'):
  self.device=device
  # The pinned SAM 2.1 video checkpoint includes the complete image
  # network. Fit each view independently, without video memory.
  folder=Path(os.environ.get('LOOK_ASSETS',Path(os.environ['LAB'])/'weights'))/'sam2'
  settings=json.loads((folder/'config.json').read_text())
  keys=('vision_config','prompt_encoder_config','mask_decoder_config','image_size','initializer_range')
  config=Sam2Config(**{key:settings[key] for key in keys if key in settings})
  model,info=Sam2Model.from_pretrained(folder,local_files_only=True,config=config,output_loading_info=True)
  if any(info.get(k) for k in ('missing_keys','mismatched_keys','error_msgs')):
   raise RuntimeError('Incomplete local SAM 2.1 image network')
  self.m=model.to(device).eval()
  self.p=Sam2Processor(Sam2ImageProcessorFast())
 @torch.inference_mode()
 def run(self,bgr,boxes,points=None,labels=None):
  kwargs={} if points is None else dict(input_points=[points],input_labels=[labels])
  a=self.p(images=bgr[:,:,::-1].copy(),input_boxes=[boxes],return_tensors='pt',**kwargs).to(self.device)
  r=self.m(**a,multimask_output=False)
  masks=self.p.post_process_masks(r.pred_masks.cpu(),a['original_sizes'].cpu())[0][:,0].numpy()
  return masks.astype('uint8')*255
