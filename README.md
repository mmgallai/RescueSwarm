# RescueSwarm

Distributed smartphone computing for drone-based search and rescue over local Wi-Fi.
A Swift coordinator assigns images, collects detections, reassigns unfinished tasks
after worker loss, and estimates sighting locations for iTAK.

**Workflow:** recorded drone images → coordinator → iPhone workers → detections →
estimated GPS → TAK server → rescuer review.

## Run the iPhone app

Requires a Mac with Xcode and iPhones running iOS 16 or later. A Mac iPhone
Simulator can coordinate one or two physical iPhone workers. A phone coordinator
requires an additional device. Download the code and test photos before offline use.

```bash
git clone --branch main https://github.com/mmgallai/RescueSwarm.git
cd RescueSwarm
python3 rescue-swarm-ios/tools/parity/compare.py provision --root ~/RescueSwarm-validation-32
open rescue-swarm-ios/RescueSwarm.xcodeproj
```

Provisioning downloads 32 hash-verified HERIDAL photos with 53 corrected person
annotations. Keep the whole repository together for its Swift package dependencies.

1. In Xcode, select the **RescueSwarm** scheme and a signing Team for each physical
   device. Enable Developer Mode and trust the Mac if prompted. Use **Release**
   for timing tests, install the app, then launch it from the phone's Home Screen.
2. Connect all devices to the same local Wi-Fi or hotspot, allow **Local Network**
   access, and keep RescueSwarm in the foreground.
3. On the coordinator, choose the JPEGs, select **Next available**, set **Wait for**
   the intended worker count, and start on port **8765**. For a simulator
   coordinator, make the JPEGs available in its Files app for import.
4. On each worker, select **Trained YOLO (16 crops)**, then **Find nearby sessions**
   and **Join**. If discovery fails, enter the coordinator's Wi-Fi IP and port.
   For a simulator coordinator, use the Mac's LAN IP. Wi-Fi client isolation or a
   firewall can prevent connections.
5. Confirm **32 completed, 0 failed**, then **Export JSON report** on the coordinator.
   Completion counts describe processed images; evaluate boxes against labels to
   measure people found.

Bundled models are original YOLO26n, trained **D85 YOLO26n** (16 overlapping crops
at 640 pixels), and **D90 decision filtering** to skip/rank regions. Exporting is
optional; the Python export script targets the original model.

## Compare performance

Keep photos, pipeline, network and coordinator fixed when comparing one versus two
workers. For filtering, compare **Trained YOLO (16 crops)** with **Trained YOLO +
decision filter** on the same phone. Warm up, repeat three times and export each run.
Record device/build/charging conditions, batch time (excluding worker wait),
failures, skipped crops and people matched to labels. Test recovery by disconnecting
one of two workers mid-task.

## Recorded results

Latest summary, 2 December 2026, from supplied device reports/screenshots and
audited server experiments. Raw December phone reports remain on the test Mac.

| Experiment | Result |
| --- | --- |
| One versus two physical workers, 32 images, one hotspot trial | About **6 s → 3 s**; both found **29/53** labeled people, with 28 false alarms |
| Optimized filter on one iPhone, 32 images, final charging pair on 1 December | **20.13 s** trained YOLO alone versus **22.15 s** filtered; **62/512 crops skipped (12.1%)**; both found the same **30/53** people, with 26 false alarms |
| Raw versus trained YOLO on 247 corrected HERIDAL validation images, same tiled method | **66 → 317 of 427** people found; recall **15.46% → 74.24%**, precision **70.21% → 70.29%**, using separately calibrated cutoffs |
| iTAK delivery | Test markers and shared-marker notifications demonstrated; separate GeoChat receipt still needs device verification |

Phone comparisons are preliminary single trials. Conservative filtering added
about 10% to phone batch time. Battery savings, real GPS accuracy and live drone
ingestion remain unverified. Validation was reused for model/threshold selection;
fresh-site evaluation is still needed. Misses and false alarms require human review.

## Geolocation and iTAK

Import hash-matched **telemetry JSON** on the coordinator to obtain estimated
locations. Detection works without telemetry. The current app assumes a
downward-facing camera, flat ground and altitude above ground.

Configure the **TAK Server** endpoint, client PKCS#12 identity and trusted CA.
Enroll iTAK with its own identity in a compatible group, enable live publishing,
and verify receipt on the phone. Events expire **60 seconds after capture**.
Transport demos with recorded images need clearly labeled synthetic current
telemetry. Location accuracy tests require real calibrated telemetry.

See [integration and telemetry format](rescue-swarm-ios/INTEGRATION.md) and
[geolocation details](GEOLOCATION.md). Their dated verification sections and
[VERIFICATION.md](VERIFICATION.md) document earlier milestones; the summary above
records the latest reported outcomes.

## Data

- **WiSARD and HERIDAL** supplied main training/evaluation imagery, including
  manually corrected labels. Training images were kept separate from validation.
- **NOMAD** was used in earlier decision-model experiments involving difficult cases.
- **SAR-DAG** supports detector integration and geolocation experiments. For its
  Python loader, download the archive from the
  [dataset page](https://repository.inf.uniri.hr/object/infri:1071), then run
  `python scripts/prepare_dataset.py /path/to/downloaded.zip`.
  Full datasets are provisioned separately.

## Python tools and automated checks

Python 3.10+ is required. From the repository root on macOS/Linux:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e ".[dev]"
python -m pytest tests
python -m unittest discover -s scheduling-simulation
python rescue-swarm-ios/tools/test_project.py
```

On Windows, use `python -m venv .venv` and
`.venv\Scripts\python.exe` for subsequent commands instead of activating the
macOS/Linux environment.

After provisioning SAR-DAG, run `python scripts/run_local.py --flight vinograd`.
The Python detector defaults to original `yolo26n.pt` and downloads weights on
first use. It does not automatically select the app's trained pipeline.

To use a Python coordinator and real Python detector worker, run these in separate
terminals. Replace the folder and IP with your own values; use a unique ID for
each worker and match `--workers` to the intended count.

```bash
python scheduling-simulation/network.py coordinator --host 0.0.0.0 --port 8765 --workers 1 --images /path/to/images --task-timeout 120
python scripts/tcp_worker.py --host COORDINATOR_IP --port 8765 --worker-id laptop-1
```

On the Mac, run Swift tests and the simulator build:

```bash
bash rescue-swarm-ios/tools/test_on_mac.sh
swift test --package-path swift
```

Dataset-dependent tests may skip when their fixtures are absent. Check the
[GitHub Actions results](https://github.com/mmgallai/RescueSwarm/actions) for build
and simulator checks. Worker TCP transport requires a trusted local network.

## Team and platform

Mohamed built coordination/scheduling and led decision-model experiments. Evi
built detector/data and worker integration. Aidan built geolocation/TAK integration.
The team collaborated on integration and testing.

Main targets iOS. The Android prototype remains on
[codex/android-worker](https://github.com/mmgallai/RescueSwarm/tree/codex/android-worker).
