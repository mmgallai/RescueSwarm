import SwiftUI
import UniformTypeIdentifiers
import RescueSwarmCore

@main
@MainActor
struct RescueSwarmApp: App {
    @StateObject private var model = SessionModel()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task {
#if DEBUG && targetEnvironment(simulator)
                    await model.runSimulatorCheckIfRequested()
#endif
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .background && model.running {
                        model.stop("Session stopped when app entered background. Reopen and start again.")
                    }
                }
        }
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var model: SessionModel
    @StateObject private var discovery = SessionDiscovery()
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var importingTelemetry = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Batch test • on-device detection", systemImage: "testtube.2")
                    Text("Distribute images over local Wi-Fi. Workers find people with YOLO26n on the phone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Your role") {
                    Picker("Role", selection: $model.role) {
                        Text("Coordinator").tag("coordinator")
                        Text("Worker").tag("worker")
                    }.pickerStyle(.segmented)
                    if model.role == "worker" {
                        Picker("Detection pipeline", selection: $model.inferenceMode) {
                            ForEach(InferenceMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                        }
                        Text("Use the same mode on every worker in a comparison. The decision filter is experimental; phone speed and recall must be measured.")
                            .font(.footnote)
                        Button(discovery.state.searching ? "Refresh nearby sessions" : "Find nearby sessions") { discovery.start() }
                        if let problem = discovery.state.problem { Text(problem).foregroundStyle(.red) }
                        if discovery.state.searching && discovery.state.sessions.isEmpty {
                            Text("Searching… Start a coordinator on the same local Wi-Fi. You can also connect manually below.").font(.footnote)
                        }
                        ForEach(discovery.state.sessions) { session in
                            Button {
                                guard let endpoint = discovery.endpoint(for: session) else {
                                    model.status = "Session disappeared. Search again."; return
                                }
                                discovery.stop()
                                model.start(discoveredEndpoint: endpoint)
                            } label: {
                                Label("Join \(session.name)", systemImage: "wifi")
                            }
                        }
                        if discovery.state.searching { Button("Stop searching") { discovery.stop() } }
                        TextField("Coordinator IP address", text: $model.address)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    TextField("Port", text: $model.port).keyboardType(.numberPad)
                    if model.role == "coordinator" {
                        Stepper("Task timeout: \(Int(model.taskDeadline)) seconds", value: $model.taskDeadline, in: 30...300, step: 30)
                        TextField("Session name", text: $model.sessionName)
                        LabeledContent("Image", value: model.imageName)
                        Button("Choose images") { importing = true }
                        Button("Import telemetry JSON") { importingTelemetry = true }
                            .fileImporter(isPresented: $importingTelemetry, allowedContentTypes: [.json]) { result in
                                switch result {
                                case .success(let url): model.importTelemetry(url)
                                case .failure(let error): model.status = "Telemetry import failed: \(error.localizedDescription)"
                                }
                            }
                        Text(model.telemetryStatus).font(.footnote)
                        Picker("Scheduling", selection: $model.policy) {
                            Text("Next available").tag(TaskLedger.Policy.nextAvailable)
                            Text("Round robin").tag(TaskLedger.Policy.roundRobin)
                            Text("Single worker").tag(TaskLedger.Policy.single)
                        }
                        if model.policy != .single { Stepper("Wait for \(model.expectedWorkers) workers", value: $model.expectedWorkers, in: 1...8) }
                        Text("Workers can find this session nearby. If discovery is unavailable, share this iPhone’s Wi-Fi IP address from Settings.")
                            .font(.footnote)
                    }
                }.disabled(model.running || model.importing)
                Section("Session") {
                    Text(model.status).accessibilityLabel("Session status: \(model.status)")
                    LabeledContent("Connected workers", value: String(model.workerCount))
                    LabeledContent("Results", value: String(model.completed))
                    if model.role == "coordinator" { LabeledContent("Failed", value: String(model.failed)) }
                    if model.running { Button("Stop", role: .destructive) { model.stop() } }
                    else { Button(model.importing ? "Importing…" : "Start") { model.start() }.disabled(model.importing) }
                }
                if model.role == "coordinator" { TAKSettings(publisher: model.takPublisher) }
                Section("Candidate sightings") {
                    ForEach(model.sightings) { sighting in
                        VStack(alignment: .leading) {
                            Text("\(sighting.image_id) • person \(sighting.detection_index + 1)")
                            if let lat = sighting.latitude, let lon = sighting.longitude {
                                Text(String(format: "%.6f, %.6f", lat, lon)).textSelection(.enabled)
                                Text("Approximate location • flat ground • review required").font(.caption)
                            }
                            if let issue = sighting.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }
                Section("Saved coordinator runs") {
                    if let error = model.reportError { Text(error).foregroundStyle(.red) }
                    if model.savedReports.isEmpty { Text("No saved runs yet").foregroundStyle(.secondary) }
                    ForEach(model.savedReports) { report in
                        VStack(alignment: .leading) {
                            Text("\(report.policy) • \(report.results.count)/\(report.image_ids.count) results")
                            Text(report.state == "running" ? "Unfinished checkpoint" : report.state).font(.caption)
                            Text(report.started_at, style: .date).font(.caption)
                            Text("\(report.sightings?.count ?? 0) candidate sightings").font(.caption)
                            if let url = model.reportURL(report) { ShareLink("Export JSON report", item: url) }
                        }
                    }
                    Button("Refresh history") { model.refreshReports() }.disabled(model.running)
                }
                Section("Recent events") {
                    if model.logs.isEmpty { Text("No events yet").foregroundStyle(.secondary) }
                    ForEach(Array(model.logs.enumerated()), id: \.offset) { _, event in Text(event).font(.caption) }
                }
            }
            .navigationTitle("RescueSwarm")
            .onChange(of: model.role) { role in
                discovery.stop()
                if role != "coordinator" { model.takPublisher.disable() }
            }
            .onChange(of: model.running) { running in if running { discovery.stop() } }
            .onChange(of: scenePhase) { phase in if phase != .active { discovery.stop() } }
            .onDisappear { discovery.stop() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg, .png], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): model.importImages(urls)
                case .failure(let error): model.status = "Import failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
