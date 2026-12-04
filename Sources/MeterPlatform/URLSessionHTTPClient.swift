import Foundation

/// The live HTTP client for every provider request.
///
/// - No cookies, no URL cache, and every send bypasses local caches, so a cached response can
///   never pose as a new observation.
/// - A response body above ``maxResponseBytes`` fails, before the body arrives when the
///   server declares its length.
/// - Redirects must keep the HTTPS origin, so credentials never reach another host.
/// - The request deadline covers the whole send, including retries.
public final class URLSessionHTTPClient: HTTPClient {
    public static let shared = URLSessionHTTPClient()

    public let maxResponseBytes: Int
    /// Internal so tests can check the configuration.
    let session: URLSession
    /// Three attempts wait 1 s and 2 s between them, unless the server asks for longer.
    private static let maxAttempts = 3
    /// Server states that usually pass. Never 429: rate limits have their own rules.
    private static let retryableStatuses: Set<Int> = [408, 500, 502, 503, 504]

    public convenience init(maxResponseBytes: Int = 8 * 1024 * 1024) {
        self.init(configuration: .ephemeral, maxResponseBytes: maxResponseBytes)
    }

    /// Tests pass a configuration with stub `protocolClasses`.
    init(configuration: URLSessionConfiguration, maxResponseBytes: Int) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // An idle attempt ends as `.timedOut`, which a GET retries within its deadline.
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
        self.maxResponseBytes = maxResponseBytes
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let deadline = ContinuousClock.now + request.deadline
        do {
            return try await withDeadline(request.deadline) {
                try await self.sendWithRetries(request, deadline: deadline)
            }
        } catch is TimeoutError {
            throw HTTPError.timedOut
        }
    }

    private func sendWithRetries(
        _ request: HTTPRequest, deadline: ContinuousClock.Instant
    ) async throws -> HTTPResponse {
        let retries = request.retry == .transientFailures && request.method == .get
        var attempt = 1
        while true {
            let response: HTTPResponse
            do {
                response = try await sendOnce(request)
            } catch let error as HTTPError where retries && error.isTransient {
                guard attempt < Self.maxAttempts else { throw error }
                let wait = Self.backoff(attempt: attempt)
                guard Self.fits(wait, before: deadline) else { throw error }
                try await Task.sleep(for: .seconds(wait))
                attempt += 1
                continue
            }
            guard retries, attempt < Self.maxAttempts,
                Self.retryableStatuses.contains(response.status)
            else { return response }
            // A server delay is never shortened. If it does not fit, return the response.
            let wait =
                RetryAfter.delay(response.header("retry-after"), now: Date())
                ?? Self.backoff(attempt: attempt)
            guard Self.fits(wait, before: deadline) else { return response }
            try await Task.sleep(for: .seconds(wait))
            attempt += 1
        }
    }

    private static func backoff(attempt: Int) -> TimeInterval {
        pow(2, Double(attempt - 1))
    }

    /// Compares in seconds, so a huge server delay never becomes a `Duration`, which traps.
    private static func fits(_ wait: TimeInterval, before deadline: ContinuousClock.Instant) -> Bool
    {
        wait.isFinite && wait < (deadline - ContinuousClock.now).timeInterval
    }

    private func sendOnce(_ request: HTTPRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        urlRequest.httpShouldHandleCookies = false
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        let collector = ChunkedResponseDelegate(
            origin: request.url, maxResponseBytes: maxResponseBytes)
        let task = session.dataTask(with: urlRequest)
        task.delegate = collector
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(task: task, continuation: continuation)
            }
        } onCancel: {
            collector.cancelFromCaller(task: task)
        }
    }

    fileprivate static func translate(
        _ error: any Error, callerCancelled: Bool
    ) -> any Error {
        if error is CancellationError { return error }
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .cancelled:
            // Only the caller's cancellation means "change nothing". The system can cancel a
            // task too, and that is a failure to report.
            return callerCancelled
                ? CancellationError() : HTTPError.transport(code: urlError.code.rawValue)
        case .timedOut:
            return HTTPError.timedOut
        case .networkConnectionLost:
            return HTTPError.connectionLost
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
            .internationalRoamingOff, .dataNotAllowed:
            return HTTPError.offline
        default:
            return HTTPError.transport(code: urlError.code.rawValue)
        }
    }
}

