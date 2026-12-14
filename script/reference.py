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

# Move the inner target away from the seed coordinate. Each direction
# outlasts the six spatial history slots. Use integer pixels for DICOM replay.
frames = []
for i in range(-9, 10):
    outer = ((x-246)/85)**2 + ((y-251)/120)**2 <= 1
    small = (x-280-3*i)**2 + (y-240)**2 <= 26**2 - (2*i)**2
    noise = np.random.default_rng(200+i).normal(0, 25, x.shape)
    frames.append(np.rint(np.where(small, 380, np.where(outer, 700, 220))+noise).astype('<i2'))
stack = np.stack(frames)
stack.tofile(output.with_name("volume.i16"))
images = (stack.astype(np.float32)[:, None] / 1000 - mean) / std
masks = np.zeros_like(stack, dtype=np.uint8)
for reverse in (False, True):
    state = predictor.init_state(images, 512, 512, offload_video_to_cpu=True)
    predictor.add_new_points_or_box(state, 9, 1,
        points=np.array([[262,240],[274,240],[286,240],[298,240],[231,240]], np.float32),
        labels=np.array([1,1,1,1,0], np.int32), box=np.array([258,218,302,262], np.float32))
    for index, _, logits in predictor.propagate_in_video(state, start_frame_idx=9, reverse=reverse):
        masks[index] = np.asarray(logits).reshape(512,512) > 0
assert masks.any((1,2)).all() and not masks[9,240,231]
print("Reference volume", masks.sum((1,2)).tolist())
masks.tofile(output.with_name("volume.mask"))
