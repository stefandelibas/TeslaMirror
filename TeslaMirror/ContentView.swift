import SwiftUI
import ReplayKit
import Network
import UIKit

private final class RelayURLServer: ObservableObject {
    @Published var errorMessage: String?
    private var listener: NWListener?

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        guard let loopback = IPv4Address("127.0.0.1") else {
            errorMessage = "Cannot configure the loopback address."
            return
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(loopback), port: 8089)
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.errorMessage = nil
                case .waiting(let error), .failed(let error):
                    self?.errorMessage = "Relay settings server: \(error.localizedDescription)"
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self = self else {
                    connection.cancel()
                    return
                }
                connection.start(queue: .main)
                self.receiveRequest(connection, data: Data())
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            errorMessage = "Cannot start relay settings server: \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receiveRequest(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] chunk, _, complete, error in
            guard let self = self, error == nil else {
                connection.cancel()
                return
            }
            var request = data
            if let chunk = chunk { request.append(chunk) }
            guard request.count <= 8192 else {
                connection.cancel()
                return
            }
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() }
                else { self.receiveRequest(connection, data: request) }
                return
            }
            let isGET = String(decoding: request, as: UTF8.self).hasPrefix("GET ")
            let value = UserDefaults.standard.string(forKey: "relayURL") ?? ""
            let body = isGET ? Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8) : Data()
            let status = isGET ? "200 OK" : "405 Method Not Allowed"
            var response = Data("HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            response.append(body)
            connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        picker.preferredExtension = "com.local.teslamirror.app.broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct ContentView: View {
    @AppStorage("relayURL") private var relayURL: String = ""
    @StateObject private var relayURLServer = RelayURLServer()
    @State private var pasteError: String?

    private let steps = [
        "Paste the HTTPS relay URL below",
        "Keep this app open and tap Start Mirroring",
        "Open the relay URL in your Tesla browser"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("TeslaMirror")
                    .font(.largeTitle.bold())

                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.headline)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.accentColor.opacity(0.2)))
                        Text(step)
                            .font(.body)
                    }
                }

                HStack {
                    TextField("https://...trycloudflare.com", text: $relayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button("Paste") {
                        if let value = UIPasteboard.general.string {
                            relayURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            pasteError = nil
                        } else {
                            pasteError = "The clipboard does not contain a URL."
                        }
                    }
                }
                if let message = relayURLServer.errorMessage ?? pasteError {
                    Text(message).font(.caption).foregroundColor(.red)
                }
                Text("Anyone with the public relay URL may be able to view your screen.")
                    .font(.caption)

                Spacer()

                VStack(spacing: 8) {
                    BroadcastPicker()
                        .frame(width: 72, height: 72)
                    Text("Start Mirroring")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)

                Spacer()
            }
            .padding(24)
        }
        .onAppear { relayURLServer.start() }
        .onDisappear { relayURLServer.stop() }
    }
}
