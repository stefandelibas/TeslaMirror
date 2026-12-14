import Foundation
import Network
import CryptoKit
import os

final class LocalStreamServer {
    private final class Client {
        let connection: NWConnection
        var upgraded = false
        var buffer = Data()
        var inflight = 0
        var needsKeyframe = true
        init(_ c: NWConnection) { connection = c }
    }

    private let port: NWEndpoint.Port = 8080
    private let queue = DispatchQueue(label: "teslamirror.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]

    private let maxInflight = 2
    private let maxRequestSize = 8 * 1024
    private static let wsGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    private static let logger = Logger(subsystem: "com.local.teslamirror", category: "LocalStreamServer")

    func start() throws {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = false
        params.includePeerToPeer = true
        params.prohibitedInterfaceTypes = []
        let l = try NWListener(using: params, on: port)
        l.stateUpdateHandler = { state in
            switch state {
            case .ready:
                Self.logger.info("Stream listener ready on port 8080")
            case .waiting(let error):
                Self.logger.warning("Stream listener waiting: \(error.localizedDescription, privacy: .public)")
            case .failed(let error):
                Self.logger.error("Stream listener failed: \(error.localizedDescription, privacy: .public)")
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            clients.values.forEach { $0.connection.cancel() }
            clients.removeAll()
        }
    }

    /// Broadcasts an Annex-B frame to all WebSocket clients. Frames are dropped for clients whose send queue is backed up.
    func broadcast(_ frame: Data, isKeyframe: Bool) {
        queue.async { [weak self] in
            guard let self = self else { return }
            var packet: Data?
            for client in self.clients.values where client.upgraded {
                if client.needsKeyframe && !isKeyframe { continue }
                if client.inflight >= self.maxInflight {
                    client.needsKeyframe = true
                    continue
                }
                client.needsKeyframe = false
                if packet == nil { packet = Self.wsFrame(frame) }
                client.inflight += 1
                client.connection.send(content: packet, completion: .contentProcessed { [weak self, weak client] error in
                    guard let self = self, let client = client else { return }
                    client.inflight -= 1
                    if error != nil { self.remove(client) }
                })
            }
        }
    }

    // MARK: - Connections

    private func accept(_ conn: NWConnection) {
        let client = Client(conn)
        clients[ObjectIdentifier(client)] = client
        conn.stateUpdateHandler = { [weak self, weak client] state in
            guard let self = self, let client = client else { return }
            switch state {
            case .failed, .cancelled: self.remove(client)
            default: break
            }
        }
        conn.start(queue: queue)
        receive(client)
    }

    private func remove(_ client: Client) {
        clients.removeValue(forKey: ObjectIdentifier(client))
        client.connection.cancel()
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self, weak client] data, _, isComplete, error in
            guard let self = self, let client = client else { return }
            if error != nil || isComplete {
                self.remove(client)
                return
            }
            if client.upgraded {
                // Inbound WebSocket frames: only react to a close frame (opcode 8).
                if let b = data?.first, b & 0x0F == 0x8 {
                    self.remove(client)
                    return
                }
            } else if let data = data {
                client.buffer.append(data)
                if client.buffer.count > self.maxRequestSize {
                    self.remove(client)
                    return
                }
                if let end = client.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: client.buffer[..<end.lowerBound], as: UTF8.self)
                    client.buffer = Data()
                    self.handleRequest(head, client)
                    if !client.upgraded { return }
                }
            }
            self.receive(client)
        }
    }

    private func handleRequest(_ head: String, _ client: Client) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" else {
            respond(client, status: "405 Method Not Allowed", body: Data())
            return
        }
        let path = parts[1].split(separator: "?").first.map(String.init) ?? "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].lowercased()
                let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let assets: [String: (name: String, ext: String, type: String)] = [
            "/": ("index", "html", "text/html; charset=utf-8"),
            "/index.html": ("index", "html", "text/html; charset=utf-8"),
            "/Player.js": ("Player", "js", "application/javascript; charset=utf-8"),
            "/Decoder.js": ("Decoder", "js", "application/javascript; charset=utf-8"),
            "/YUVCanvas.js": ("YUVCanvas", "js", "application/javascript; charset=utf-8")
        ]

        if let asset = assets[path] {
            if let url = Bundle.main.url(forResource: asset.name, withExtension: asset.ext),
               let body = try? Data(contentsOf: url, options: .mappedIfSafe) {
                respond(client, status: "200 OK", contentType: asset.type, body: body)
            } else {
                respond(client, status: "404 Not Found", body: Data())
            }
            return
        }

        switch path {
        case "/ws":
            guard let key = headers["sec-websocket-key"],
                  headers["upgrade"]?.lowercased() == "websocket" else {
                respond(client, status: "400 Bad Request", body: Data())
                return
            }
            let digest = Insecure.SHA1.hash(data: Data((key + Self.wsGUID).utf8))
            let accept = Data(digest).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            client.upgraded = true
            client.connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self, weak client] error in
                if error != nil, let self = self, let client = client { self.remove(client) }
            })
        default:
            respond(client, status: "404 Not Found", body: Data())
        }
    }

    private func respond(_ client: Client, status: String, contentType: String = "text/plain", body: Data) {
        var data = Data("HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        data.append(body)
        client.connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                               completion: .contentProcessed { [weak self, weak client] _ in
            if let self = self, let client = client { self.remove(client) }
        })
    }

    /// Builds an unmasked server-to-client binary frame (RFC 6455).
    private static func wsFrame(_ payload: Data) -> Data {
        var frame = Data()
        frame.reserveCapacity(payload.count + 10)
        frame.append(0x82)
        let n = payload.count
        if n < 126 {
            frame.append(UInt8(n))
        } else if n <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((n >> 8) & 0xFF))
            frame.append(UInt8(n & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(n) >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }
}
