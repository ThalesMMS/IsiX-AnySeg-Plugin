"""Generate a local synthetic mask for the focused MLX parity test."""
import os
os.environ["MLX_ENABLE_TF32"] = "0"
from pathlib import Path
import sys
import numpy as np
from medsam2_mlx import MedSAM2RuntimeConfig, build_predictor

model, output = map(Path, sys.argv[1:])
y, x = np.indices((512,512))
disk = ((x-210)**2 + (y-283)**2 < 49**2)
gray = np.where(disk, 0.9, 0.1).astype(np.float32)
mean = np.array([.485,.456,.406],np.float32)[:,None,None]
std = np.array([.229,.224,.225],np.float32)[:,None,None]
images = ((gray-mean)/std)[None]
predictor = build_predictor(MedSAM2RuntimeConfig(checkpoint=model))
state = predictor.init_state(images, 512, 512, offload_video_to_cpu=True)
_, _, logits = predictor.add_new_points_or_box(state, 0, 1,
    points=np.array([[210,283]], np.float32), labels=np.array([1], np.int32))
mask = np.asarray(logits).reshape(512,512) > 0
assert mask[283,210] and not mask.all()
print("Reference foreground pixels", mask.sum())
mask.astype(np.uint8).tofile(output)
