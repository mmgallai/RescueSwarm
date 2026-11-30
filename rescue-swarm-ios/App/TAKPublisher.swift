import Network
import Security
import SwiftUI
import UniformTypeIdentifiers
import RescueSwarmCore

/// Publishes accepted, located sightings on a mutually authenticated TAK XML stream.
@MainActor
final class TAKPublisher: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var status = "Disabled"
    @Published private(set) var submitted = 0
    @Published private(set) var chatsSubmitted = 0
    @Published var chatAlerts = true
    @Published private(set) var skipped = 0
    @Published private(set) var unconfirmed = 0

    private var connection: NWConnection?
    private var makeConnection: (() -> NWConnection)?
    private var reconnect: Task<Void, Never>?
    private var reconnects = 0
    private var timeout: Task<Void, Never>?
    private var ready = false
    private var outbox = TAKOutbox()
    private let senderUID: String = {
        let key = "RescueSwarm.TAKSenderUID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let value = "RescueSwarm-" + UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }()

    func enable(host: String, port: String, identityURL: URL, password: String, caURL: URL?) {
        guard !enabled else { return }
        do {
            let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  !host.contains("/"), let number = UInt16(port), number > 0,
                  let endpointPort = NWEndpoint.Port(rawValue: number) else {
                throw SetupError.invalidAddress
            }

            let identityData = try Self.readCredential(identityURL)
            var items: CFArray?
            let result = SecPKCS12Import(identityData as CFData,
                [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
            guard result == errSecSuccess, let entries = items as? [[String: Any]],
                  entries.count == 1, let value = entries[0][kSecImportItemIdentity as String],
                  CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
                throw SetupError.invalidIdentity(result)
            }
            let identity = value as! SecIdentity
            let chain = entries[0][kSecImportItemCertChain as String] as? [SecCertificate] ?? []
            let localIdentity = chain.isEmpty ? sec_identity_create(identity)
                : sec_identity_create_with_certificates(identity, chain as CFArray)
            guard let localIdentity else {
                throw SetupError.invalidIdentity(errSecParam)
            }

            let root: SecCertificate?
            if let caURL {
                let bytes = try Self.readCredential(caURL)
                guard let cert = SecCertificateCreateWithData(nil, bytes as CFData) else {
                    throw SetupError.invalidCA
                }
                root = cert
            } else {
                root = nil
            }

            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            host.withCString { sec_protocol_options_set_tls_server_name(options, $0) }
            sec_protocol_options_set_local_identity(options, localIdentity)
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_set_verify_block(options, { _, peerTrust, complete in
                let trust = sec_trust_copy_ref(peerTrust).takeRetainedValue()
                guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess else {
                    complete(false)
                    return
                }
                if let root {
                    guard SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
                          SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else {
                        complete(false)
                        return
                    }
                }
                complete(SecTrustEvaluateWithError(trust, nil))
            }, DispatchQueue(label: "RescueSwarm.TAKTrust"))

            submitted = 0
            chatsSubmitted = 0
            outbox = TAKOutbox()
            skipped = 0
            unconfirmed = 0
            enabled = true
            reconnects = 0
            makeConnection = {
                NWConnection(host: NWEndpoint.Host(host), port: endpointPort,
                    using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
            }
            connect()
        } catch {
            status = error.localizedDescription
        }
    }

    private func connect() {
        status = "Connecting to TAK Server…"
        guard let connection = makeConnection?() else { return }
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection, self.connection === connection else { return }
                switch state {
                case .ready:
                    self.timeout?.cancel()
                    self.ready = true
                    self.status = "TLS connected. Ready to submit sightings."
                    self.receive(connection)
                    self.sendNext()
                case .failed(let error):
                    self.connectionLost("TAK connection failed: \(error.localizedDescription)")
                case .cancelled:
                    self.connectionLost("TAK connection closed")
                default:
                    break
                }
            }
        }
        armTimeout("TAK TLS connection timed out")
        connection.start(queue: .main)
    }

    func disable() {
        disconnect("Disabled")
    }

    func publish(_ sightings: ArraySlice<Sighting>) {
        guard enabled else { return }
        for sighting in sightings {
            if outbox.enqueue(sighting, chatEnabled: chatAlerts, senderUID: senderUID,
                              callsign: "RescueSwarm-" + String(senderUID.suffix(6))) == .rejected {
                skipped += 1
            }
        }
        sendNext()
    }

    private func sendNext() {
        guard ready, let connection, outbox.inFlight == nil else { return }
        let expiredBefore = outbox.expired
        let next = outbox.next()
        skipped += outbox.expired - expiredBefore
        if let event = next {
            armTimeout("TAK write timed out. Delivery is unconfirmed.")
            connection.send(content: event.bytes, completion: .contentProcessed { [weak self, weak connection] error in
                Task { @MainActor in
                    guard let self, let connection, self.connection === connection else { return }
                    self.timeout?.cancel()
                    if let error {
                        self.connectionLost("TAK write failed: \(error.localizedDescription)")
                    } else {
                        self.outbox.acknowledge()
                        self.submitted += 1
                        if event.kind == .chat { self.chatsSubmitted += 1 }
                        self.reconnects = 0
                        self.sendNext()
                    }
                }
            })
            return
        }
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self, weak connection] _, _, finished, error in
            Task { @MainActor in
                guard let self, let connection, self.connection === connection else { return }
                if finished || error != nil {
                    self.connectionLost("TAK server closed the stream")
                } else {
                    self.receive(connection)
                }
            }
        }
    }

    private func armTimeout(_ message: String) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.connectionLost(message)
        }
    }

    private func closeConnection() {
        timeout?.cancel()
        timeout = nil
        let previous = connection
        connection = nil
        previous?.cancel()
        ready = false
    }

    private func connectionLost(_ message: String) {
        closeConnection()
        guard reconnects < 2 else {
            disconnect(message)
            return
        }
        // Retry the exact marker/chat UID if the previous write was unconfirmed.
        outbox.retry()
        reconnects += 1
        let delay = reconnects
        status = "\(message). Reconnecting (\(delay)/2)…"
        reconnect = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.connect()
        }
    }

    private func disconnect(_ message: String) {
        reconnect?.cancel()
        reconnect = nil
        makeConnection = nil
        closeConnection()
        unconfirmed += outbox.discard()
        enabled = false
        status = message
    }

    private static func readCredential(_ url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 1024 * 1024
        guard let bytes = try handle.read(upToCount: limit + 1), bytes.count <= limit else {
            throw SetupError.invalidCredentialFile
        }
        return bytes
    }

    private enum SetupError: LocalizedError {
        case invalidAddress, invalidIdentity(OSStatus), invalidCA, invalidCredentialFile

        var errorDescription: String? {
            switch self {
            case .invalidAddress: return "Enter a TAK Server hostname and a port from 1 to 65535."
            case .invalidIdentity(let status): return "Could not unlock one client identity from the PKCS#12 file (\(status))."
            case .invalidCA: return "Choose the TAK Server CA certificate in DER format."
            case .invalidCredentialFile: return "Choose a credential file smaller than 1 MiB."
            }
        }
    }
}

