// Round 3. One question: a URLSessionStreamTask that is receiving is closed from another thread. Does the process go
// down, under which conditions, and which way of closing avoids it? The program copies the order of calls of the
// engine's HeldSourceConnection (one session and one callback queue per connection, write, then reads of at least
// 1 byte, each waited for on a semaphore), without the engine.
//
// usage: streamtest PORT CLOSE HOW SECONDS WORKERS [PAUSE_MS]
// PORT, what the server does:
//   hold    answers and keeps sending until the connection is closed, like a playing channel
//   open    answers with a few bytes and closes
//   quiet   answers the head and then sends nothing: a read waits and no byte arrives
//   mix     as hold, but every second connection goes to a port that refuses
//   closed  every connection is refused
// CLOSE, when another thread closes the connection:
//   self    never: the connection closes itself when its write or read reports an error or the end
//   timed   0 to 2 ms after the start
//   mid     20 to 60 ms after the start
// HOW, what closing does:
//   app     closeRead, closeWrite, invalidateAndCancel at once, on the closing thread (today, the control)
//   wait    the same three calls, but never while a write or read is outstanding: the close is noted, and the
//           reading thread makes the calls when its operation has reported. If that takes longer than 0.25 s
//           (a silent server), the calls are made anyway.
//   keep    as app, and task and session are kept until the process ends
//   serial  as app, and every call to the task and the session is made on the session's callback queue
//   nw      Network.framework's NWConnection in place of the stream task: cancel() at once, on the closing thread
// PAUSE_MS, a pause after each connection, so that one is gone before the next begins.
//
// Output: "T x" for every teardown, written before its calls are made, so the lines of a process that dies say how
// many closes it took. x is r or w (from another thread while a read or a write was outstanding), i (nothing was
// outstanding), d (wait: by the reading thread, after its operation reported), f (wait: after the 0.25 s),
// e (by the connection itself at its end).
import Foundation
import Network

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count >= 6, let seconds = Double(args[4]), let workers = Int(args[5]) else { print("usage"); exit(2) }
let (portKind, closeKind, how) = (args[1], args[2], args[3])
let pauseMs: UInt32 = args.count > 6 ? (UInt32(args[6]) ?? 0) : 0
let label = "\(portKind) \(closeKind) \(how)"
let grace = 0.25
print("STREAM pid \(ProcessInfo.processInfo.processIdentifier)")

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

func note(_ phase: String) {
    counts.add("close-" + phase)
    print("T " + phase)
}

struct Failed: Error { let name: String }

func errorName(_ error: Error?) -> String? {
    guard let error = error as NSError? else { return nil }
    return "\(error.domain)#\(error.code)"
}

func nwErrorName(_ error: NWError?) -> String? {
    guard let error else { return nil }
    switch error {
    case .posix(let code): return "posix#\(code.rawValue)"
    case .dns(let code): return "dns#\(code)"
    case .tls(let code): return "tls#\(code)"
    default: return "nw-other"
    }
}

/// One callback's result, handed over on the semaphore, like the engine's CallbackOutcome: a box of its own for
/// every write and read. A callback that comes a second time is counted and changes nothing.
final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var atEnd = false
    private var failed: String?
    let done = DispatchSemaphore(value: 0)

    func finish(_ what: String, atEnd: Bool, failed: String?) {
        lock.lock()
        calls += 1
        let again = calls > 1
        if !again {
            self.atEnd = atEnd
            self.failed = failed
        }
        lock.unlock()
        if again {
            counts.add("twice-" + what)
            print("STREAM \(label): a \(what) callback came twice")
        } else {
            done.signal()
        }
    }

    func result() -> (atEnd: Bool, failed: String?) {
        lock.lock(); defer { lock.unlock() }
        return (atEnd, failed)
    }
}

final class SessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {}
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

final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [AnyObject] = []
    func keep(_ a: AnyObject, _ b: AnyObject) { lock.lock(); all.append(a); all.append(b); lock.unlock() }
}
let kept = Kept()

final class Connection: @unchecked Sendable {
    private let stateLock = NSLock()
    private var cancelled = false
    /// "w" or "r" from the moment a write or read is handed to the transport until it has reported.
    private var outstanding = ""
    /// wait: close() came while an operation was outstanding, and the teardown is still to be made.
    private var closeAsked = false
    private var session: URLSession?
    private var task: URLSessionStreamTask?
    private var nw: NWConnection?
    private let queue = DispatchQueue(label: "held", qos: .userInitiated)
    private let port: Int
    private let ended: () -> Void

