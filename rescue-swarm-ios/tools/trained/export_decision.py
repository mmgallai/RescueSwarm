"""Export the frozen D90 epoch-1 scorer. No fitting or threshold calibration."""
import hashlib
import json
from pathlib import Path
import numpy as np
import torch
from torch import nn
from torchvision.models import mobilenet_v3_small
import coremltools as ct

ROOT = Path(__file__).resolve().parents[2]
SOURCE = Path(__file__).parent / 'checkpoints/d90-epoch01.pt'
SHA = '238ca7da8fb1c9c111b8f88b614bcbf4c86635fbfd4e952c436089a93124a1b9'


class EmptyFilter(nn.Module):
    def __init__(self):
        super().__init__()
        self.features = mobilenet_v3_small(weights=None).features[:9]
        self.head = nn.Sequential(nn.Linear(96, 32), nn.ReLU(), nn.Dropout(.1), nn.Linear(32, 1))

    def forward(self, x):
        f = self.features(x)
        return self.head(torch.cat([f.mean((2, 3)), f.amax((2, 3))], 1)).squeeze(1)


def main():
    assert hashlib.sha256(SOURCE.read_bytes()).hexdigest() == SHA
    model = EmptyFilter().eval()
    model.load_state_dict(torch.load(SOURCE, map_location='cpu', weights_only=True)['state'])
    torch.set_num_threads(2)
    torch.manual_seed(20261130)
    traced = torch.jit.trace(model, torch.zeros(1, 3, 224, 224))
    converted = ct.convert(traced, inputs=[ct.TensorType(name='pixels', shape=(1, 3, 224, 224), dtype=np.float32)],
        outputs=[ct.TensorType(name='score', dtype=np.float32)], convert_to='mlprogram',
        minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT32)
    output = ROOT / 'TestResults/trained-export'
    output.mkdir(parents=True, exist_ok=True)
    converted.save(str(output / 'DecisionD90.mlpackage'))
    runtime = ct.models.MLModel(str(output / 'DecisionD90.mlpackage'), compute_units=ct.ComputeUnit.CPU_ONLY)
    errors = []
    for _ in range(16):
        x = torch.randn(1, 3, 224, 224)
        with torch.inference_mode(): reference = float(model(x)[0])
        actual = float(runtime.predict({'pixels': x.numpy()})['score'].reshape(-1)[0])
        errors.append(abs(reference - actual))
    assert max(errors) < 1e-4, errors
    files = {str(p.relative_to(output)): hashlib.sha256(p.read_bytes()).hexdigest()
             for p in (output / 'DecisionD90.mlpackage').rglob('*') if p.is_file()}
    (output / 'export.json').write_text(json.dumps(dict(checkpoint_sha256=SHA,
        coreml_files=files, max_score_error=max(errors), cases=len(errors), precision='float32',
        preprocessing='normalized NCHW; quantized separable antialiased bicubic, black padding, ImageNet mean/std',
        cutoff=-2.9621854291687013), indent=2))


if __name__ == '__main__': main()
