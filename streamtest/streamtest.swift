// Small program for one question: does a URLSessionStreamTask whose connection is refused bring the process down
// when it is closed? It copies the order of calls of the engine's HeldSourceConnection, without the engine.
//
// usage: streamtest PORT(closed|open|hold) CLOSE(none|self|timed|mid) HOW SECONDS WORKERS
//   hold   the server answers and keeps sending until the connection is closed, like a playing channel
//   none   nobody closes: session and task are kept until the end
//   self   the connection closes itself as soon as its write or read reports an error or the end
//   timed  as self, and another thread also closes it 0 to 2 ms after the start
//   mid    as timed, but 20 to 60 ms after the start, while a read is waiting or data arrives
// HOW is what closing does:
//   app      closeRead, closeWrite, invalidateAndCancel (today)
//   gated    as app, but a close can't come between creating the task and its resume, or between taking the task and a read or write
//   nohalf   invalidateAndCancel only
//   late     task.cancel; the session is invalidated only after the task has reported its end
//   gatedlate  both of these
//   shared   one session for all connections; closeRead, closeWrite, task.cancel
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count == 6, let seconds = Double(args[4]), let workers = Int(args[5]) else { print("usage"); exit(2) }
let (portKind, closeKind, how) = (args[1], args[2], args[3])
let label = "\(portKind) \(closeKind) \(how)"
let useGate = how.hasPrefix("gated")
let useLate = how.hasSuffix("late")

final class Counts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    func add(_ key: String) { lock.lock(); values[key, default: 0] += 1; lock.unlock() }
    func line() -> String {
        lock.lock(); defer { lock.unlock() }
        return values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
}
let counts = Counts()

final class SessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if useLate { session.finishTasksAndInvalidate() }
    }
}
let sessionDelegate = SessionDelegate()

func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = .greatestFiniteMagnitude
    let queue = OperationQueue()
    queue.name = "callbacks"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 1
    return URLSession(configuration: configuration, delegate: sessionDelegate, delegateQueue: queue)
}
let sharedSession = makeSession()

final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [AnyObject] = []
    func keep(_ a: AnyObject, _ b: AnyObject) { lock.lock(); all.append(a); all.append(b); lock.unlock() }
}
let kept = Kept()

final class Connection: @unchecked Sendable {
    private let stateLock = NSLock()
    private let gate = NSLock()
    private var cancelled = false
    private var session: URLSession?
    private var task: URLSessionStreamTask?
    private let queue = DispatchQueue(label: "held", qos: .userInitiated)
    private let port: Int
    private let ended: () -> Void

    init(port: Int, ended: @escaping () -> Void) { self.port = port; self.ended = ended }

    func start() { queue.async { self.run() } }

    func close() {
        stateLock.lock()
        if cancelled { stateLock.unlock(); return }
        cancelled = true
        let task = self.task, session = self.session
        self.task = nil
        self.session = nil
        stateLock.unlock()
        if useGate { gate.lock() }
        defer { if useGate { gate.unlock() } }
        switch how {
        case "nohalf":
            session?.invalidateAndCancel()
        case "late", "gatedlate":
            task?.cancel()
        case "shared":
            task?.closeRead()
            task?.closeWrite()
            task?.cancel()
        default:
            task?.closeRead()
            task?.closeWrite()
            session?.invalidateAndCancel()
        }
    }

    private func run() {
        do {
            try open()
            counts.add("ended")
        } catch let error as NSError {
            counts.add("\(error.domain)#\(error.code)")
        }
        if closeKind == "none" {
            stateLock.lock()
            if let session, let task { kept.keep(session, task) }
            stateLock.unlock()
        } else {
            close()
        }
        ended()
    }

    private func gated<T>(_ body: () throws -> T) rethrows -> T {
        if useGate { gate.lock() }
        defer { if useGate { gate.unlock() } }
        return try body()
    }

