# Trained-model device testing

For this handoff, use branch **`codex/trained-ios-models`**, [PR #6](https://github.com/mmgallai/RescueSwarm/pull/6).
In an existing checkout with your own changes saved:

```bash
git fetch origin
git switch codex/trained-ios-models
git pull --ff-only
```

This build includes three worker modes. Select the mode before connecting:

| Mode | Pipeline |
| --- | --- |
| Original YOLO | Original COCO YOLO26n, whole image at 1280, confidence 0.25 |
| Trained YOLO | Retained D85 YOLO26n, 16 crops, 10% margin on each side, 640 input |
| Trained YOLO + decision filter | D90 epoch-1 filter scores the 16 nonoverlapping patches at 224; retained regions run through the same D85 overlapping crops |

The filtered mode is selected initially for this experimental build. For a fair
comparison, first measure **trained YOLO**, then **trained YOLO + decision filter**
on exactly the same source images. Use the same mode on all workers in a run.
Models are included in the Xcode project; no export, server or download is needed
to build. Open `RescueSwarm.xcodeproj`, select your signing team and iPhone, build
and run. The original model is retained for comparison and rollback.

## Frozen selection

- YOLO checkpoint: D85 `mixed640/weights/best.pt`, SHA256
  `321b3164ad4c94005345bfd716997e2e5741d6dfb6687dabd156080e1cec47ae`.
  Later D90 fine-tuning did not improve corrected-validation recall at precision >=70%.
- Decision checkpoint: corrected-label D90 epoch 1, SHA256
  `238ca7da8fb1c9c111b8f88b614bcbf4c86635fbfd4e952c436089a93124a1b9`.
- Decision logit cutoff: **-2.9621854291687013**. Keep scores equal to or above
  the cutoff. These are not calibrated probabilities. Any decision error or
  nonfinite score keeps all regions, with a reason recorded in the report.
- YOLO final inclusive confidence: **0.2193603515625**; inference floor
  **0.21923828125**; per-crop and global NMS IoU **0.5**.
- Retained crops run in descending decision-score order. Boxes return to full
  upright-image coordinates; global NMS removes overlap duplicates. NMS ties
  retain original grid order. All results are sent after the whole image finishes.
- iOS runs crops sequentially to bound memory. This differs from the GB10 batch
  of 16. The decision model runs on the worker, not the coordinator: this build
  tests local compute savings and does **not** reduce image-transfer bytes.

The 247-image research validation (427 annotations) gave D85 317 true positives,
134 false positives and 110 misses. The filter skipped 598/3952 patches (15.13%)
while preserving those 317 detections in that GB10 experiment. It was **slower**:
47.25 ms versus 38.79 ms per image. These are reused validation results, not
guarantees for Core ML, iPhones, unseen images or rescue operations. Whole-image
2560 used the same checkpoint with a different, more costly inference recipe;
it is not the tested 16-region filtering pipeline adopted here.

## Evi's device checklist

1. Pull this branch/build on the Mac and install on each iPhone. Record commit,
   device model, iOS version, battery level and thermal state. Keep apps foreground.
   **For timing, use Product → Scheme → Edit Scheme → Run → Build Configuration:
   Release**, and disconnect the debugger after launching. Debug builds leave the
   Swift preprocessing loops unoptimized and are unsuitable for speed comparisons.
2. Put coordinator and workers on the same Wi-Fi. Use **120 seconds** task timeout
   for all modes initially. The coordinator still only coordinates; workers detect.
3. Choose the same corrected HERIDAL validation sample used in prior testing.
   The frozen list/hashes/labels are in `tools/parity/manifest.json`. Existing
   `tools/parity/compare.py` provisioning can retrieve the 32 photos. Do not use
   marked-up review images. These are validation images, not a new test set.
4. Run a small warmup, then at least three measured repeats per configuration:
   trained YOLO with one worker, filtered with one, then both modes with two workers.
   Alternate mode order and allow cooling. Use the same images and timeout.
5. Export every coordinator JSON report. Each trained result includes model hashes,
   pipeline mode, thresholds, patch execution order, scores, kept count, decision
   time, YOLO time, decode time, total worker processing time and any gate fallback.
   Report batch time, retries/failures, people found/missed, and differences in
   specific person identities between modes. Do not compare only total detections.
6. Disconnect one worker during a separate recovery run. Confirm reassignment and
   unique accepted task IDs. Test live iTAK receipt separately with valid telemetry.

From the repository root, download only the frozen 32-photo sample (standard
Python, no training dependencies):

```bash
python3 rescue-swarm-ios/tools/parity/compare.py provision --root ~/RescueSwarm-validation-32
```

Transfer those original JPG files to the coordinator iPhone's Files app and
choose them in RescueSwarm. Preserve `manifest.json` on the Mac for scoring.
If using a Python coordinator instead, set both task and run deadlines explicitly:

```bash
python3 scheduling-simulation/network.py coordinator --host 0.0.0.0 --workers 1 --images ~/RescueSwarm-validation-32 --task-timeout 120 --run-timeout 1800
```

The worker supplies its mode in each result; the Python coordinator does not
select it. Set the mode on the iPhone before joining. A Swift coordinator's exported
JSON preserves the detailed patch/stage metrics. The Python reference coordinator
also retains them in its full JSON results (its separate geolocation handoff omits
patch timings). Use a different `--output` path for each run to preserve evidence.

No battery saving claim follows from fewer crops alone. Device measurements are
required. A skipped image legitimately returns an empty success result; it is not
a failed task. Full-resolution decode is capped at 48 megapixels for this build.
Core ML/image decoding differences can move predictions near thresholds. Source
model hashes and export checks are in `tools/trained/model-manifest.json`.

## Automated evidence

The frozen 32-image corrected validation sample contains 53 annotated people.
Both pipelines used the same frozen YOLO settings, with no fitting or calibration:

| Mac runner | Trained YOLO TP / FP / FN | Filtered TP / FP / FN | Crops skipped | Additional people lost by filtering |
| --- | --- | --- | --- | --- |
| Apple Silicon | 30 / 26 / 23 | 30 / 26 / 23 | 62 / 512 (12.1%) | 0 |
| Intel | 29 / 25 / 24 | 29 / 25 / 24 | 61 / 512 (11.9%) | 0 |

The comparison checks matched annotation identities, not only equal counts.
Shared-RGB Swift versus PyTorch decision scores produced zero keep/skip disagreements
on both platforms; maximum score differences were 0.00207 (ARM) and 0.00141 (Intel).
The small cross-platform difference means exact historical recall is not guaranteed
on iPhone. These are reused validation images, not fresh test results.

- [ARM model export/preprocessing/32-image checks passed](https://github.com/mmgallai/RescueSwarm/actions/runs/46465574752).
- [Intel Release suite and 32-image checks passed](https://github.com/mmgallai/RescueSwarm/actions/runs/46468224905): 62 unit tests passed, 3 fixture-dependent skips, then the provisioned validation test passed separately.
- [Simulator end-to-end passed](https://github.com/mmgallai/RescueSwarm/actions/runs/46467618665): six scenarios, six accepted tasks each; trained and filtered workers, two workers and disconnect recovery. One simulator hosts separate sessions; this is not three physical devices.
- Independent counts, bounds, model hashes, patch choices and accepted-task identities
  were audited locally. Summaries are in `reports/trained-models-20261130/`.

These checks validate integration and output behavior. They do not establish an
iPhone speed or energy benefit. The original detector is still selectable.

`Trained model export and parity` checks PyTorch/Core ML scores, Swift bicubic
preprocessing, real trained inference and the frozen 32-image validation comparison.
`Simulator end-to-end` checks original, trained and filtered worker sessions,
including filtered disconnect recovery. These checks do not establish phone speed,
energy savings, exact historical recall or actual iTAK delivery.
