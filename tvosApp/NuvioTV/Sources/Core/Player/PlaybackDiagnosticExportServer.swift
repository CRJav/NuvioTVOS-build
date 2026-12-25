import Foundation
import Network
import Darwin

/// Serves one immutable allowlisted JSON snapshot, only after an explicit export action; or, for the TV check's test
/// mode, one line of plain text made anew for each request on a fixed port and path (`start(port:path:text:changed:)`).
final class PlaybackDiagnosticExportServer: @unchecked Sendable {
    enum State: Sendable { case stopped, starting, ready(URL), failed }
    /// Makes the text of one request and hands it to the reply, from any thread.
    typealias TextBody = @Sendable (_ reply: @escaping @Sendable (Data) -> Void) -> Void

    private enum Content {
        case report(Data)
        case text(TextBody)

        /// The two header lines that differ; the rest are common.
        var contentType: String {
            switch self {
            case .report:
                return "Content-Type: application/json\r\n"
            case .text:
                return "Content-Type: text/plain; charset=utf-8\r\n"
            }
        }

        var disposition: String {
            switch self {
            case .report:
                return "Content-Disposition: attachment; filename=\"nuvio-diagnostics.json\"\r\n"
            case .text:
                return ""
            }
        }
    }

    private let queue = DispatchQueue(label: "nuvio.diagnostic-export", qos: .utility)
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var generation = UUID()
    private var expiry: DispatchWorkItem?
    private var callback: (@Sendable (State) -> Void)?

    /// Export: a random path on any free port, for 5 minutes.
    func start(report: Data, changed: @escaping @Sendable (State) -> Void) {
        start(
            port: .any, path: "/\(UUID().uuidString)/report.json", content: .report(report),
            connectionLimit: 16, lifetime: 300, waitingFails: false, changed: changed
        )
    }

    /// Test mode: until `stop`. No connection limit: it counts every connection since the start.
    func start(port: UInt16, path: String, text: @escaping TextBody, changed: @escaping @Sendable (State) -> Void) {
        start(
            port: NWEndpoint.Port(rawValue: port) ?? .any, path: path, content: .text(text),
            connectionLimit: nil, lifetime: nil, waitingFails: true, changed: changed
        )
    }

    private func start(
        port: NWEndpoint.Port, path: String, content: Content, connectionLimit: Int?, lifetime: TimeInterval?,
        waitingFails: Bool, changed: @escaping @Sendable (State) -> Void
    ) {
        queue.async {
            self.stopOnQueue()
            self.callback = changed
            changed(.starting)
            if case .report(let report) = content, report.count > PlaybackDiagnosticTimeline.maximumBytes {
                changed(.failed)
                return
            }
            guard let host = Self.localIPv4Address() else {
                changed(.failed)
                return
            }
            let current = UUID()
            self.generation = current
            do {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
                // A fixed port is opened again right after a stop.
                if port != .any { parameters.allowLocalEndpointReuse = true }
                let listener = try NWListener(using: parameters, on: .any)
                if let connectionLimit { listener.newConnectionLimit = connectionLimit }
                self.listener = listener
                listener.stateUpdateHandler = { [weak server = self, weak listener] state in
                    guard let server, server.generation == current else { return }
                    switch state {
                    case .ready:
                        guard let port = listener?.port,
                              let url = URL(string: "http://\(host):\(port.rawValue)\(path)") else {
                            server.stopOnQueue()
                            changed(.failed)
                            return
                        }
                        changed(.ready(url))
                    case _ where NWListener.State.isNotOpen(state, waitingFails: waitingFails):
                        server.stopOnQueue()
                        changed(.failed)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak server = self] connection in
                    guard let server, server.generation == current, server.connections.count < 4 else {
                        connection.cancel()
                        return
                    }
                    let id = UUID()
                    server.connections[id] = connection
                    connection.start(queue: server.queue)
                    server.receive(connection, id: id, path: path, content: content, buffered: Data())
                    server.queue.asyncAfter(deadline: .now() + 10) { [weak server] in server?.finish(id) }
                }
                if let lifetime {
                    let expiry = DispatchWorkItem { [weak server = self] in
                        guard let server, server.generation == current else { return }
                        server.stopOnQueue()
                        changed(.stopped)
                    }
                    self.expiry = expiry
                    self.queue.asyncAfter(deadline: .now() + lifetime, execute: expiry)
                }
                listener.start(queue: self.queue)
            } catch {
                self.stopOnQueue()
                changed(.failed)
            }
        }
    }

    func stop() {
        queue.async {
            let callback = self.callback
            self.stopOnQueue()
            callback?(.stopped)
        }
    }

    private func stopOnQueue() {
        generation = UUID()
        expiry?.cancel()
        expiry = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        callback = nil
    }

    private func finish(_ id: UUID) {
        connections.removeValue(forKey: id)?.cancel()
    }

    private func receive(_ connection: NWConnection, id: UUID, path: String, content: Content, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, complete, error in
            guard let self, self.connections[id] != nil else { return }
            var request = buffered
            if let data { request.append(data) }
            guard request.count <= 8192, error == nil else { self.finish(id); return }
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { self.finish(id) }
                else { self.receive(connection, id: id, path: path, content: content, buffered: request) }
                return
            }
            guard Self.accepts(request, path: path) else {
                self.respond(connection, id: id, status: "404 Not Found", content: content, body: Data())
                return
            }
            switch content {
            case .report(let report):
                self.respond(connection, id: id, status: "200 OK", content: content, body: report)
            case .text(let make):
                let current = self.generation
                make { [weak self] body in
                    guard let self else { return }
                    self.queue.async {
                        // Stopped, or this connection timed out, while the text was made.
                        guard self.generation == current, self.connections[id] != nil else { return }
                        self.respond(connection, id: id, status: "200 OK", content: content, body: body)
                    }
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, id: UUID, status: String, content: Content, body: Data) {
        let headers = "HTTP/1.1 \(status)\r\n\(content.contentType)Content-Length: \(body.count)\r\n\(content.disposition)Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        var response = Data(headers.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in self?.finish(id) })
    }

    /// Exact tokenized GET only. No file-system routes, request bodies or directory listing.
    static func accepts(_ request: Data, path: String) -> Bool {
        guard request.count <= 8192,
              let text = String(data: request, encoding: .utf8),
              let headerEnd = text.range(of: "\r\n\r\n"),
              headerEnd.upperBound == text.endIndex else { return false }
        let lines = text[..<headerEnd.lowerBound].components(separatedBy: "\r\n")
        guard let line = lines.first else { return false }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET", parts[1] == Substring(path),
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { return false }
        return !lines.dropFirst().contains { line in
            let name = line.split(separator: ":", maxSplits: 1).first?.lowercased()
            return name == "content-length" || name == "transfer-encoding"
        }
    }

    private static func localIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }
        var next = interfaces
        while let item = next {
            defer { next = item.pointee.ifa_next }
            let info = item.pointee
            guard let address = info.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  info.ifa_flags & UInt32(IFF_UP) != 0,
                  info.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  String(cString: info.ifa_name).hasPrefix("en") else { continue }
            let result: String? = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                var ip = pointer.pointee.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(buffer.count)) != nil else { return nil }
                return String(cString: buffer)
            }
            if let result { return result }
        }
        return nil
    }
}

extension NWListener.State {
    /// The listener failed or, with `waitingFails` (test mode's server, which is opened again), only waits for a network.
    static func isNotOpen(_ state: NWListener.State, waitingFails: Bool) -> Bool {
        switch state {
        case .failed: return true
        case .waiting: return waitingFails
        default: return false
        }
    }
}