    private func currentTask() throws -> URLSessionStreamTask {
        stateLock.lock(); defer { stateLock.unlock() }
        guard !cancelled, let task else { throw NSError(domain: "closed", code: 0) }
        return task
    }

    private func open() throws {
        let session = how == "shared" ? sharedSession : makeSession()
        let task = session.streamTask(withHostName: "127.0.0.1", port: port)
        try gated {
            stateLock.lock()
            if cancelled {
                stateLock.unlock()
                if how == "shared" { task.cancel() } else { session.invalidateAndCancel() }
                throw NSError(domain: "closed-early", code: 0)
            }
            self.session = session
            self.task = task
            stateLock.unlock()
            task.resume()
        }

        let request = Data("GET /live HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        var failure: Error?
        let written = DispatchSemaphore(value: 0)
        try gated {
            try currentTask().write(request, timeout: 20) { error in failure = error; written.signal() }
        }
        if written.wait(timeout: .now() + 25) == .timedOut { throw NSError(domain: "write-stuck", code: 0) }
        if let failure { throw failure }

        while true {
            var atEnd = false
            let read = DispatchSemaphore(value: 0)
            try gated {
                try currentTask().readData(ofMinLength: 1, maxLength: 65536, timeout: 30) { _, eof, error in
                    atEnd = eof; failure = error; read.signal()
                }
            }
            if read.wait(timeout: .now() + 35) == .timedOut { throw NSError(domain: "read-stuck", code: 0) }
            if let failure { throw failure }
            if atEnd { return }
        }
    }
}

/// A listening socket. For "closed" it is closed at once, so that its port refuses; for "open" it answers each
/// connection with a few bytes and closes it.
func makePort() -> Int {
    signal(SIGPIPE, SIG_IGN)
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
            bind(fd, raw, size) == 0 && listen(fd, 128) == 0 && getsockname(fd, raw, &size) == 0
        }
    }
    guard bound else { print("no port"); exit(2) }
    let port = Int(UInt16(bigEndian: address.sin_port))
    if portKind == "closed" { Darwin.close(fd); return port }
    Thread.detachNewThread {
        let answer = Array("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello".utf8)
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            var buffer = [UInt8](repeating: 0, count: 1024)
            _ = recv(client, &buffer, buffer.count, 0)
            if portKind == "hold" {
                Thread.detachNewThread {
                    let head = Array("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8), piece = [UInt8](repeating: 71, count: 18800)
                    _ = send(client, head, head.count, 0)
                    while send(client, piece, piece.count, 0) > 0 { usleep(3000) }
                    Darwin.close(client)
                }
                continue
            }
            _ = send(client, answer, answer.count, 0)
            Darwin.close(client)
        }
    }
    return port
}

let port = makePort()
let deadline = Date().addingTimeInterval(seconds)
let limit = closeKind == "none" ? 1500 : Int.max   // kept sessions cost memory and sockets
let group = DispatchGroup()
let tally = NSLock()
nonisolated(unsafe) var total = 0

func next() -> Int? {
    tally.lock(); defer { tally.unlock() }
    guard Date() < deadline, total < limit else { return nil }
    total += 1
    if total % 1000 == 0 { print("STREAM \(label): at \(total)") }
    return total
}

for _ in 0..<workers {
    group.enter()
    Thread.detachNewThread {
        while next() != nil {
            autoreleasepool {
                let done = DispatchSemaphore(value: 0)
                let connection = Connection(port: port) { done.signal() }
                connection.start()
                if closeKind == "timed" || closeKind == "mid" {
                    usleep(closeKind == "mid" ? UInt32.random(in: 20_000...60_000) : UInt32.random(in: 0...2000))
                    connection.close()
                }
                done.wait()
            }
        }
        group.leave()
    }
}
group.wait()
Thread.sleep(forTimeInterval: 2)
print("STREAM \(label): NO CRASH, \(total) connections, \(counts.line())")
exit(0)