@MainActor
struct TAKSettings: View {
    @ObservedObject var publisher: TAKPublisher
    @State private var host = ""
    @State private var port = "8089"
    @State private var password = ""
    @State private var identity: URL?
    @State private var ca: URL?
    @State private var importing = false
    @State private var importingCA = false
    @State private var importError: String?

    var body: some View {
        Section("TAK Server") {
            Toggle("Send person alerts to TAK chat", isOn: $publisher.chatAlerts)
                .disabled(publisher.enabled)
            Text("Chat alerts go to All Chat Rooms on this server. Recipient notification settings apply. One alert per detection, not per unique person across images.")
                .font(.footnote)
            if publisher.enabled {
                Button("Disable live publishing", role: .destructive) { publisher.disable() }
            } else {
                TextField("Server hostname", text: $host)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("TLS port", text: $port).keyboardType(.numberPad)
                Button(identity == nil ? "Choose client PKCS#12" : "Replace client PKCS#12") {
                    importingCA = false
                    importing = true
                }
                SecureField("Client certificate password", text: $password)
                Button(ca == nil ? "Choose private CA (optional)" : "Replace private CA") {
                    importingCA = true
                    importing = true
                }
                if ca != nil { Button("Use system trust instead") { ca = nil } }
                Button("Enable live publishing") {
                    guard let identity else { return }
                    publisher.enable(host: host, port: port, identityURL: identity, password: password, caURL: ca)
                    password = ""
                }.disabled(identity == nil)
                Text("Accepted detections with current camera telemetry will be sent automatically as candidate sightings.")
                    .font(.footnote)
            }
            Text(publisher.status)
            if let importError { Text(importError).foregroundStyle(.red) }
            LabeledContent("Submitted to TLS stream", value: String(publisher.submitted))
            LabeledContent("Chat alerts submitted", value: String(publisher.chatsSubmitted))
            Text("Submitted does not confirm receipt or a notification on another device.").font(.footnote)
            LabeledContent("Skipped", value: String(publisher.skipped))
            LabeledContent("Unconfirmed on disconnect", value: String(publisher.unconfirmed))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                if importingCA { ca = url } else { identity = url }
                importError = nil
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }
}
