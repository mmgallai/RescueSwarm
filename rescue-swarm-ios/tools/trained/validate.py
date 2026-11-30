"""Audit actual Swift pipelines on the frozen 32-image corrected validation sample.
No calibration, training, or test-set use. Shared RGB isolates gate runtime parity.
"""
import json
import os
from pathlib import Path
import sys
import numpy as np
import torch
from export_decision import EmptyFilter, SOURCE
from make_fixtures import prepare

ROOT = Path(os.environ['TRAINED_VALIDATION'])
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'parity'))
import compare


def provision():
    compare.provision(ROOT)


def audit():
    manifest = json.loads((ROOT/'manifest.json').read_text())
    truth = {r['id']: r for r in manifest['images']}
    results = json.loads((ROOT/'swift-pipelines.json').read_text())
    assert len(results) == len(truth) == 32
    model = EmptyFilter().eval()
    model.load_state_dict(torch.load(SOURCE, map_location='cpu', weights_only=True)['state'])
    records, score_errors, disagreements = [], [], []
    totals = {mode: dict(tp=0,fp=0,fn=0) for mode in ['trained','filtered']}
    skipped = lost = gained = 0
    for r in results:
        source = truth[r['id']]
        w,h = source['width'],source['height']
        data = np.fromfile(ROOT/(r['id']+'.rgb'),dtype=np.uint8).reshape(h,w,3)
        tensors = [prepare(data,[i*w//4,j*h//4,(i+1)*w//4-i*w//4,(j+1)*h//4-j*h//4]) for j in range(4) for i in range(4)]
        with torch.inference_mode(): scores = model(torch.cat(tensors)).numpy().tolist()
        filtered = r['filtered']; metrics = filtered['pipeline_metrics']
        assert filtered['status'] == r['trained']['status'] == 'success'
        assert not metrics.get('decision_fallback'), metrics
        actual = metrics['decision_scores']
        errors = [abs(a-b) for a,b in zip(actual,scores)]
        score_errors += errors
        cutoff = -2.9621854291687013
        mismatch = [i for i,(a,b) in enumerate(zip(actual,scores)) if (a >= cutoff) != (b >= cutoff)]
        if mismatch: disagreements.append(dict(id=r['id'],patches=mismatch))
        skipped += 16-len(metrics['kept_patches'])
        matched = {}
        for mode in totals:
            used=set();fp=0
            ds=r[mode]['detections']
            for d in sorted(ds,key=lambda d:-d['confidence']):
                score,j=max(((compare.iou(d['box_xyxy'],b),j) for j,b in enumerate(source['boxes']) if j not in used),default=(0,-1))
                if score >= .5: used.add(j)
                else: fp+=1
            matched[mode]=used
            for key,value in dict(tp=len(used),fp=fp,fn=len(source['boxes'])-len(used)).items(): totals[mode][key]+=value
        lost += len(matched['trained']-matched['filtered']);gained+=len(matched['filtered']-matched['trained'])
        records.append(dict(id=r['id'],max_score_error=max(errors),skipped=16-len(metrics['kept_patches']),
            lost_annotation_indices=sorted(matched['trained']-matched['filtered']),gained_annotation_indices=sorted(matched['filtered']-matched['trained'])))
    for counts in totals.values():
        counts['recall']=counts['tp']/max(1,counts['tp']+counts['fn'])
        counts['precision']=counts['tp']/max(1,counts['tp']+counts['fp'])
    report=dict(images=len(results),annotations=sum(len(r['boxes']) for r in truth.values()),metrics=totals,
        skipped_patches=skipped,total_patches=16*len(results),lost_baseline_people=lost,gained_people=gained,
        max_score_error=max(score_errors),gate_disagreements=disagreements,images_audit=records,
        limitations=['Reused 32-image corrected validation subset, not independent generalization.',
            'Native Swift decode/resize; historical GB10 inference is not bit-identical.',
            'Sequential Core ML crops on macOS; no iPhone time, energy or speedup claim.'])
    (ROOT/'audit.json').write_text(json.dumps(report,indent=2))
    print(json.dumps(report,indent=2))
    assert max(score_errors) < .01, 'Gate preprocessing/runtime drift'
    assert not disagreements, 'Core ML/PyTorch gate threshold disagreement'
    # Remove only generated shared-pixel audit buffers, not source images.
    for r in results: (ROOT/(r['id']+'.rgb')).unlink()


if __name__=='__main__': {'prepare':provision,'audit':audit}[sys.argv[1]]()
