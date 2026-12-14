import Foundation
import Darwin
import CryptoKit
import os

final class LocalStreamServer {
    private final class Client {
        let readFD: Int32
        let writeFD: Int32
        let readSource: DispatchSourceRead
        let writeSource: DispatchSourceWrite
        var writeSourceSuspended = true
        var upgraded = false
        var buffer = Data()
        var pending: Data?
        var sentBytes = 0
        var closeAfterWrite = false
        var needsKeyframe = true

        init(readFD: Int32, writeFD: Int32, queue: DispatchQueue) {
            self.readFD = readFD
            self.writeFD = writeFD
            readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
            writeSource = DispatchSource.makeWriteSource(fileDescriptor: writeFD, queue: queue)
        }
    }

    private let port: UInt16 = 8080
    private let queue = DispatchQueue(label: "teslamirror.server")
    private let sourceGroup = DispatchGroup()
    private var listeners: [DispatchSourceRead] = []
    private var clients: [ObjectIdentifier: Client] = [:]

    private let maxClients = 4
    private let maxFrameSize = 1_048_576
    private let maxRequestSize = 8 * 1024
    private static let wsGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    private static let logger = Logger(subsystem: "com.local.teslamirror", category: "LocalStreamServer")

    private static func logSocketError(_ operation: String, code: Int32 = errno) {
        let message = String(cString: strerror(code))
        logger.error("\(operation, privacy: .public): \(message, privacy: .public) (\(code))")
    }

    private static func setOption(_ fd: Int32, level: Int32, option: Int32, value: Int32 = 1) -> Bool {
        var value = value
        guard setsockopt(fd, level, option, &value, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            logSocketError("setsockopt")
            return false
        }
        return true
    }