    init(port: Int, ended: @escaping () -> Void) {
        self.port = port
        self.ended = ended
    }

    func start() { queue.async { self.run() } }

    /// From any thread, like HeldSourceConnection.cancel().
    func close(phase: String = "") {
        stateLock.lock()
        if cancelled {
            stateLock.unlock()
            return
        }
        cancelled = true
        if how == "wait" && !outstanding.isEmpty {
            closeAsked = true
            stateLock.unlock()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grace) { self.finishClose("f") }
            return
        }
        let state = outstanding.isEmpty ? "i" : outstanding
        let taken = take()
        stateLock.unlock()
        teardown(taken.0, taken.1, taken.2, phase.isEmpty ? state : phase)
    }

    /// Under stateLock.
    private func take() -> (URLSessionStreamTask?, URLSession?, NWConnection?) {
        let all = (task, session, nw)
        task = nil
        session = nil
        nw = nil
        return all
    }

    /// wait: the teardown that close() put off. "d" by the reading thread when its operation has reported, "f"
    /// after the grace time. Whichever comes first makes the calls, the other finds nothing to do.
    private func finishClose(_ phase: String) {
        stateLock.lock()
        if !closeAsked {
            stateLock.unlock()
            return
        }
        closeAsked = false
        let taken = take()
        stateLock.unlock()
        teardown(taken.0, taken.1, taken.2, phase)
    }

    private func teardown(_ oldTask: URLSessionStreamTask?, _ oldSession: URLSession?, _ oldNW: NWConnection?,
                          _ phase: String) {
        if oldTask == nil && oldSession == nil && oldNW == nil { return }
        note(phase)
        if let oldNW {
            oldNW.cancel()
            return
        }
        call(oldSession) {
            oldTask?.closeRead()
            oldTask?.closeWrite()
            oldSession?.invalidateAndCancel()
        }
        if how == "keep", let oldTask, let oldSession { kept.keep(oldTask, oldSession) }
    }

    /// serial: the calls are made on the session's callback queue, one after the other, and waited for.
    private func call(_ onSession: URLSession?, _ body: @escaping @Sendable () -> Void) {
        if how == "serial", let onSession {
            onSession.delegateQueue.addOperations([BlockOperation(block: body)], waitUntilFinished: true)
        } else {
            body()
        }
    }

    private func run() {
        do {
            if how == "nw" {
                try openNW()
            } else {
                try open()
            }
            counts.add("ended")
        } catch let failed as Failed {
            counts.add(failed.name)
        } catch {
            counts.add("other-error")
        }
        close(phase: "e")
        ended()
    }

    /// Before a write or read is handed to the transport. Throws when the connection has been closed.
    private func begin(_ what: String) throws {
        stateLock.lock(); defer { stateLock.unlock() }
        if cancelled || (task == nil && nw == nil) { throw Failed(name: "closed") }
        outstanding = what
    }

    /// After it has reported.
    private func finished() {
        stateLock.lock()
        outstanding = ""
        stateLock.unlock()
        finishClose("d")
    }

    private func open() throws {
        let newSession = makeSession()
        let newTask = newSession.streamTask(withHostName: "127.0.0.1", port: port)
        stateLock.lock()
        if cancelled {
            stateLock.unlock()
            newSession.invalidateAndCancel()
            throw Failed(name: "closed-early")
        }
        session = newSession
        task = newTask
        stateLock.unlock()
        call(newSession) { newTask.resume() }

        let request = Data("GET /live HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        let written = Outcome()
        try begin("w")
        call(newSession) {
            newTask.write(request, timeout: 20) { error in
                written.finish("write", atEnd: false, failed: errorName(error))
            }
        }
        if written.done.wait(timeout: .now() + 25) == .timedOut { throw Failed(name: "write-stuck") }
        finished()
        if let failed = written.result().failed { throw Failed(name: failed) }

        while true {
            let read = Outcome()
            try begin("r")
            call(newSession) {
                newTask.readData(ofMinLength: 1, maxLength: 65536, timeout: 30) { _, atEnd, error in
                    read.finish("read", atEnd: atEnd, failed: errorName(error))
                }
            }
            if read.done.wait(timeout: .now() + 35) == .timedOut { throw Failed(name: "read-stuck") }
            finished()
            let result = read.result()
            if let failed = result.failed { throw Failed(name: failed) }
            if result.atEnd { return }
        }
    }

    /// The same order of calls on an NWConnection: start, send, then receives of at least 1 byte.
    private func openNW() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { throw Failed(name: "bad-port") }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: nwPort, using: .tcp)
        let callbacks = DispatchQueue(label: "nw-callbacks", qos: .userInitiated)
        stateLock.lock()
        if cancelled {
            stateLock.unlock()
            throw Failed(name: "closed-early")
        }
        nw = connection
        connection.start(queue: callbacks)   // under the lock: no close between keeping it and starting it
        stateLock.unlock()

        let request = Data("GET /live HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        let written = Outcome()
        try begin("w")
        connection.send(content: request, completion: .contentProcessed({ error in
            written.finish("write", atEnd: false, failed: nwErrorName(error))
        }))
        if written.done.wait(timeout: .now() + 25) == .timedOut { throw Failed(name: "write-stuck") }
        finished()
        if let failed = written.result().failed { throw Failed(name: failed) }

        while true {
            let read = Outcome()
            try begin("r")
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, isComplete, error in
                read.finish("read", atEnd: isComplete, failed: nwErrorName(error))
            }
            if read.done.wait(timeout: .now() + 35) == .timedOut { throw Failed(name: "read-stuck") }
            finished()
            let result = read.result()
            if let failed = result.failed { throw Failed(name: failed) }
            if result.atEnd { return }
        }
    }
}

