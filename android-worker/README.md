# Android worker for RescueSwarm

Worker-only native Android app for a Windows Python coordinator or the existing
Swift coordinator. No iPhone source or model changes. Android 9/API 28 or newer.
This is a foreground research prototype: keep the app visible. Leaving it closes
the connection so unfinished tasks can be reassigned. Reconnect with the Connect
button for another batch; there is no automatic background restart.

## Verified on 27 November 2026

- Debug APK built and signature verified; arm64 native runtime packaged.
- Six JVM protocol/geometry tests and 20 existing Python coordinator tests passed.
- Android API36 x86_64 emulator ran actual model inference, EXIF orientation and
  corrupt-image tests. Four bus-photo detections were returned.
- Existing Python coordinator accepted 12 tasks across single-worker, two-worker,
  disconnect/reassignment and two full-size aerial-photo smoke runs, with zero
  failed tasks. Two workers each completed two tasks; recovery recorded one requeue.
- Lint: zero errors, 13 warnings (dependency updates, localization and backup rules).
- Xiaomi hardware and mixed iPhone/Android Wi-Fi tests remain pending. Emulator
  system UI/launcher hang dialogs occurred; these timings are not reliable phone
  benchmarks. No actual Swift coordinator runtime test was possible on Windows.
- No tracked iPhone/coordinator files changed; no retraining or remote push.

Full evidence is in the Windows workspace at
`project_docs/android-worker-20261127/verification.json` and its `evidence` folder.

## Install and test with the Xiaomi

1. Install `app/build/outputs/apk/debug/app-debug.apk` using USB debugging and
   `adb -s PHONE_SERIAL install -r app/build/outputs/apk/debug/app-debug.apk`, or
   transfer the APK to the phone and approve installation from your file manager.
   The APK includes the model and needs no internet after installation.
2. Put Windows and both phones on the same trusted Wi-Fi. Find Windows' LAN IPv4
   address with `ipconfig`. Do not enter `127.0.0.1` on a physical phone.
3. Put the same original JPEG/PNG test photos in a small directory. Do not use
   the coordinator's default PPM fixture: Android's image decoder does not support it.
4. From the repository root start a one-worker baseline (replace paths/IP as needed):

```powershell
python scheduling-simulation/network.py coordinator --host 0.0.0.0 --port 8765 --workers 1 --policy single --images C:\RescueSwarm-testdata\smoke --task-timeout 60 --run-timeout 600 --output results/android-single.json
```

5. Open **RescueSwarm Worker**, wait for model readiness, enter the Windows IP
   and port 8765, then Connect. If Windows prompts, allow this Python listener on
   the trusted/private network. Do not disable the firewall globally.
6. Confirm accepted tasks in the coordinator JSON, not merely "result sent" on
   the phone. Test one ordinary photo, then the fixed 32-image HERIDAL batch.
7. Run the iPhone alone with identical images and coordinator settings. Then:

```powershell
python scheduling-simulation/network.py coordinator --host 0.0.0.0 --port 8765 --workers 2 --policy next_available --images C:\RescueSwarm-testdata\aerial32 --task-timeout 60 --run-timeout 600 --output results/iphone-xiaomi-two.json
```

Connect both phones. The batch waits for two distinct worker IDs. Use fresh output
names, at least three repeats per condition, and rotate the order of conditions.
Repeat with `--policy round_robin` if comparing scheduling. Disconnect one phone
mid-task and confirm retries and completion on the survivor in a separate run.
The worker uses a persistent random ID, SHA-256 payload checks, task/attempt IDs,
and independent one-second heartbeats during inference.

The existing Swift coordinator has a fixed 10-second task deadline. First measure
the Xiaomi's per-image time with Python's explicit 60-second setting. If it exceeds
10 seconds, Swift interoperability can time out despite correct protocol behavior.
Do not silently change Swift or reduce Android resolution to hide that limitation.

## What to measure

Save the raw JSON for every run, phone model/Android or iOS version, build/model
hash, image hashes, network, charging state and temperature. Compare batch time,
throughput, accepted/failed tasks, assignments/requeues, application bytes and
per-worker processing duration. Use each phone's solo baseline; Android runs CPU
ONNX Runtime while iPhone uses Core ML, so they are not equivalent processors.
This implementation does not measure energy or prove battery savings. USB
reverse/emulator timings are not Wi-Fi or physical-phone performance evidence.