    private static func setNonBlocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            logSocketError("fcntl")
            return false
        }
        return true
    }

    private func createListeningSocket(port: UInt16, interfaceName: String?) -> Int32? {
        let fd = socket(Int32(AF_INET), Int32(SOCK_STREAM), Int32(IPPROTO_TCP))
        guard fd >= 0 else {
            Self.logSocketError("socket")
            return nil
        }
        var success = false
        defer { if !success { Darwin.close(fd) } }

        guard Self.setNonBlocking(fd),
              Self.setOption(fd, level: Int32(SOL_SOCKET), option: Int32(SO_REUSEADDR)),
              Self.setOption(fd, level: Int32(SOL_SOCKET), option: Int32(SO_REUSEPORT)),
              Self.setOption(fd, level: Int32(IPPROTO_TCP), option: Int32(TCP_NODELAY)),
              Self.setOption(fd, level: Int32(SOL_SOCKET), option: Int32(SO_NOSIGPIPE)) else {
            return nil
        }
        if let interfaceName = interfaceName {
            var index = interfaceName.withCString { if_nametoindex($0) }
            guard index > 0 else {
                Self.logger.warning("Interface \(interfaceName, privacy: .public) is unavailable")
                return nil
            }
            guard setsockopt(fd, Int32(IPPROTO_IP), Int32(IP_BOUND_IF), &index,
                             socklen_t(MemoryLayout<UInt32>.size)) == 0 else {
                Self.logSocketError("IP_BOUND_IF")
                return nil
            }
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = in_addr_t(INADDR_ANY).bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            Self.logSocketError("bind")
            return nil
        }
        guard Darwin.listen(fd, 8) == 0 else {
            Self.logSocketError("listen")
            return nil
        }
        success = true
        return fd
    }

    func start() throws {
        let candidates: [(String, String?)] = [("all interfaces", nil), ("bridge100", "bridge100")]
        for (label, interface) in candidates {
            guard let fd = createListeningSocket(port: port, interfaceName: interface) else { continue }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            sourceGroup.enter()
            source.setCancelHandler { [sourceGroup] in
                Darwin.close(fd)
                sourceGroup.leave()
            }
            source.setEventHandler { [weak self] in self?.acceptConnections(fd) }
            listeners.append(source)
            source.resume()
            Self.logger.info("Stream listener ready on \(label, privacy: .public), port 8080")
        }
        guard !listeners.isEmpty else {
            throw NSError(domain: "TeslaMirror.LocalStreamServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not start the stream listener on port 8080."])
        }
    }

    func stop() {
        queue.sync {
            listeners.forEach { $0.cancel() }
            listeners.removeAll()
            Array(clients.values).forEach { remove($0) }
        }
        sourceGroup.wait()
    }

    /// Broadcasts an Annex-B frame to all WebSocket clients. Frames are dropped for clients whose send queue is backed up.
    func broadcast(_ frame: Data, isKeyframe: Bool) {
        queue.sync {
            var packet: Data?
            if frame.count > maxFrameSize {
                Self.logger.error("Dropping oversized encoded frame: \(frame.count) bytes")
            }
            for client in Array(clients.values) where client.upgraded {
                if client.needsKeyframe && !isKeyframe { continue }
                if client.pending != nil || frame.count > maxFrameSize {
                    client.needsKeyframe = true
                    continue
                }
                client.needsKeyframe = false
                if packet == nil { packet = Self.wsFrame(frame) }
                if let packet = packet { send(packet, to: client) }
            }
        }
    }

    // MARK: - Connections

    private func acceptConnections(_ listenerFD: Int32) {
        while true {
            let fd = Darwin.accept(listenerFD, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { Self.logSocketError("accept") }
                return
            }
            guard clients.count < maxClients else {
                Self.logger.warning("Rejecting connection: client limit reached")
                Darwin.close(fd)
                continue
            }
            guard Self.setNonBlocking(fd),
                  Self.setOption(fd, level: Int32(IPPROTO_TCP), option: Int32(TCP_NODELAY)),
                  Self.setOption(fd, level: Int32(SOL_SOCKET), option: Int32(SO_NOSIGPIPE)) else {
                Darwin.close(fd)
                continue
            }
            // Each dispatch source closes its own descriptor after cancellation.
            let writeFD = dup(fd)
            guard writeFD >= 0 else {
                Self.logSocketError("dup")
                Darwin.close(fd)
                continue
            }
            let client = Client(readFD: fd, writeFD: writeFD, queue: queue)
            clients[ObjectIdentifier(client)] = client
            sourceGroup.enter()
            client.readSource.setCancelHandler { [sourceGroup] in
                Darwin.close(fd)
                sourceGroup.leave()
            }
            sourceGroup.enter()
            client.writeSource.setCancelHandler { [sourceGroup] in
                Darwin.close(writeFD)
                sourceGroup.leave()
            }
            client.readSource.setEventHandler { [weak self, weak client] in
                guard let self = self, let client = client else { return }
                self.receive(client)
            }
            client.writeSource.setEventHandler { [weak self, weak client] in
                guard let self = self, let client = client else { return }
                self.flush(client)
            }
            client.readSource.resume()
        }
    }

    private func remove(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        Darwin.shutdown(client.readFD, Int32(SHUT_RDWR))
        client.readSource.cancel()
        if client.writeSourceSuspended {
            client.writeSource.resume()
            client.writeSourceSuspended = false
        }
        client.writeSource.cancel()
    }

    private func receive(_ client: Client) {
        var bytes = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = bytes.withUnsafeMutableBytes {
                Darwin.recv(client.readFD, $0.baseAddress, $0.count, 0)
            }
            if count == 0 {
                remove(client)
                return
            }
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    Self.logSocketError("recv")
                    remove(client)
                }
                return
            }
            if client.upgraded {
                // Inbound WebSocket frames: only react to a close frame (opcode 8).
                if bytes[0] & 0x0F == 0x8 {
                    remove(client)
                    return
                }
            } else {
                if client.closeAfterWrite { return }
                client.buffer.append(contentsOf: bytes[..<count])
                if client.buffer.count > maxRequestSize {
                    remove(client)
                    return
                }
                if let end = client.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: client.buffer[..<end.lowerBound], as: UTF8.self)
                    client.buffer = Data()
                    handleRequest(head, client)
                    if clients[ObjectIdentifier(client)] == nil { return }
                    if !client.upgraded { return }
                }
            }
        }
    }

    private func send(_ data: Data, to client: Client, closeAfterWrite: Bool = false) {
        guard client.pending == nil else {
            Self.logger.error("Attempted to queue a second message for a client")
            remove(client)
            return
        }
        client.pending = data
        client.sentBytes = 0
        client.closeAfterWrite = closeAfterWrite
        flush(client)
    }

    private func flush(_ client: Client) {
        guard let data = client.pending else { return }
        while client.sentBytes < data.count {
            let count = data.withUnsafeBytes { bytes -> Int in
                guard let base = bytes.baseAddress else { return 0 }
                return Darwin.send(client.writeFD, base.advanced(by: client.sentBytes),
                                   data.count - client.sentBytes, 0)
            }
            if count > 0 {
                client.sentBytes += count
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if client.writeSourceSuspended {
                    client.writeSourceSuspended = false
                    client.writeSource.resume()
                }
                return
            }
            if count < 0 { Self.logSocketError("send") }
            else { Self.logger.error("send returned zero for a non-empty message") }
            remove(client)
            return
        }
        client.pending = nil
        client.sentBytes = 0
        if !client.writeSourceSuspended {
            client.writeSource.suspend()
            client.writeSourceSuspended = true
        }
        if client.closeAfterWrite { remove(client) }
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
            send(Data(response.utf8), to: client)
        default:
            respond(client, status: "404 Not Found", body: Data())
        }
    }

    private func respond(_ client: Client, status: String, contentType: String = "text/plain", body: Data) {
        var data = Data("HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        data.append(body)
        send(data, to: client, closeAfterWrite: true)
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
