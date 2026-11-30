# Coordinator, detector and geolocation integration

The `codex/swift-integration` branch combines Mohamed's Swift coordinator,
Evi's bundled Core ML YOLO26n worker and Aidan's Swift geolocation package.

## Run a session

1. Open `rescue-swarm-ios/RescueSwarm.xcodeproj` in Xcode from this repository.
   Keep the sibling `swift` directory alongside it for the package dependency.
2. Build and install on two iPhones. Connect both to the same local Wi-Fi.
3. On the coordinator choose images, then **Import telemetry JSON**. Verify the
   number of matched images. The SHA256 is of the original JPEG/PNG file bytes,
   before import renames it. Duplicate source filenames are handled by content hash.
4. Select Single worker, start the coordinator, and join from the worker phone.
5. Candidate sightings show estimated coordinates or the reason a location could
   not be computed. Export the saved JSON report to inspect boxes, metadata,
   timestamps, per-detection IDs and generated CoT XML.
6. Repeat with three phones, selecting two workers and Next available. Disconnect
   a worker while processing and confirm reassignment and one accepted result per task.

Telemetry may cover part of a batch. Images without matching metadata still
produce detections, with a missing-telemetry issue for each sighting. Selecting
a new image batch clears previous metadata. Failed telemetry imports retain the
previous metadata. Reports saved before this integration remain readable.

## Telemetry JSON

Supply real values from the image's camera record. The shape below is illustrative.
Replace the hash and every measurement before using it with a real photograph.

```json
{
  "schema_version": 1,
  "images": [{
    "image_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "width": 4000,
    "height": 3000,
    "captured_at": "2026-11-21T12:00:00Z",
    "latitude": 42.0,
    "longitude": -76.0,
    "altitude_agl_m": 50.0,
    "horizontal_fov_deg": 70.0,
    "vertical_fov_deg": 55.0,
    "camera_heading_deg": 0.0,
    "camera_pitch_deg": -90.0,
    "camera_roll_deg": 0.0
  }]
}
```

Dimensions, FOV and heading describe the upright decoded image. The metadata
producer must account for any EXIF rotation or preprocessing. AGL means height
above the ground directly beneath the camera. Heading is clockwise from north.
This integration supports nadir pitch -90 and roll 0, flat ground and box
bottom-center anchoring. Tilted images receive an explicit unsupported-angle
issue. Optional `ground_hae_m` supplies ground elevation above the ellipsoid.
See `../GEOLOCATION.md` for geometry and height assumptions.

Each sighting gets a run/task/detection ID that survives retry and report reload.
Different images can represent the same person and require later tracking.
The report preserves capture time and computes the CoT event expiry from that
capture time. It saves CoT XML for each located sighting.

## Live iTAK delivery through TAK Server

1. Use an authorized TAK Server TLS streaming endpoint and enroll iTAK on the
   physical phone with a separate client identity in a group that can receive
   the coordinator's markers.
2. In the RescueSwarm coordinator's **TAK Server** section, enter the hostname
   from the server certificate and its TLS streaming port (commonly 8089).
   Choose the coordinator's client PKCS#12 file and enter its password in the
   app. For a private PKI, select the trusted root CA certificate in DER
   format. Use the system trust store for a publicly trusted server.
3. Enable live publishing and wait for the TLS connection status. The app
   checks the server certificate and hostname and authenticates with the client
   identity. Use a listener configured for certificate authentication and legacy
   CoT XML streaming. The app does not save the selected credentials or password
   into reports or settings.
4. Run a coordinator batch with hash-matched, current camera telemetry. Accepted
   results are saved before eligible sightings are queued for publishing. Missing,
   invalid and expired CoT events are skipped. Each retry reuses the same CoT UID.
   The stream reconnects up to twice after a failure and only retains pending
   events while the app is open. CoT expiry is currently 60 seconds after capture.
5. Confirm the matching UID and coordinates in iTAK. The app's submitted count
   reflects successful local TLS writes. Confirm routing and rendering in the
   receiving app. To use one physical phone and the simulator, first complete
   inference with RescueSwarm in the foreground, then open iTAK on the phone
   while the test markers are still current.

