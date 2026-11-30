"""Export the original 80-class YOLO26n to an isolated Android artifact directory.
Never train or overwrite the supplied checkpoint. Run in the existing ML environment.
"""
import argparse, hashlib, json, shutil
from pathlib import Path
import torch, ultralytics, onnx
from ultralytics import YOLO

def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()

if __name__ == '__main__':
    ap=argparse.ArgumentParser();ap.add_argument('checkpoint',type=Path);ap.add_argument('output',type=Path)
    a=ap.parse_args();a.output.mkdir(parents=True,exist_ok=True)
    target=a.output/'yolo26n.pt'
    if target.exists():raise SystemExit('Use a new output directory; preserve old artifacts')
    original=sha(a.checkpoint);shutil.copy2(a.checkpoint,target)
    torch.set_num_threads(2)
    model=YOLO(str(target));assert len(model.names)==80 and model.names[0]=='person'
    exported=Path(model.export(format='onnx',imgsz=1280,batch=1,dynamic=False,half=False,
        simplify=False,opset=17,nms=False,end2end=False,device='cpu'))
    graph=onnx.load(str(exported));onnx.checker.check_model(graph)
    assert sha(a.checkpoint)==original
    manifest={'source_sha256':original,'onnx_sha256':sha(exported),'ultralytics':ultralytics.__version__,
        'torch':torch.__version__,'onnx':onnx.__version__,'input_size':1280,'confidence':.25,'iou':.70,
        'head':'one-to-many; external class-aware NMS; person output only','opset':17,
        'output_shape':[d.dim_value for d in graph.graph.output[0].type.tensor_type.shape.dim],
        'note':'Independent FP32 ONNX export. Core ML/Android pixel and numeric parity must be measured, not assumed.'}
    assert manifest['output_shape']==[1,84,33600],manifest
    (a.output/'model.json').write_text(json.dumps(manifest,indent=2));print(json.dumps(manifest,indent=2))
