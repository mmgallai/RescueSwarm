"""Frozen tensor reference for testing the Swift preprocessing and model export."""
import json
import os
from pathlib import Path
import numpy as np
import torch
from torch.nn import functional as F
from export_decision import EmptyFilter, SOURCE


def prepare(rgb, rect):
    x, y, w, h = rect
    pixels = torch.tensor(rgb[y:y+h, x:x+w].copy()).permute(2, 0, 1)[None].float()
    scale = min(224 / w, 224 / h)
    rw, rh = max(1, round(w*scale)), max(1, round(h*scale))
    left, top = round((224-rw)/2), round((224-rh)/2)
    resized = F.interpolate(pixels, size=(h, rw), mode='bicubic', align_corners=False, antialias=True).clamp(0, 255).round()
    resized = F.interpolate(resized, size=(rh, rw), mode='bicubic', align_corners=False, antialias=True).clamp(0, 255).round()
    padded = F.pad(resized, (left, 224-rw-left, top, 224-rh-top))
    return (padded/255-torch.tensor([.485,.456,.406])[None,:,None,None])/torch.tensor([.229,.224,.225])[None,:,None,None]


def main():
    root = Path(os.environ.get('TRAINED_FIXTURES', 'TestResults/trained-fixtures'))
    root.mkdir(parents=True, exist_ok=True)
    model = EmptyFilter().eval()
    model.load_state_dict(torch.load(SOURCE, map_location='cpu', weights_only=True)['state'])
    rng = np.random.default_rng(20261130)
    rows = []
    for i, (w, h) in enumerate([(31,17),(224,224),(1000,750),(750,1000),(1001,751),(9,401),(400,9),(100,100)]):
        rgb = rng.integers(0,256,(h,w,3),dtype=np.uint8)
        if i == 7: rgb[:] = 0
        rect = [0,0,w,h] if i % 2 == 0 else [1,1,w-2,h-2]
        tensor = prepare(rgb, rect)
        with torch.inference_mode(): score = float(model(tensor)[0])
        (root/f'{i}.rgb').write_bytes(rgb.tobytes())
        (root/f'{i}.f32').write_bytes(tensor.numpy().astype('<f4').tobytes())
        rows.append(dict(id=str(i), width=w, height=h, rect=rect, score=score))
    (root/'fixtures.json').write_text(json.dumps(rows,indent=2))


if __name__ == '__main__': main()
