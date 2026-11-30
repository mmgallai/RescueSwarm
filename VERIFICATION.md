# Integration verification

Review date: 30 November 2026. This repository combines the Python coordinator,
Python detector/data tools, Swift coordinator/detector/geolocation, experimental
TAK publishing. Main targets iOS; the Android prototype is preserved on the
separate `codex/android-worker` branch. It is a research prototype, not a validated
rescue system. GitHub Actions records fresh build/test results per commit.

## Physical iPhone session reported on 25 November

The supplied Experiment Logs document reports one physical iPhone connected to a
Mac Python coordinator, then a Swift simulator coordinator. Phone model and iOS
version were not captured. The source ZIP and document were reviewed; the raw
device reports and relay implementation/logs were not included and remain on the
library Mac. These are reported results, not independently rerun device tests.

| Run | Accepted tasks | Batch seconds | Failed / retries |
| --- | ---: | ---: | --- |
| Python coordinator, bus photo | 1 | 0.313751 | 0 / 0 |
| Python coordinator, HERIDAL sample | 32 | 17.503696 | 0 / 0 |
| Swift simulator coordinator, bus photo | 1 | 0.092678 | 0 / 0 |
| Swift plus synthetic telemetry | 1 | 0.154990 | 0 / 0 |

The aerial sample has 53 corrected annotations: 8 matched, 1 unmatched detection,
45 missed, recall 15.09%, precision 88.89%. The unchanged bundled model uses a
whole 1280 input and confidence 0.25, not the fine-tuned/tiled research recipe.
Worker processing totaled about 2.32 seconds versus a 17.50-second batch. The
remaining time has not been attributed to transfer, hashing or scheduling through
separate measurements. Smoke timings with different warmup are not speedup evidence.

Four CoT events were generated using explicitly synthetic telemetry. The bus
photo provides no real geolocation ground truth. TLS connection and package import
were reported, but live receipt and iTAK marker rendering were not established.

## Merge review and repeatable checks

- `python -m pytest tests`: detector/data/message/geolocation tests; SAR-DAG
  fixture-dependent tests skip if the private local dataset is absent.
- `python -m unittest discover -s scheduling-simulation`: coordinator/scheduler tests.
- `python rescue-swarm-ios/tools/test_project.py`: five Xcode/protocol artifact checks.
- `swift test --package-path swift`: geolocation package tests on macOS.
- `swift test` in `rescue-swarm-ios`: app core tests, including the two new CoT tests.
- The Swift app workflow builds the actual iOS Simulator target, including the
  TLS publisher, which is not part of the Swift package's core-only tests.
- Simulator end-to-end workflow uses embedded worker sessions by default and
  records that limitation. It does not establish physical-device performance.

Evi's Python `detector_config` field was retained while resolving the shared
message schema. Aidan's corrected geolocation implementation was preserved.
The original iPhone detector remains available unchanged. The trained-model build
also bundles D85 YOLO and D90 decision filtering as selectable experimental modes;
see [the trained-model test guide](rescue-swarm-ios/TRAINED_MODELS.md). Historical
physical results above used only the original model, not these new modes.

## Remaining acceptance work

1. Retrieve raw Mac session reports and record the actual phone models/OS versions.
2. Compare one iPhone worker against two iPhone workers over Wi-Fi with identical
   images, settings and repeated runs.
3. Test physical worker loss and record transfer, wait and inference separately.
4. Complete the full aerial batch with the Swift coordinator and verify task deadlines on the actual iPhones.
5. Confirm live CoT receipt and marker count/coordinates in iTAK. Local TLS writes
   are not delivery acknowledgments. Current events expire 60 seconds after
   capture; historical imagery is skipped rather than silently re-timestamped.
6. Validate geolocation with calibrated telemetry and independent target locations.
   Energy, thermal behavior and multi-phone speedup have not been established.

TAK delivery status is currently in-memory UI state, not durable per-marker audit
history. Pending events do not survive process termination. No image attachments,
durable queue resume, secure worker pairing or production background execution
are claimed. Missing SAR-DAG label files are currently treated as empty by the
dataset loader; check label completeness before interpreting dataset accuracy.