`processing_ms` includes decode, resizing, inference and output conversion; it
excludes transfer and SHA-256 verification. Results include original upright image
dimensions, person boxes, confidence, synthetic=false, runtime, model hash, NMS
threshold and CPU thread count. Coordinator-specific schemas may omit extra keys.

## Model and output fidelity

Original 80-class YOLO26n, independent FP32 ONNX export, 1280 square RGB input,
gray-114 letterbox, person confidence >=0.25, one-to-many output and NMS IoU 0.70.
Two CPU inference threads. No training, quantization or decision-model filtering.
See `app/src/main/assets/model.json` for source/export hashes and versions.
Android ImageDecoder applies EXIF orientation; reported coordinates refer to the
upright original. Image dimensions over 30,000 per side are rejected and images
are decoded at target size to limit memory. Protocol payloads are limited to 16 MiB.

Android and Core ML outputs are **not guaranteed identical**: resize kernels,
precision and export graphs differ. Validate agreement before interpreting mixed
worker detection quality. A lower-res or accelerated variant would need a separate,
explicit experiment. No GPU/NPU acceleration is claimed for this CPU baseline.

## Build on Windows

Install Android Studio/JDK 17+, SDK platform 35 and build tools. Set `sdk.dir` in
untracked `local.properties` or `ANDROID_HOME`. Then:

```powershell
.\gradlew.bat testDebugUnitTest lintDebug assembleDebug assembleDebugAndroidTest
```

Gradle is pinned to 8.10.2, AGP 8.7.3, ONNX Runtime Android 1.20.0. The approved
model is committed with this app so a fresh checkout can build without GB10 access.
Its required SHA256 is
`4b7f35fc39dc5d59c51dd6b6e8028c04514a09dd8156985a8ef39084ad186db1`.
If restoring a damaged local copy, the backup is on GB10 at
`/home/mgallai/rescueswarm-vision/runs/android-export-20261127/yolo26n.onnx`
into `app/src/main/assets/yolo26n.onnx` using your own authorized SSH access.
`tools/export_model.py` documents the reproducible export; always use a new output
directory and preserve the original checkpoint. The app verifies the asset hash
before loading. Do not replace the manifest to bless an arbitrary model.

Smoke fixture source: https://raw.githubusercontent.com/ultralytics/assets/main/im/bus.jpg
Original SHA256: `c02019c4979c191eb739ddd944445ef408dad5679acab6fd520ef9d434bfbc63`.
The EXIF-6 test fixture is a derived re-encoded copy, only for orientation testing.

## Automated integration tests

Install both debug APKs on an emulator, then run:

```powershell
adb -s emulator-5554 shell am instrument -w -r -e class org.rescueswarm.worker.DeviceTest#actualModelDecodesPhotoAndRejectsGarbage org.rescueswarm.worker.test/androidx.test.runner.AndroidJUnitRunner
python tools/emulator_integration.py --adb C:\path\to\adb.exe --serial emulator-5554
```

The host integration script audits the **unchanged** Python coordinator's reports.
It checks real model results and interrupted-task reassignment, using adb reverse
on ephemeral ports. Two worker instances in one emulator are protocol tests, not
two physical phones. JVM tests cover fragmented/truncated framing, size limits,
hash mismatch, class/NMS/coordinate handling, heartbeat concurrency and inference
failures. Device tests cover actual ONNX inference, EXIF dimensions and bad images.

Use the existing corrected HERIDAL provisioner for aerial tests:

```powershell
python ..\rescue-swarm-ios\tools\parity\compare.py provision --root C:\RescueSwarm-testdata\heridal32
```

Use the downloaded originals directory, not labels/annotated previews. Do not
retrain or tune on these reused validation images.

The TCP protocol is unencrypted and unauthenticated, matching the existing app.
Use a trusted local network and non-sensitive test imagery. No telemetry or TAK
logic belongs in this worker; it returns detections to the coordinator.

References: [ONNX Runtime Java API](https://onnxruntime.ai/docs/get-started/with-java.html),
[Ultralytics export](https://docs.ultralytics.com/modes/export/).
