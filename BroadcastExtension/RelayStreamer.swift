import Foundation
import os

final class RelayStreamer: NSObject, URLSessionWebSocketDelegate, URLSessionDataDelegate {
    private let queue = DispatchQueue(label: "teslamirror.relay")
    private static let logger = Logger(subsystem: "com.local.teslamirror", category: "RelayStreamer")
    private var session: URLSession?
    private var settingsTask: URLSessionDataTask?
    private var settingsData = Data()
    private var socket: URLSessionWebSocketTask?
    private var publishURL: URL?
    private var running = false
    private var connected = false
    private var needsKeyframe = true
    private var inFlightSends = 0
    private var onFailure: ((Error) -> Void)?

    func start(onFailure: @escaping (Error) -> Void) {
        queue.async {
            self.running = true
            self.onFailure = onFailure
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            self.session = session
            let url = URL(string: "http://127.0.0.1:8089/")!
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
            self.settingsData = Data()
            let task = session.dataTask(with: request)
            self.settingsTask = task
            task.resume()
        }
    }

    private static func makePublishURL(_ value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            return nil
        }
        components.scheme = "wss"
        components.path = "/publish"
        return components.url
    }

    private func fail(_ message: String) {
        Self.logger.error("\(message, privacy: .public)")
        let error = NSError(domain: "TeslaMirror.RelayStreamer", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message])
        let callback = onFailure
        running = false
        onFailure = nil
        session?.invalidateAndCancel()
        session = nil
        DispatchQueue.main.async { callback?(error) }
    }

    private func connect() {
        guard running, let session = session, let url = publishURL, socket == nil else { return }
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 4096
        socket = task
        connected = false
        needsKeyframe = true
        task.resume()
    }

    func broadcast(_ frame: Data, isKeyframe: Bool) {
        queue.sync {
            guard running, connected, let task = socket else { return }
            if needsKeyframe && !isKeyframe { return }
            if inFlightSends > 1 {
                needsKeyframe = true
                return
            }
            needsKeyframe = false
            inFlightSends += 1
            task.send(.data(frame)) { [weak self] error in
                guard let self = self else { return }
                self.queue.async {
                    guard self.socket === task else { return }
                    self.inFlightSends -= 1
                    if let error = error {
                        self.reconnect(task, error: error)
                    }
                }
            }
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                guard self.running, self.socket === task else { return }
                switch result {
                case .success:
                    self.receive(task)
                case .failure(let error):
                    self.reconnect(task, error: error)
                }
            }
        }
    }

    private func reconnect(_ task: URLSessionWebSocketTask, error: Error?) {
        guard running, socket === task else { return }
        if let error = error {
            Self.logger.error("Relay disconnected: \(error.localizedDescription, privacy: .public)")
        } else {
            Self.logger.warning("Relay disconnected")
        }
        socket = nil
        connected = false
        needsKeyframe = true
        inFlightSends = 0
        task.cancel(with: .goingAway, reason: nil)
        queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.connect()
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocolName: String?) {
        queue.async {
            guard self.running, self.socket === webSocketTask else { return }
            self.connected = true
            self.needsKeyframe = true
            Self.logger.info("Relay connected")
            self.receive(webSocketTask)
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        queue.async { self.reconnect(webSocketTask, error: nil) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        queue.async {
            guard self.running, self.settingsTask === dataTask else {
                completionHandler(.cancel)
                return
            }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.expectedContentLength <= 2048 else {
                self.settingsTask = nil
                completionHandler(.cancel)
                self.fail("The relay settings server returned an invalid response.")
                return
            }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.sync {
            guard running, settingsTask === dataTask else { return }
            guard data.count <= 2048 - settingsData.count else {
                settingsTask = nil
                fail("The relay URL is too long.")
                return
            }
            settingsData.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            if let task = task as? URLSessionWebSocketTask {
                self.reconnect(task, error: error)
                return
            }
            guard self.running, self.settingsTask === task else { return }
            self.settingsTask = nil
            if let error = error {
                self.fail("Could not read the relay URL. Keep TeslaMirror open when starting the broadcast: \(error.localizedDescription)")
                return
            }
            guard let value = String(data: self.settingsData, encoding: .utf8),
                  let url = Self.makePublishURL(value) else {
                self.fail("Enter a valid HTTPS relay URL in TeslaMirror before starting the broadcast.")
                return
            }
            self.settingsData = Data()
            self.publishURL = url
            self.connect()
        }
    }

    func stop() {
        queue.sync {
            running = false
            connected = false
            onFailure = nil
            settingsTask?.cancel()
            settingsTask = nil
            settingsData = Data()
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
            session?.invalidateAndCancel()
            session = nil
        }
    }
}