/// Receives whole network `Data` chunks for one `URLSessionDataTask` while enforcing same-origin
/// HTTPS redirects and `maxResponseBytes` incrementally, avoiding byte-by-byte `AsyncBytes` overhead.
///
/// `@unchecked Sendable`: all mutable state is serialized by `state`'s lock (`Locked`).
private final class ChunkedResponseDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<HTTPResponse, any Error>?
        var httpResponse: HTTPURLResponse?
        var body = Data()
        var rejection: HTTPError?
        var callerCancelled = false
        var finished = false
    }

    private let origin: URL
    private let maxResponseBytes: Int
    private let state = Locked(State())

    init(origin: URL, maxResponseBytes: Int) {
        self.origin = origin
        self.maxResponseBytes = maxResponseBytes
    }

    func start(
        task: URLSessionDataTask, continuation: CheckedContinuation<HTTPResponse, any Error>
    ) {
        let alreadyCancelled = state.withLock { state -> Bool in
            if state.callerCancelled {
                state.finished = true
                return true
            }
            state.continuation = continuation
            return false
        }
        if alreadyCancelled {
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        task.resume()
    }

    func cancelFromCaller(task: URLSessionDataTask) {
        state.withLock { $0.callerCancelled = true }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let target = request.url,
            target.scheme?.lowercased() == "https",
            origin.scheme?.lowercased() == "https",
            target.host?.lowercased() == origin.host?.lowercased(),
            (target.port ?? 443) == (origin.port ?? 443)
        else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            state.withLock { $0.rejection = .transport(code: 0) }
            completionHandler(.cancel)
            return
        }
        // The redirect guard refused to follow, so the 3xx is the final response.
        if (300..<400).contains(http.statusCode) {
            state.withLock { $0.rejection = .redirectRejected }
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > Int64(maxResponseBytes) {
            state.withLock { $0.rejection = .responseTooLarge(limit: maxResponseBytes) }
            completionHandler(.cancel)
            return
        }
        state.withLock { state in
            state.httpResponse = http
            if http.expectedContentLength > 0 {
                state.body.reserveCapacity(Int(http.expectedContentLength))
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data
    ) {
        let exceeded = state.withLock { state -> Bool in
            guard state.rejection == nil else { return false }
            if state.body.count + data.count > maxResponseBytes {
                state.rejection = .responseTooLarge(limit: maxResponseBytes)
                state.body.removeAll()
                return true
            }
            state.body.append(data)
            return false
        }
        if exceeded {
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        let outcome:
            (CheckedContinuation<HTTPResponse, any Error>?, Result<HTTPResponse, any Error>) =
                state.withLock { state in
                    guard !state.finished else { return (nil, .failure(CancellationError())) }
                    state.finished = true
                    let continuation = state.continuation
                    state.continuation = nil
                    if let rejection = state.rejection {
                        return (continuation, .failure(rejection))
                    }
                    if let error {
                        return (
                            continuation,
                            .failure(
                                URLSessionHTTPClient.translate(
                                    error, callerCancelled: state.callerCancelled))
                        )
                    }
                    guard let http = state.httpResponse else {
                        return (continuation, .failure(HTTPError.transport(code: 0)))
                    }
                    let headers = http.allHeaderFields.reduce(into: [String: String]()) {
                        result, field in
                        if let name = field.key as? String, let value = field.value as? String {
                            result[name] = value
                        }
                    }
                    return (
                        continuation,
                        .success(
                            HTTPResponse(
                                status: http.statusCode, headers: headers, body: state.body))
                    )
                }
        outcome.0?.resume(with: outcome.1)
    }
}