For an isolated test group, use a fresh timestamp and clearly marked synthetic
camera metadata to verify the transport and map display. Use real, calibrated
telemetry for any field accuracy test.

## Verification

Run `python tools/test_project.py -v`, `swift test`, and
`bash tools/test_on_mac.sh` from `rescue-swarm-ios`. Run `swift test` in `swift`
for the geolocation package. GitHub Actions executes the Mac tests and unsigned
iOS Simulator build. Actual signing, file pickers, permission prompts, physical
phone networking and interactive review require the two/three-phone session above.

The detector parity test requires Evi's SAR-DAG fixture and is skipped when that
external dataset is absent. The bundled app model retains its existing detector
configuration. Training research results must be evaluated separately before
choosing a new app model.

### Automated simulator sessions

The `Simulator end-to-end` workflow builds a Debug app. Its default mode runs one
iOS Simulator containing three independent SessionModel instances: one coordinator
and two workers, communicating over actual TCP. It exercises next-available and
round-robin scheduling, then closes a worker's connection after it receives a task
to check reassignment. The driver uses the normal SessionModel, TCP transport and bundled
Core ML detector. Its launch hook and fault injection are compiled only for Debug
simulator builds, never physical devices or Release builds.

Each session processes six copies of a SHA256-verified public Ultralytics example
photo. Camera metadata is **synthetic**, to test the geolocation connection and
saved CoT, not geographic accuracy. Assertions check unique accepted tasks, real
detector results, participation, retry counts, per-detection sightings and CoT
coordinates. Reports and driver state are uploaded as workflow artifacts.
This does not exercise file-picker gestures, Bonjour discovery or actual Wi-Fi.
The default mode also does not test process isolation or separate simulator devices.
Both the macOS 26 ARM and macOS 15 Intel CI attempts timed out booting the second
simulator. The three-device mode remains available through workflow dispatch with
`separate_simulators=true`, or by omitting `--embedded-workers` below. In that mode
the driver terminates a worker process rather than closing its connection.

To run on a Mac, build with `-configuration Debug`,
`SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG` and an iOS Simulator destination, then:

```sh
python3 tools/simulator_e2e.py --app DerivedData/Build/Products/Debug-iphonesimulator/RescueSwarm.app --embedded-workers
```

The separate SAR-DAG parity test needs all 227 photo paths in
`Tests/RescueSwarmCoreTests/Fixtures/sardag-reference.json`. Set `SARDAG_ROOT` to
their `drone_data` directory and run:

```sh
REQUIRE_SARDAG=1 SARDAG_ROOT=/absolute/path/to/drone_data swift test --filter SarDagParityTests
```

Its saved Python reference uses the exported Core ML model with Python image
preprocessing; it is not a fresh PyTorch-versus-Core-ML export comparison. A skipped
test is not a pass. The dataset must be provisioned separately from the code.

### Verified results — 21 November 2026

Code commit `d498a39`, [CI run 44938613239](https://github.com/mmgallai/RescueSwarm/actions/runs/44938613239):

| Single-simulator TCP scenario | Completed tasks | Workers returning results | Reassignments |
| --- | --- | --- | --- |
| Next available | 6/6 | 2 (3 each) | 0 |
| Round robin | 6/6 | 2 (3 each) | 0 |
| Worker connection lost during a task | 6/6 | 1 surviving worker | 1 |

No duplicate accepted tasks or sighting IDs. Every case saved 24 geolocated
observations: four detected people repeated across six copies of the same photo,
not 24 distinct people. Downloaded reports were independently checked for result
identity, detector configuration, telemetry, coordinates, CoT and retries. The
synthetic camera metadata is only a plumbing test. These are not phone benchmarks.

Separate simulator processes remain unverified due to the second-device boot
timeouts. SAR-DAG parity remains unverified: the reference JSON exists, but none of
its required photos were found in the project, GB10 home/project backups or local
Downloads. GB10's WiSARD and HERIDAL archives are different datasets.