/// A listening socket on 127.0.0.1 with a port of its own.
func listening() -> (fd: Int32, port: Int) {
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
    return (fd, Int(UInt16(bigEndian: address.sin_port)))
}

/// One accepted connection: read the request, then answer as the port kind says.
func answer(_ client: Int32) {
    var buffer = [UInt8](repeating: 0, count: 1024)
    _ = recv(client, &buffer, buffer.count, 0)
    let head = Array("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8)
    if portKind == "open" {
        let all = Array("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello".utf8)
        _ = send(client, all, all.count, 0)
    } else if portKind == "quiet" {
        _ = send(client, head, head.count, 0)
        while recv(client, &buffer, buffer.count, 0) > 0 {}
    } else {
        let piece = [UInt8](repeating: 71, count: 18800)
        _ = send(client, head, head.count, 0)
        while send(client, piece, piece.count, 0) > 0 { usleep(3000) }
    }
    Darwin.close(client)
}

func serve(_ fd: Int32) {
    Thread.detachNewThread {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            if portKind == "open" {
                answer(client)
            } else {
                Thread.detachNewThread { answer(client) }
            }
        }
    }
}

signal(SIGPIPE, SIG_IGN)
let server = listening()
if portKind == "closed" {
    Darwin.close(server.fd)
} else {
    serve(server.fd)
}
let refusing = listening()
Darwin.close(refusing.fd)   // mix: a port that refuses
let deadline = Date().addingTimeInterval(seconds)
let limit = how == "keep" ? 8000 : Int.max   // kept sessions cost memory
let group = DispatchGroup()
let tally = NSLock()
nonisolated(unsafe) var total = 0

func next() -> Int? {
    tally.lock(); defer { tally.unlock() }
    guard Date() < deadline, total < limit else { return nil }
    total += 1
    return total
}

for _ in 0..<workers {
    group.enter()
    Thread.detachNewThread {
        while let number = next() {
            autoreleasepool {
                let done = DispatchSemaphore(value: 0)
                let port = portKind == "mix" && number % 2 == 0 ? refusing.port : server.port
                let connection = Connection(port: port) { done.signal() }
                connection.start()
                if closeKind == "timed" || closeKind == "mid" {
                    usleep(closeKind == "mid" ? UInt32.random(in: 20_000...60_000) : UInt32.random(in: 0...2000))
                    connection.close()
                }
                done.wait()
            }
            if pauseMs > 0 { usleep(pauseMs * 1000) }
        }
        group.leave()
    }
}
group.wait()
Thread.sleep(forTimeInterval: 2)
print("STREAM \(label): NO CRASH, \(total) connections, \(counts.line())")
exit(0)
