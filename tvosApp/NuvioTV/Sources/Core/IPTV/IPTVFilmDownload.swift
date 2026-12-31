import Foundation

/// Downloads a film list into a temporary file, chunk by chunk: the body is never in memory. Its errors carry no address.
final class IPTVFilmDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Answer: Sendable {
        case notModified
        case file(IPTVGuideTemporaryFile, byteCount: Int, etag: String?, lastModified: String?)
    }

    static let tooLarge = IPTVFilmListError.unreadable("too large")

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private let maximumBytes: Int
    private let file: IPTVGuideTemporaryFile
    private let output: FileHandle
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Answer, Error>?
    private weak var task: URLSessionDataTask?
    private var response: HTTPURLResponse?
    private var byteCount = 0
    private var finished = false

    private init(maximumBytes: Int) throws {
        self.maximumBytes = maximumBytes
        file = try IPTVGuideTemporaryFile()
        output = try FileHandle(forWritingTo: file.url)
    }

    deinit { try? output.close() }

    static func request(
        _ url: URL,
        userAgent: String? = nil,
        etag: String? = nil,
        lastModified: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let agent = userAgent.map(IPTVFilmText.trimmed) ?? ""
        request.setValue(agent.isEmpty ? "NuvioTV" : agent, forHTTPHeaderField: "User-Agent")
        for (name, value) in IPTVFilmListReader.validatorHeaders(etag: etag, lastModified: lastModified) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Throws `IPTVFilmListError`, or `CancellationError`.
    static func toFile(
        _ request: URLRequest,
        in session: URLSession = IPTVFilmDownload.session,
        maximumBytes: Int
    ) async throws -> Answer {
        let receiver: IPTVFilmDownload
        do {
            receiver = try IPTVFilmDownload(maximumBytes: maximumBytes)
        } catch {
            throw IPTVFilmListError.unreadable("no temporary file")
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { receiver.start(request, in: session, continuation: $0) }
        } onCancel: {
            receiver.finish(.failure(CancellationError()))
        }
    }

    private func start(_ request: URLRequest, in session: URLSession, continuation: CheckedContinuation<Answer, Error>) {
        let task = session.dataTask(with: request)
        task.delegate = self
        let isCancelled = lock.withLock {
            if !finished {
                self.continuation = continuation
                self.task = task
            }
            return finished
        }
        guard !isCancelled else {
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        task.resume()
    }

    /// The first result counts; whatever comes after it is ignored.
    private func finish(_ result: Result<Answer, Error>) {
        let (continuation, task) = lock.withLock {
            defer {
                finished = true
                self.continuation = nil
                self.task = nil
            }
            return (self.continuation, self.task)
        }
        task?.cancel()
        continuation?.resume(with: result)
    }

    private func fail(_ error: IPTVFilmListError) { finish(.failure(error)) }

    // MARK: - URLSessionDataDelegate

    /// A list address may hold a login: only the same server is followed, or its https side.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let source = response.url ?? task.currentRequest?.url, let destination = request.url,
              IPTVAuthenticatedSession.allowsRedirect(from: source, to: destination) else {
            fail(.redirected)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            fail(.unreadable("no HTTP answer"))
            completionHandler(.cancel)
            return
        }
        switch IPTVFilmListReader.answer(status: http.statusCode) {
        case .notModified:
            finish(.success(.notModified))
            completionHandler(.cancel)
        case .failure(let error):
            fail(error)
            completionHandler(.cancel)
        case .body where http.expectedContentLength > Int64(maximumBytes):
            fail(Self.tooLarge)
            completionHandler(.cancel)
        case .body:
            lock.withLock { self.response = http }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let error: IPTVFilmListError? = lock.withLock {
            guard !finished else { return nil }
            guard data.count <= maximumBytes - byteCount else { return Self.tooLarge }
            do {
                try output.write(contentsOf: data)
            } catch {
                return .unreadable("temporary file not written")
            }
            byteCount += data.count
            return nil
        }
        if let error { fail(error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil else { return fail(.unreachable) }
        let (response, byteCount) = lock.withLock { (self.response, self.byteCount) }
        guard let response else { return fail(.unreadable("no HTTP answer")) }
        finish(.success(.file(
            file,
            byteCount: byteCount,
            etag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified")
        )))
    }
}
