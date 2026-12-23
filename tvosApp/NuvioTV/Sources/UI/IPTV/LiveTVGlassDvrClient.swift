import Foundation

/// Dispatcharr's DVR and playlist-refresh REST API with one Admin login (2.4 T6): the Swift copy of Android
/// `livetv-core/.../DispatcharrDvrClient.kt` at f017f4c63 (2.4 calls only; no VOD, replay or HLS listing) plus the
/// pure URL rule of `DispatcharrRecordingAuthInterceptor.kt`. Routes, all under `<server>/api/` except
/// `channelClients`: `POST accounts/token/` (JWT, 30 min life, 3 logins a minute, so the token is cached for
/// `tokenReuseMs`), `GET accounts/users/me/`, `GET|POST channels/recordings/`, `POST channels/recordings/<id>/extend/`,
/// `DELETE channels/recordings/<id>/`, `GET channels/channels/<id>/`, `POST channels/series-rules/` and
/// `.../evaluate/`, `POST m3u/refresh/`, `POST channels/channels/by-uuids/`, `GET channels/channels/summary/`,
/// `GET /proxy/ts/status/<uuid>`.
///
/// tvOS rules: built for one profile; every request, the token request included, first reads
/// `LiveTVGlassSwitch.isOn(profileID:)` and fails with `.switchOff` without a request when it is off. The bearer
/// token goes only to the saved login's server, on the routes above. The username, password, token and the
/// `Authorization` value are never logged, printed or put in an error; diagnostic lines carry method, path and
/// HTTP status only.
actor LiveTVGlassDvrClient: CustomStringConvertible, CustomReflectable {
    /// Android `ADMIN_USER_LEVEL` (`:668`).
    static let adminUserLevel = 10
    /// Android `TOKEN_REUSE_MS` (`:684`): reuse a token for 25 of its 30 minutes.
    static let tokenReuseMs: Int64 = 25 * 60_000
    /// Android's client reads for 20 s (`:660-663`); URLRequest's timeout is the idle limit.
    static let requestTimeout: TimeInterval = 20
    static let recordingsPathPrefix = "/api/channels/recordings/"
    private static let logSource = "LiveTVGlassDvr"

    /// The base URL `playbackURL` resolves against, without surrounding spaces or a trailing slash.
    nonisolated let serverBaseUrl: String
    private let username: String
    private let password: String
    private let profileID: String?
    private let session: URLSession
    private let clock: @Sendable () -> Int64
    private var cachedToken: CachedToken?
    /// The one login in flight; every caller that needs a token while it runs waits for it (Android `tokenMutex`).
    private var loginTask: Task<Result<String, LiveTVGlassDvrError>, Never>?
    /// uuid -> Dispatcharr `Channel.id`, filled by `channelIdForUuid`; a new login is a new client.
    private var channelIdByUuid: [String: Int64] = [:]

    init(
        login: LiveTVGlassDvrLogin,
        profileID: String?,
        session: URLSession = IPTVAuthenticatedSession.shared,
        clock: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
    ) {
        self.serverBaseUrl = LiveTVGlassDvr.trimmedBaseUrl(login.serverUrl)
        self.username = login.username
        self.password = login.password
        self.profileID = profileID
        self.session = session
        self.clock = clock
    }

    nonisolated var description: String { "LiveTVGlassDvrClient(server=\(LiveTVGlassDvr.displayHostPort(serverBaseUrl)))" }
    nonisolated var customMirror: Mirror { Mirror(self, children: ["server": LiveTVGlassDvr.displayHostPort(serverBaseUrl)]) }

    // MARK: - Calls (Android `:101-276`)

    /// Android `verifyAdminLogin` (`:101-117`): always logs in afresh, then requires Admin and a readable list.
    func verifyAdminLogin() async -> Result<LiveTVGlassDvrLoginCheck, LiveTVGlassDvrError> {
        if case .failure(let error) = await accessToken(forceNew: true) { return .failure(error) }
        let fetchedLevel: Int?
        switch await authorizedGet("accounts/users/me/", parse: Self.parseUserLevel) {
        case .failure(let error): return .failure(error)
        case .success(let level): fetchedLevel = level
        }
        guard let userLevel = fetchedLevel, userLevel >= Self.adminUserLevel else {
            return .failure(.notAdmin(userLevel: fetchedLevel))
        }
        switch await listRecordings() {
        case .failure(let error): return .failure(error)
        case .success(let list): return .success(LiveTVGlassDvrLoginCheck(userLevel: userLevel, recordingCount: list.count))
        }
    }

    /// Android `listRecordings` (`:120-121`): every recording (an Admin sees all).
    func listRecordings() async -> Result<[LiveTVGlassDvrRecording], LiveTVGlassDvrError> {
        await authorizedGet("channels/recordings/", parse: Self.parseRecordingList)
    }

    /// Android `scheduleRecording` (`:131-140`): only a 201 is a new recording; any other 2xx is an HTTP error.
    func scheduleRecording(_ request: LiveTVGlassDvrScheduleRequest) async -> Result<LiveTVGlassDvrRecording, LiveTVGlassDvrError> {
        guard let body = Self.jsonData(Self.scheduleBody(request)) else { return .failure(.parseError(reason: "request body")) }
        return await authorized("POST", url: apiURL("channels/recordings/"), body: body) { answer in
            answer.status == 201 ? Self.parseRecordingObject(answer.body) : nil
        }
    }

    /// Android `extendRecording` (`:149-154`): adds `extraMinutes` to a running recording; returns the new end.
    func extendRecording(_ recordingId: Int64, extraMinutes: Int) async -> Result<Int64, LiveTVGlassDvrError> {
        guard let body = Self.jsonData(["extra_minutes": extraMinutes]) else { return .failure(.parseError(reason: "request body")) }
        return await authorized("POST", url: apiURL("channels/recordings/\(recordingId)/extend/"), body: body) { answer in
            Self.parseExtendedEndEpochMs(answer.body)
        }
    }

    /// Android `deleteRecording` (`:161-165`): cancels or deletes with its files; a 404 counts as done.
    func deleteRecording(_ recordingId: Int64) async -> Result<Void, LiveTVGlassDvrError> {
        await deleteRecordingReportingGone(recordingId).map { _ in () }
    }

    /// Android `deleteRecordingReportingGone` (`:172-175`): true when this call deleted it, false on 404 (already gone).
    func deleteRecordingReportingGone(_ recordingId: Int64) async -> Result<Bool, LiveTVGlassDvrError> {
        await authorized("DELETE", url: apiURL("channels/recordings/\(recordingId)/"), body: nil, acceptNotFound: true) { answer in
            .success(answer.status != 404)
        }
    }

    /// Android `channelTvgId` (`:178-179`): the guide id of channel `channelId`; nil when it has none.
    func channelTvgId(_ channelId: Int64) async -> Result<String?, LiveTVGlassDvrError> {
        await authorizedGet("channels/channels/\(channelId)/", parse: Self.parseChannelTvgId)
    }

    /// Android `addSeriesRule` (`:188-199`): saves the rule, then evaluates it; returns how many were scheduled.
    func addSeriesRule(_ request: LiveTVGlassDvrSeriesRuleRequest) async -> Result<Int, LiveTVGlassDvrError> {
        if LiveTVGlassDvr.trimmed(request.tvgId).isEmpty || LiveTVGlassDvr.trimmed(request.title).isEmpty {
            return .failure(.rejected(reason: L10n.string("livetv_dvr_error_no_guide_id", fallback: "This programme has no guide id or title")))
        }
        guard let ruleBody = Self.jsonData(Self.seriesRuleBody(request)),
              let evaluateBody = Self.jsonData(["tvg_id": request.tvgId]) else { return .failure(.parseError(reason: "request body")) }
        let saved: Result<Bool, LiveTVGlassDvrError> = await authorized("POST", url: apiURL("channels/series-rules/"), body: ruleBody) { _ in
            .success(true)
        }
        if case .failure(let error) = saved { return .failure(error) }
        return await authorized("POST", url: apiURL("channels/series-rules/evaluate/"), body: evaluateBody) { answer in
            Self.parseEvaluateScheduledCount(answer.body)
        }
    }

    /// Android `refreshAllPlaylists` (`:202-212`): asks Dispatcharr to re-download every provider; returns its message.
    func refreshAllPlaylists() async -> Result<String, LiveTVGlassDvrError> {
        await authorized("POST", url: apiURL("m3u/refresh/"), body: Data()) { answer in
            let object = Self.jsonValue(answer.body) as? [String: Any]
            return .success(object?["message"] as? String ?? "")
        }
    }

    /// Android `channelIdForUuid` (`:223-230`): the `Channel.id` for an M3U stream uuid; a miss re-fetches once,
    /// and a uuid Dispatcharr does not have is `.rejected`.
    func channelIdForUuid(_ uuid: String) async -> Result<Int64, LiveTVGlassDvrError> {
        if let known = channelIdByUuid[uuid] { return .success(known) }
        guard let body = Self.jsonData(["uuids": [uuid]]) else { return .failure(.parseError(reason: "request body")) }
        let fetched: Result<[String: Int64], LiveTVGlassDvrError> = await authorized(
            "POST", url: apiURL("channels/channels/by-uuids/"), body: body
        ) { answer in
            Self.parseChannelIdsByUuid(answer.body)
        }
        switch fetched {
        case .failure(let error):
            return .failure(error)
        case .success(let map):
            channelIdByUuid.merge(map) { _, new in new }
            guard let id = map[uuid] else {
                return .failure(.rejected(reason: L10n.string("livetv_dvr_error_channel_not_on_server", fallback: "This channel is not on this Dispatcharr server")))
            }
            return .success(id)
        }
    }

    /// Android `channelNames` (`:255-256`): every channel id -> name in one call; not cached.
    func channelNames() async -> Result<[Int64: String], LiveTVGlassDvrError> {
        await authorizedGet("channels/channels/summary/", parse: Self.parseChannelNames)
    }

    /// Android `channelClients` (`:268-272`): the clients Dispatcharr's proxy holds on channel `uuid` now
    /// (`GET /proxy/ts/status/<uuid>`, outside `/api/`); a channel nobody holds answers 404, a failure.
    func channelClients(uuid: String) async -> Result<LiveTVGlassDvrChannelClients, LiveTVGlassDvrError> {
        guard LiveTVGlassDvr.isChannelUuid(uuid) else {
            return .failure(.rejected(reason: L10n.string("livetv_dvr_error_not_channel_uuid", fallback: "Not a channel uuid")))
        }
        return await authorized("GET", url: serverURL("/proxy/ts/status/\(uuid)"), body: nil) { answer in
            Self.parseChannelClients(answer.body)
        }
    }

    /// Android `channelUuid` (`:275-276`): the `uuid` of channel `channelId`.
    func channelUuid(_ channelId: Int64) async -> Result<String, LiveTVGlassDvrError> {
        await authorizedGet("channels/channels/\(channelId)/", parse: Self.parseChannelUuid)
    }

    /// Android `playbackUrl` (`:424-427`): absolute URL to play `recording`, or nil when the server URL is unusable.
    /// The player must send `authorizationValue()` with it (T10); the token is never put in the URL.
    nonisolated func playbackURL(for recording: LiveTVGlassDvrRecording) -> URL? {
        guard LiveTVGlassDvr.normalizeServerUrl(serverBaseUrl) != nil else { return nil }
        return URL(string: LiveTVGlassDvr.playbackURLString(baseUrl: serverBaseUrl, recording: recording))
    }

    /// Android `authorizationValue` (`:491-495`): `Bearer <access>` for one player request, the cached token while it
    /// is inside `tokenReuseMs`, else a new login. Never log the value.
    func authorizationValue() async -> Result<String, LiveTVGlassDvrError> {
        await accessToken(forceNew: false).map { "Bearer \($0)" }
    }

    /// Android `authorizationValueAfterRejection` (`:503-507`): after a 401 to `rejectedValue`, a new login, unless
    /// another request already replaced that token (one login for parallel rejections). Never log the value.
    func authorizationValueAfterRejection(_ rejectedValue: String) async -> Result<String, LiveTVGlassDvrError> {
        let rejected = rejectedValue.hasPrefix("Bearer ") ? String(rejectedValue.dropFirst("Bearer ".count)) : rejectedValue
        return await accessToken(forceNew: true, rejectedToken: rejected).map { "Bearer \($0)" }
    }

    // MARK: - Recording URL rule (Android `DispatcharrRecordingAuthInterceptor.kt:53-92`, as functions)

    /// Android `isDispatcharrRecordingUrl` (`:71-76`): true only for `<saved server>/api/channels/recordings/...`:
    /// same scheme, host and port as `serverUrl`, and no `.` or `..` path segment (percent-encoded ones included,
    /// since URL parsing here does not resolve them). The T10 player adds the header only when this is true.
    static func isRecordingURL(_ url: URL, serverUrl: String?) -> Bool {
        guard let serverUrl, LiveTVGlassDvr.isSameServer(url.absoluteString, serverUrl),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let path = components.percentEncodedPath
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { segment in
            let decoded = String(segment).removingPercentEncoding ?? String(segment)
            return decoded == "." || decoded == ".."
        }) { return false }
        return path.hasPrefix(recordingsPathPrefix)
    }

    /// Android `isDvrRecordingPlaybackUrl` (`:84-87`): the same match for a URL string; never blocks.
    static func isRecordingPlaybackURL(_ string: String?, serverUrl: String?) -> Bool {
        guard let string, let url = URL(string: string) else { return false }
        return isRecordingURL(url, serverUrl: serverUrl)
    }

    // MARK: - Token (Android `:519-553`)

    private struct CachedToken {
        let access: String
        let obtainedAtEpochMs: Int64
    }

    /// `forceNew` with a `rejectedToken` renews only when the cached token is still that one; `forceNew` alone
    /// always renews (the Settings check). One login at a time; waiters reuse its token.
    private func accessToken(forceNew: Bool, rejectedToken: String? = nil) async -> Result<String, LiveTVGlassDvrError> {
        while let inFlight = loginTask { _ = await inFlight.value }
        let cached = cachedToken
        let renew = forceNew && (rejectedToken == nil || cached == nil || cached?.access == rejectedToken)
        if !renew, let cached, clock() - cached.obtainedAtEpochMs < Self.tokenReuseMs {
            return .success(cached.access)
        }
        let task = Task { await self.performLogin() }
        loginTask = task
        return await task.value
    }

    /// Runs the login and stores its outcome before any waiter resumes.
    private func performLogin() async -> Result<String, LiveTVGlassDvrError> {
        let result = await login()
        switch result {
        case .success(let access): cachedToken = CachedToken(access: access, obtainedAtEpochMs: clock())
        case .failure: cachedToken = nil
        }
        loginTask = nil
        return result
    }

    private func login() async -> Result<String, LiveTVGlassDvrError> {
        guard let url = apiURL("accounts/token/") else { return .failure(.invalidServerUrl) }
        guard let body = Self.jsonData(["username": username, "password": password]) else { return .failure(.parseError(reason: "request body")) }
        switch await send("POST", url: url, body: body, bearer: nil) {
        case .failure(let error):
            return .failure(error)
        case .success(let answer):
            switch answer.status {
            case 400, 401: return .failure(.authFailed)
            case 403: return .failure(.forbidden)
            case 429: return .failure(.rateLimited(retryAfterSeconds: answer.retryAfterSeconds))
            case 200..<300: return Self.parseAccessToken(answer.body)
            default: return .failure(.httpError(code: answer.status))
            }
        }
    }

    // MARK: - Requests (Android `:555-634`)

    struct Answer: Sendable {
        let status: Int
        let retryAfterSeconds: Int64?
        let body: Data
    }

    private func apiURL(_ path: String) -> URL? { serverURL("/api/\(path)") }

    private func serverURL(_ path: String) -> URL? {
        guard LiveTVGlassDvr.normalizeServerUrl(serverBaseUrl) != nil else { return nil }
        return URL(string: serverBaseUrl + path)
    }

    private func authorizedGet<T: Sendable>(
        _ path: String,
        parse: (Data) -> Result<T, LiveTVGlassDvrError>
    ) async -> Result<T, LiveTVGlassDvrError> {
        await authorized("GET", url: apiURL(path), body: nil) { answer in parse(answer.body) }
    }

    /// Android `authorized`/`authorizedAtUrl` (`:564-621`): one call with the cached token; a 401 is retried once
    /// with the after-rejection token. `onSuccess` sees only 2xx (and 404 with `acceptNotFound`); nil from it is an
    /// HTTP error with that status.
    private func authorized<T: Sendable>(
        _ method: String,
        url: URL?,
        body: Data?,
        acceptNotFound: Bool = false,
        onSuccess: (Answer) -> Result<T, LiveTVGlassDvrError>?
    ) async -> Result<T, LiveTVGlassDvrError> {
        guard let url else { return .failure(.invalidServerUrl) }
        var rejected: String?
        for attempt in 0..<2 {
            let token: String
            switch await accessToken(forceNew: rejected != nil, rejectedToken: rejected) {
            case .failure(let error): return .failure(error)
            case .success(let value): token = value
            }
            let answer: Answer
            switch await send(method, url: url, body: body, bearer: token) {
            case .failure(let error): return .failure(error)
            case .success(let value): answer = value
            }
            if answer.status == 401 && attempt == 0 {
                rejected = token
                continue
            }
            switch answer.status {
            case 401: return .failure(.authFailed)
            case 403: return .failure(.forbidden)
            case 404 where acceptNotFound: return onSuccess(answer) ?? .failure(.httpError(code: 404))
            case 400: return .failure(.rejected(reason: Self.parseValidationMessage(answer.body)))
            case 429: return .failure(.rateLimited(retryAfterSeconds: answer.retryAfterSeconds))
            case 200..<300: return onSuccess(answer) ?? .failure(.httpError(code: answer.status))
            default: return .failure(.httpError(code: answer.status))
            }
        }
        return .failure(.authFailed)
    }

    /// The only place a request leaves the device. Switch off: no request. A bearer token only to the saved server
    /// on `/api/` or `/proxy/ts/status/`. Logs method, path (no query) and status only.
    private func send(_ method: String, url: URL, body: Data?, bearer: String?) async -> Result<Answer, LiveTVGlassDvrError> {
        let path = url.path
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else {
            PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "dvr \(method) \(path) skipped switch=off")
            return .failure(.switchOff)
        }
        if bearer != nil {
            guard LiveTVGlassDvr.isSameServer(url.absoluteString, serverBaseUrl),
                  path.hasPrefix("/api/") || path.hasPrefix("/proxy/ts/status/") else { return .failure(.invalidServerUrl) }
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.requestTimeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body
            if !body.isEmpty { request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        }
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "dvr \(method) \(path) no-http-response")
                return .failure(.unreachable)
            }
            PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "dvr \(method) \(path) status=\(http.statusCode)")
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { Int64(LiveTVGlassDvr.trimmed($0)) }
            return .success(Answer(status: http.statusCode, retryAfterSeconds: retryAfter, body: data))
        } catch {
            PlaybackDiagnosticLogStore.shared.append(source: Self.logSource, message: "dvr \(method) \(path) unreachable")
            return .failure(.unreachable)
        }
    }

    // MARK: - Bodies and parsing (Android `:690-1047`)

    /// Android `buildScheduleBody` (`:690-712`): the guide's own shape; `custom_properties.program` only with a programme.
    static func scheduleBody(_ request: LiveTVGlassDvrScheduleRequest) -> [String: Any] {
        var body: [String: Any] = [
            "channel": request.channelId,
            "start_time": isoString(epochMs: request.startEpochMs),
            "end_time": isoString(epochMs: request.endEpochMs)
        ]
        if let programme = request.programme {
            var program: [String: Any] = [
                "start_time": isoString(epochMs: programme.startEpochMs),
                "end_time": isoString(epochMs: programme.stopEpochMs)
            ]
            if let title = programme.title { program["title"] = title }
            if let subTitle = programme.subTitle { program["sub_title"] = subTitle }
            if let description = programme.description { program["description"] = description }
            if let tvgId = programme.tvgId { program["tvg_id"] = tvgId }
            body["custom_properties"] = ["program": program]
        }
        return body
    }

    /// Android `buildSeriesRuleBody` (`:866-872`): all episodes, exact title, pinned to the channel.
    static func seriesRuleBody(_ request: LiveTVGlassDvrSeriesRuleRequest) -> [String: Any] {
        ["tvg_id": request.tvgId, "mode": "all", "title": request.title, "title_mode": "exact", "channel_id": request.channelId]
    }

    static func parseAccessToken(_ body: Data) -> Result<String, LiveTVGlassDvrError> {
        guard let root = jsonValue(body) else { return .failure(.parseError(reason: "malformed JSON")) }
        guard let access = (root as? [String: Any])?["access"] as? String,
              !LiveTVGlassDvr.trimmed(access).isEmpty else { return .failure(.parseError(reason: "no access token")) }
        return .success(access)
    }

    /// Only `user_level` is read (the same answer carries the login's API key; nothing else is kept).
    static func parseUserLevel(_ body: Data) -> Result<Int?, LiveTVGlassDvrError> {
        guard let root = jsonValue(body) else { return .failure(.parseError(reason: "malformed JSON")) }
        guard let object = root as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        return .success(intField(object, "user_level"))
    }

    static func parseRecordingList(_ body: Data) -> Result<[LiveTVGlassDvrRecording], LiveTVGlassDvrError> {
        jsonArray(body).map { array in array.compactMap { ($0 as? [String: Any]).flatMap(recording(from:)) } }
    }

    static func parseRecordingObject(_ body: Data) -> Result<LiveTVGlassDvrRecording, LiveTVGlassDvrError> {
        guard let object = jsonValue(body) as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        guard let recording = recording(from: object) else {
            return .failure(.parseError(reason: "recording without id, channel or times"))
        }
        return .success(recording)
    }

    /// Android `recordingFromJson` (`:773-800`): nil when the id, channel or either time is missing or unreadable.
    static func recording(from object: [String: Any]) -> LiveTVGlassDvrRecording? {
        guard let id = longField(object, "id"),
              let channelId = longField(object, "channel"),
              let start = stringField(object, "start_time").flatMap(parseIsoEpochMs),
              let end = stringField(object, "end_time").flatMap(parseIsoEpochMs) else { return nil }
        let props = object["custom_properties"] as? [String: Any]
        let programme = props?["program"] as? [String: Any]
        func nonBlank(_ value: String?) -> String? {
            guard let value, !LiveTVGlassDvr.trimmed(value).isEmpty else { return nil }
            return value
        }
        return LiveTVGlassDvrRecording(
            id: id,
            channelId: channelId,
            startEpochMs: start,
            endEpochMs: end,
            status: LiveTVGlassDvrRecordingStatus(rawStatus: props.flatMap { stringField($0, "status") }),
            title: nonBlank(programme.flatMap { stringField($0, "title") }),
            subTitle: nonBlank(programme.flatMap { stringField($0, "sub_title") }),
            description: nonBlank(programme.flatMap { stringField($0, "description") } ?? props.flatMap { stringField($0, "description") }),
            fileUrl: nonBlank(props.flatMap { stringField($0, "file_url") }),
            filePath: nonBlank(props.flatMap { stringField($0, "file_path") }),
            programmeEndEpochMs: programme.flatMap { stringField($0, "end_time") }.flatMap(parseIsoEpochMs)
        )
    }

    /// Android `parseChannelTvgId` (`:807-818`): `effective_tvg_id`, else `tvg_id`; nil when both are blank.
    static func parseChannelTvgId(_ body: Data) -> Result<String?, LiveTVGlassDvrError> {
        guard let object = jsonValue(body) as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        let effective = stringField(object, "effective_tvg_id").map(LiveTVGlassDvr.trimmed)
        if let effective, !effective.isEmpty { return .success(effective) }
        let raw = stringField(object, "tvg_id").map(LiveTVGlassDvr.trimmed)
        if let raw, !raw.isEmpty { return .success(raw) }
        return .success(nil)
    }

    /// Android `parseChannelClients` (`:835-847`): each client's `connected_at` and `ip_address`; a failure with no list.
    static func parseChannelClients(_ body: Data) -> Result<LiveTVGlassDvrChannelClients, LiveTVGlassDvrError> {
        guard let object = jsonValue(body) as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        guard let clients = object["clients"] as? [Any] else { return .failure(.parseError(reason: "no clients list")) }
        let times = clients.map { ($0 as? [String: Any]).flatMap { stringField($0, "connected_at") }.flatMap { Double($0) } }
        let ips = clients.map { LiveTVGlassDvr.clientIp(($0 as? [String: Any]).flatMap { stringField($0, "ip_address") }) }
        return .success(LiveTVGlassDvrChannelClients(
            count: intField(object, "client_count") ?? clients.count, connectedAtEpochSec: times, ipAddresses: ips
        ))
    }

    /// Android `parseChannelUuid` (`:850-861`): the channel object's `uuid`, uuid-shaped.
    static func parseChannelUuid(_ body: Data) -> Result<String, LiveTVGlassDvrError> {
        guard let object = jsonValue(body) as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        guard let uuid = stringField(object, "uuid").map(LiveTVGlassDvr.trimmed), LiveTVGlassDvr.isChannelUuid(uuid) else {
            return .failure(.parseError(reason: "no channel uuid"))
        }
        return .success(uuid)
    }

    /// Android `parseEvaluateScheduledCount` (`:875-884`): `scheduled`, 0 when absent.
    static func parseEvaluateScheduledCount(_ body: Data) -> Result<Int, LiveTVGlassDvrError> {
        guard let object = jsonValue(body) as? [String: Any] else { return .failure(.parseError(reason: "expected a JSON object")) }
        return .success(intField(object, "scheduled") ?? 0)
    }

    /// Android `parseChannelIdsByUuid` (`:893-914`): `uuid -> id`; a row missing either is dropped.
    static func parseChannelIdsByUuid(_ body: Data) -> Result<[String: Int64], LiveTVGlassDvrError> {
        jsonArray(body).map { array in
            var map: [String: Int64] = [:]
            for case let object as [String: Any] in array {
                guard let id = longField(object, "id"), let uuid = stringField(object, "uuid"),
                      !LiveTVGlassDvr.trimmed(uuid).isEmpty else { continue }
                map[uuid] = id
            }
            return map
        }
    }

    /// Android `parseChannelNames` (`:921-942`): `id -> name`; a row missing either is dropped.
    static func parseChannelNames(_ body: Data) -> Result<[Int64: String], LiveTVGlassDvrError> {
        jsonArray(body).map { array in
            var map: [Int64: String] = [:]
            for case let object as [String: Any] in array {
                guard let id = longField(object, "id"), let name = stringField(object, "name"),
                      !LiveTVGlassDvr.trimmed(name).isEmpty else { continue }
                map[id] = name
            }
            return map
        }
    }

    /// Android `parseExtendedEndEpochMs` (`:1003-1014`): the `new_end_time` of an `extend/` answer.
    static func parseExtendedEndEpochMs(_ body: Data) -> Result<Int64, LiveTVGlassDvrError> {
        guard let text = (jsonValue(body) as? [String: Any])?["new_end_time"] as? String,
              let end = parseIsoEpochMs(text) else { return .failure(.parseError(reason: "no new_end_time in the extend answer")) }
        return .success(end)
    }

    /// Android `parseValidationMessage` (`:1028-1047`): the first message of a DRF 400 body, at most 200 characters.
    /// Object keys after `detail` and `non_field_errors` are read in sorted order (JSON objects here are unordered).
    static func parseValidationMessage(_ body: Data) -> String {
        String((firstString(jsonValue(body)) ?? "HTTP 400").prefix(200))
    }

    private static func firstString(_ element: Any?) -> String? {
        if let text = element as? String { return LiveTVGlassDvr.trimmed(text).isEmpty ? nil : text }
        if let array = element as? [Any] { return array.lazy.compactMap { firstString($0) }.first }
        if let object = element as? [String: Any] {
            if let detail = object["detail"].flatMap({ firstString($0) }) { return detail }
            if let general = object["non_field_errors"].flatMap({ firstString($0) }) { return general }
            return object.keys.sorted().lazy.compactMap { firstString(object[$0]) }.first
        }
        return nil
    }

    /// DRF timestamps: ISO-8601 with `Z` or an offset, optional fractional seconds (kept to the millisecond).
    static func parseIsoEpochMs(_ raw: String) -> Int64? {
        var text = LiveTVGlassDvr.trimmed(raw)
        var fractionMs: Int64 = 0
        if let dot = text.firstIndex(of: ".") {
            var end = text.index(after: dot)
            var digits = ""
            while end < text.endIndex, "0123456789".contains(text[end]) {
                digits.append(text[end])
                end = text.index(after: end)
            }
            guard !digits.isEmpty, let ms = Int64(String((digits + "00").prefix(3))) else { return nil }
            fractionMs = ms
            text.removeSubrange(dot..<end)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: text) else { return nil }
        return Int64((date.timeIntervalSince1970 * 1000).rounded()) + fractionMs
    }

    /// Java `Instant.toString()` shape: UTC, `Z`, milliseconds only when not whole seconds.
    static func isoString(epochMs: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = epochMs % 1000 == 0 ? [.withInternetDateTime] : [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1000))
    }

    private static func jsonValue(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static func jsonData(_ object: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: object)
    }

    /// A plain array, or DRF's `{"results": [...]}` page.
    private static func jsonArray(_ data: Data) -> Result<[Any], LiveTVGlassDvrError> {
        guard let root = jsonValue(data) else { return .failure(.parseError(reason: "malformed JSON")) }
        if let array = root as? [Any] { return .success(array) }
        if let results = (root as? [String: Any])?["results"] as? [Any] { return .success(results) }
        return .failure(.parseError(reason: "expected a JSON array"))
    }

    /// Android `JsonLenient.stringField` (`C/JsonLenient.kt:15-20`): a string or a number's literal text; null is nil.
    private static func stringField(_ object: [String: Any], _ key: String) -> String? {
        if let text = object[key] as? String { return text }
        if let number = object[key] as? NSNumber { return number.stringValue }
        return nil
    }

    private static func intField(_ object: [String: Any], _ key: String) -> Int? { stringField(object, key).flatMap { Int($0) } }

    private static func longField(_ object: [String: Any], _ key: String) -> Int64? { stringField(object, key).flatMap { Int64($0) } }
}
