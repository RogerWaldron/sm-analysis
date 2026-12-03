import Foundation

/// Injectable HTTP transport closure so scrapers and API clients can be tested without live network calls.
typealias HTTPDataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

/// Injectable CLI subprocess runner so `CatalogClient` can be tested without spawning `sm-analysis`.
typealias CLICommandRunner = @Sendable ([String]) async throws -> Data

extension URLComponents {
    // Search providers decode query fields as HTML forms, where a raw plus means a space.
    var formQueryURL: URL? {
        var encoded = self
        encoded.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return encoded.url
    }

    func formValues(named name: String) -> [String?] {
        var decoded = self
        decoded.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        return (decoded.queryItems ?? []).filter { $0.name == name }.map(\.value)
    }
}

enum DefaultAsyncDependencies {
    private static let researchSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    private final class CookieRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // A redirected public response cannot be attributed to the original signed-in request.
            if task.originalRequest?.value(forHTTPHeaderField: "Cookie") != nil {
                completionHandler(nil)
                return
            }
            var redirected = request
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            completionHandler(redirected)
        }
    }

    static let httpLoader: HTTPDataLoader = { request in
        try await researchSession.data(for: request, delegate: CookieRedirectDelegate())
    }

    static let cliRunner: CLICommandRunner = { arguments in
        try await CatalogTool.run(arguments)
    }
}

enum ModelDeadline<Value: Sendable>: Sendable {
    case completed(Value)
    case expired
    case interrupted
    case cancelled

    static func run(
        for duration: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        waitUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void,
        operation: @escaping @Sendable () async -> Value
    ) async -> Self {
        guard !Task.isCancelled else { return .cancelled }
        let deadline = now().advanced(by: duration)
        // A task group would wait for a provider that ignores cancellation.
        let (results, output) = AsyncStream<Self>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            do {
                try await waitUntil(deadline)
                output.yield(.expired)
            } catch {
                if !Task.isCancelled { output.yield(.interrupted) }
            }
        }
        let model = Task {
            guard !Task.isCancelled else { return }
            guard now() < deadline else {
                output.yield(.expired)
                return
            }
            let value = await operation()
            output.yield(now() < deadline ? .completed(value) : .expired)
        }
        defer {
            output.finish()
            timer.cancel()
            model.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { return .cancelled }
        return result
    }
}
